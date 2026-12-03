-- 서여 꿈 전시관: 담임·일반 교사 초대 링크 및 교사 전용 응원 기능
-- Supabase SQL Editor에서 기존 교사 관리 권한 테이블(public.teacher_admins)이
-- user_id 컬럼을 사용하고 있는지 확인한 뒤 한 번 실행하세요.

create table if not exists public.dream_teacher_invites (
  token uuid primary key default gen_random_uuid(),
  created_by uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '30 days'),
  revoked_at timestamptz
);

create index if not exists dream_teacher_invites_active_idx
  on public.dream_teacher_invites(token, expires_at)
  where revoked_at is null;

alter table public.dream_teacher_invites enable row level security;
-- 초대 토큰 원문은 테이블 직접 조회로 노출하지 않고 아래 RPC로만 검증합니다.
revoke all on public.dream_teacher_invites from anon, authenticated;

create table if not exists public.dream_teacher_likes (
  card_id uuid not null references public.dream_cards(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (card_id, user_id)
);

alter table public.dream_teacher_likes enable row level security;
drop policy if exists dream_teacher_likes_read on public.dream_teacher_likes;
create policy dream_teacher_likes_read on public.dream_teacher_likes
  for select to authenticated using (true);
revoke insert, update, delete on public.dream_teacher_likes from anon, authenticated;
grant select on public.dream_teacher_likes to authenticated;

alter table public.dream_comments
  add column if not exists is_teacher boolean not null default false,
  add column if not exists author_role text;

-- 로그인한 기존 교사 계정만 초대 링크를 발급할 수 있습니다.
create or replace function public.create_dream_teacher_invite()
returns text
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_token uuid;
  v_is_teacher boolean := false;
begin
  if auth.uid() is null then
    raise exception '교사 관리자 권한이 필요합니다.';
  end if;
  if to_regclass('public.teacher_admins') is not null then
    execute 'select exists (select 1 from public.teacher_admins ta where ta.user_id = $1)'
      into v_is_teacher using auth.uid();
  end if;
  if not v_is_teacher then
    raise exception '교사 관리자 권한이 필요합니다. public.teacher_admins의 user_id 등록 상태를 확인해 주세요.';
  end if;

  insert into public.dream_teacher_invites(created_by)
  values (auth.uid())
  returning token into v_token;

  return v_token::text;
end;
$$;

-- 링크 유효성 검증: 토큰은 URL을 소지한 사람에게 교사 참여 권한을 부여합니다.
create or replace function public.validate_dream_teacher_invite(invite_token text)
returns boolean
language sql
security definer
set search_path = public, auth
as $$
  select exists (
    select 1 from public.dream_teacher_invites i
    where i.token = invite_token::uuid
      and i.revoked_at is null
      and i.expires_at > now()
  );
$$;

-- 초대 교사 전용 좋아요: 동일 교사의 재호출은 좋아요 취소로 처리합니다.
create or replace function public.toggle_dream_teacher_like(invite_token text, target_card_id uuid)
returns boolean
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null then raise exception '로그인이 필요합니다.'; end if;
  if not exists (
    select 1 from public.dream_teacher_invites i
    where i.token = invite_token::uuid and i.revoked_at is null and i.expires_at > now()
  ) then raise exception '유효하지 않거나 만료된 교사 초대 링크입니다.'; end if;
  if not exists (select 1 from public.dream_cards c where c.id = target_card_id and c.status = 'approved') then
    raise exception '현재 전시 중인 꿈 카드만 응원할 수 있습니다.';
  end if;

  if exists (select 1 from public.dream_teacher_likes l where l.card_id = target_card_id and l.user_id = v_user) then
    delete from public.dream_teacher_likes where card_id = target_card_id and user_id = v_user;
    return false;
  else
    insert into public.dream_teacher_likes(card_id, user_id) values (target_card_id, v_user)
    on conflict do nothing;
    return true;
  end if;
end;
$$;

-- 초대 교사 댓글은 DB에서 교사 표시를 부여하므로 브라우저에서 위조할 수 없습니다.
create or replace function public.add_dream_teacher_comment(
  invite_token text,
  target_card_id uuid,
  comment_body text
)
returns uuid
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_user uuid := auth.uid();
  v_comment_id uuid;
  v_body text := left(trim(coalesce(comment_body, '')), 120);
begin
  if v_user is null then raise exception '로그인이 필요합니다.'; end if;
  if not exists (
    select 1 from public.dream_teacher_invites i
    where i.token = invite_token::uuid and i.revoked_at is null and i.expires_at > now()
  ) then raise exception '유효하지 않거나 만료된 교사 초대 링크입니다.'; end if;
  if v_body = '' then raise exception '댓글 내용을 입력해 주세요.'; end if;
  if not exists (select 1 from public.dream_cards c where c.id = target_card_id and c.status = 'approved') then
    raise exception '현재 전시 중인 꿈 카드에만 댓글을 남길 수 있습니다.';
  end if;

  insert into public.dream_comments(card_id, user_id, nickname, body, is_teacher, author_role)
  values (target_card_id, v_user, '초대 교사', v_body, true, '초대 교사')
  returning id into v_comment_id;
  return v_comment_id;
end;
$$;

revoke all on function public.create_dream_teacher_invite() from public, anon;
revoke all on function public.validate_dream_teacher_invite(text) from public, anon;
revoke all on function public.toggle_dream_teacher_like(text, uuid) from public, anon;
revoke all on function public.add_dream_teacher_comment(text, uuid, text) from public, anon;
grant execute on function public.create_dream_teacher_invite() to authenticated;
grant execute on function public.validate_dream_teacher_invite(text) to authenticated;
grant execute on function public.toggle_dream_teacher_like(text, uuid) to authenticated;
grant execute on function public.add_dream_teacher_comment(text, uuid, text) to authenticated;

comment on table public.dream_teacher_invites is '30일 유효 교사 초대 링크';
comment on table public.dream_teacher_likes is '초대 교사 전용 꿈 카드 응원';
