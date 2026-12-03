-- 서여 꿈 전시관: 개인정보 확인 기능 종료 + 공통 교사 초대 링크 + 특별 좋아요/댓글 + 카드 삭제
-- 기존 dream_gallery_migration.sql 및 teacher_admins 설정이 적용된 프로젝트에서 실행하세요.
-- 기존 학생 비공개 정보 테이블은 즉시 삭제하지 않습니다. 다만 관련 RPC 실행 권한을 회수해
-- 담임교사/학생이 더 이상 조회·저장하지 못하게 합니다. 과거 정보의 완전 삭제는 별도 백업 후 결정하세요.

-- 1) 과거 학생 개인정보 저장/조회 및 학급별 초대 RPC 비활성화
revoke all on function public.save_dream_student_private_info(uuid,smallint,smallint,smallint,text,boolean,boolean) from public, anon, authenticated;
revoke all on function public.get_dream_teacher_class_info(text) from public, anon, authenticated;
revoke all on function public.get_dream_teacher_class_cards(text) from public, anon, authenticated;
revoke all on function public.get_dream_card_private_info_admin(uuid) from public, anon, authenticated;
revoke all on function public.create_dream_teacher_invite_for_class(smallint,smallint,text) from public, anon, authenticated;
revoke all on function public.revoke_dream_teacher_invite(text) from public, anon, authenticated;
revoke all on function public.add_dream_teacher_comment(text,uuid,text) from public, anon, authenticated;

-- 과거 비공개 학생 테이블의 직접 접근도 계속 차단
do $$
begin
  if to_regclass('public.dream_card_private_students') is not null then
    execute 'alter table public.dream_card_private_students enable row level security';
    execute 'revoke all on public.dream_card_private_students from public, anon, authenticated';
  end if;
end $$;

revoke all on function public.add_dream_teacher_special_like(text,uuid) from public, anon, authenticated;
revoke all on function public.get_dream_teacher_special_like_counts(text) from public, anon, authenticated;
revoke all on function public.get_public_dream_card_class_map() from public, anon, authenticated;

-- 2) 공통 교사 초대 링크
create table if not exists public.dream_teacher_gallery_invites (
  token uuid primary key default gen_random_uuid(),
  created_by uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '30 days'),
  revoked_at timestamptz
);
alter table public.dream_teacher_gallery_invites enable row level security;
revoke all on public.dream_teacher_gallery_invites from public, anon, authenticated;

create or replace function public.create_dream_teacher_gallery_invite()
returns text
language plpgsql security definer
set search_path = public, auth
as $$
declare v_token uuid; v_is_teacher boolean := false;
begin
  if auth.uid() is null then raise exception '진로교사 로그인이 필요합니다.'; end if;
  if to_regclass('public.teacher_admins') is not null then
    execute 'select exists(select 1 from public.teacher_admins where user_id = $1)'
      into v_is_teacher using auth.uid();
  end if;
  if not v_is_teacher then raise exception '진로교사 관리자 권한이 필요합니다.'; end if;
  insert into public.dream_teacher_gallery_invites(created_by)
  values(auth.uid()) returning token into v_token;
  return v_token::text;
end;
$$;
revoke all on function public.create_dream_teacher_gallery_invite() from public, anon;
grant execute on function public.create_dream_teacher_gallery_invite() to authenticated;

create or replace function public.validate_dream_teacher_gallery_invite(invite_token text)
returns boolean
language plpgsql security definer
set search_path = public, auth
as $$
begin
  if auth.uid() is null then raise exception '교사 초대 링크 인증이 필요합니다.'; end if;
  return exists(
    select 1 from public.dream_teacher_gallery_invites
    where token = invite_token::uuid and revoked_at is null and expires_at > now()
  );
end;
$$;
revoke all on function public.validate_dream_teacher_gallery_invite(text) from public, anon;
grant execute on function public.validate_dream_teacher_gallery_invite(text) to authenticated;

-- 3) 교사 특별 좋아요: 초대 토큰별 카드당 1회
create table if not exists public.dream_teacher_gallery_special_likes (
  id uuid primary key default gen_random_uuid(),
  invite_token uuid not null references public.dream_teacher_gallery_invites(token) on delete cascade,
  card_id uuid not null references public.dream_cards(id) on delete cascade,
  created_at timestamptz not null default now(),
  unique(invite_token, card_id)
);
alter table public.dream_teacher_gallery_special_likes enable row level security;
revoke all on public.dream_teacher_gallery_special_likes from public, anon, authenticated;

create or replace function public.add_dream_teacher_gallery_special_like(invite_token text, target_card_id uuid)
returns bigint
language plpgsql security definer
set search_path = public, auth
as $$
declare v_token uuid := invite_token::uuid; v_count bigint;
begin
  if auth.uid() is null or not exists(
    select 1 from public.dream_teacher_gallery_invites
    where token=v_token and revoked_at is null and expires_at>now()
  ) then raise exception '유효하지 않거나 만료된 교사 초대 링크입니다.'; end if;
  if not exists(select 1 from public.dream_cards where id=target_card_id and status='approved') then
    raise exception '전시 중인 승인 카드에만 특별 좋아요를 남길 수 있습니다.';
  end if;
  insert into public.dream_teacher_gallery_special_likes(invite_token,card_id)
  values(v_token,target_card_id) on conflict(invite_token,card_id) do nothing;
  select count(*) into v_count from public.dream_teacher_gallery_special_likes where card_id=target_card_id;
  return v_count;
end;
$$;
revoke all on function public.add_dream_teacher_gallery_special_like(text,uuid) from public, anon;
grant execute on function public.add_dream_teacher_gallery_special_like(text,uuid) to authenticated;

create or replace function public.get_dream_teacher_gallery_special_like_counts(invite_token text)
returns table(card_id uuid, like_count bigint, has_liked boolean)
language plpgsql security definer
set search_path = public, auth
as $$
declare v_token uuid := invite_token::uuid;
begin
  if auth.uid() is null or not exists(
    select 1 from public.dream_teacher_gallery_invites
    where token=v_token and revoked_at is null and expires_at>now()
  ) then raise exception '유효하지 않거나 만료된 교사 초대 링크입니다.'; end if;
  return query
  select c.id, count(l.id)::bigint, bool_or(l.invite_token=v_token)
  from public.dream_cards c
  left join public.dream_teacher_gallery_special_likes l on l.card_id=c.id
  where c.status='approved'
  group by c.id;
end;
$$;
revoke all on function public.get_dream_teacher_gallery_special_like_counts(text) from public, anon;
grant execute on function public.get_dream_teacher_gallery_special_like_counts(text) to authenticated;

-- 4) 초대 교사 응원 댓글
create or replace function public.add_dream_teacher_gallery_comment(invite_token text, target_card_id uuid, comment_body text)
returns uuid
language plpgsql security definer
set search_path = public, auth
as $$
declare v_token uuid := invite_token::uuid; v_id uuid; v_body text := left(trim(coalesce(comment_body,'')),120);
begin
  if auth.uid() is null or not exists(
    select 1 from public.dream_teacher_gallery_invites
    where token=v_token and revoked_at is null and expires_at>now()
  ) then raise exception '유효하지 않거나 만료된 교사 초대 링크입니다.'; end if;
  if v_body = '' then raise exception '응원 댓글을 입력해 주세요.'; end if;
  if not exists(select 1 from public.dream_cards where id=target_card_id and status='approved') then
    raise exception '전시 중인 승인 카드에만 댓글을 남길 수 있습니다.';
  end if;
  insert into public.dream_comments(card_id,user_id,nickname,body,is_teacher,author_role)
  values(target_card_id,auth.uid(),'초대 교사',v_body,true,'초대 교사')
  returning id into v_id;
  return v_id;
end;
$$;
revoke all on function public.add_dream_teacher_gallery_comment(text,uuid,text) from public, anon;
grant execute on function public.add_dream_teacher_gallery_comment(text,uuid,text) to authenticated;

-- 5) 진로교사 전용 꿈 카드 삭제 RPC
create or replace function public.teacher_delete_dream_card(target_card_id uuid)
returns boolean
language plpgsql security definer
set search_path = public, auth
as $$
declare v_is_teacher boolean := false;
begin
  if auth.uid() is null then raise exception '진로교사 로그인이 필요합니다.'; end if;
  if to_regclass('public.teacher_admins') is not null then
    execute 'select exists(select 1 from public.teacher_admins where user_id = $1)'
      into v_is_teacher using auth.uid();
  end if;
  if not v_is_teacher then raise exception '진로교사 관리자 권한이 필요합니다.'; end if;
  delete from public.dream_teacher_gallery_special_likes where card_id=target_card_id;
  delete from public.dream_likes where card_id=target_card_id;
  delete from public.dream_comments where card_id=target_card_id;
  delete from public.dream_reports where card_id=target_card_id;
  delete from public.dream_cards where id=target_card_id;
  return found;
end;
$$;
revoke all on function public.teacher_delete_dream_card(uuid) from public, anon;
grant execute on function public.teacher_delete_dream_card(uuid) to authenticated;
