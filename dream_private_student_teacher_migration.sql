-- 서여 꿈 전시관 개인정보 분리 및 학급별 담임 초대 링크
-- 기존 dream_gallery_migration.sql 및 dream_teacher_invite_migration.sql을 적용한 뒤 실행하세요.
-- 공개용 dream_cards에는 실제 이름/번호/학년/반을 저장하지 않습니다.

create table if not exists public.dream_card_private_students (
  card_id uuid primary key references public.dream_cards(id) on delete cascade,
  grade smallint not null check (grade between 1 and 3),
  class_number smallint not null check (class_number between 1 and 12),
  student_number smallint not null check (student_number between 1 and 40),
  real_name text not null check (length(trim(real_name)) between 2 and 10),
  has_real_photo boolean not null default false,
  photo_public_consent boolean not null default false,
  consented_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  constraint dream_card_photo_consent_check check (not has_real_photo or photo_public_consent)
);

alter table public.dream_card_private_students enable row level security;
revoke all on public.dream_card_private_students from public, anon, authenticated;

-- 학생은 본인이 제출한 pending 카드에 한해 개인정보를 저장할 수 있습니다.
create or replace function public.save_dream_student_private_info(
  target_card_id uuid,
  p_grade smallint,
  p_class_number smallint,
  p_student_number smallint,
  p_real_name text,
  p_has_real_photo boolean,
  p_photo_public_consent boolean
) returns void
language plpgsql security definer
set search_path = public, auth
as $$
declare v_card record;
begin
  if auth.uid() is null then raise exception '로그인이 필요합니다.'; end if;
  if length(trim(coalesce(p_real_name,''))) not between 2 and 10 then raise exception '실제 이름을 확인해 주세요.'; end if;
  if p_has_real_photo and not p_photo_public_consent then raise exception '실제 사진 공개 별도 동의가 필요합니다.'; end if;
  select owner_id, grade, class_number, status into v_card
  from public.dream_cards where id = target_card_id;
  if not found or v_card.owner_id <> auth.uid() or v_card.status <> 'pending' then
    raise exception '본인이 제출한 승인 대기 카드만 등록할 수 있습니다.';
  end if;
  insert into public.dream_card_private_students(
    card_id, grade, class_number, student_number, real_name,
    has_real_photo, photo_public_consent, consented_at
  ) values (
    target_card_id, p_grade, p_class_number, p_student_number, trim(p_real_name),
    coalesce(p_has_real_photo,false), coalesce(p_photo_public_consent,false), now()
  ) on conflict (card_id) do update set
    grade=excluded.grade, class_number=excluded.class_number,
    student_number=excluded.student_number, real_name=excluded.real_name,
    has_real_photo=excluded.has_real_photo,
    photo_public_consent=excluded.photo_public_consent, consented_at=now();
end;
$$;
revoke all on function public.save_dream_student_private_info(uuid,smallint,smallint,smallint,text,boolean,boolean) from public, anon;
grant execute on function public.save_dream_student_private_info(uuid,smallint,smallint,smallint,text,boolean,boolean) to authenticated;

-- 학급별 초대 링크 메타데이터(기존 초대 테이블이 없으면 함께 생성)
create table if not exists public.dream_teacher_invites (
  token uuid primary key default gen_random_uuid(),
  created_by uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '30 days'),
  revoked_at timestamptz
);
alter table public.dream_teacher_invites add column if not exists grade smallint;
alter table public.dream_teacher_invites add column if not exists class_number smallint;
alter table public.dream_teacher_invites add column if not exists teacher_label text;
-- 학년·반은 이제 비공개 테이블에서만 관리하므로 공개 카드 테이블의 기존 분류값도 비웁니다.
update public.dream_cards set grade = null, class_number = null where grade is not null or class_number is not null;

alter table public.dream_teacher_invites enable row level security;
revoke all on public.dream_teacher_invites from public, anon, authenticated;

create or replace function public.create_dream_teacher_invite_for_class(
  p_grade smallint, p_class_number smallint, p_teacher_label text
) returns text
language plpgsql security definer
set search_path = public, auth
as $$
declare v_token uuid; v_is_teacher boolean := false;
begin
  if auth.uid() is null then raise exception '진로교사 로그인이 필요합니다.'; end if;
  if p_grade not between 1 and 3 or p_class_number not between 1 and 12 then raise exception '학년·반을 확인해 주세요.'; end if;
  if length(trim(coalesce(p_teacher_label,''))) not between 2 and 40 then raise exception '담임 표시 이름을 입력해 주세요.'; end if;
  if to_regclass('public.teacher_admins') is not null then
    execute 'select exists (select 1 from public.teacher_admins ta where ta.user_id = $1)'
      into v_is_teacher using auth.uid();
  end if;
  if not v_is_teacher then raise exception '진로교사 관리자 권한이 필요합니다.'; end if;
  insert into public.dream_teacher_invites(created_by, grade, class_number, teacher_label)
  values(auth.uid(), p_grade, p_class_number, trim(p_teacher_label)) returning token into v_token;
  return v_token::text;
end;
$$;
revoke all on function public.create_dream_teacher_invite_for_class(smallint,smallint,text) from public, anon;
grant execute on function public.create_dream_teacher_invite_for_class(smallint,smallint,text) to authenticated;

-- 담임 포털 첫 화면용 학급 정보(신청 카드가 0건이어도 학급명을 표시)
create or replace function public.get_dream_teacher_class_info(invite_token text)
returns table(grade smallint, class_number smallint, teacher_label text, expires_at timestamptz)
language plpgsql security definer
set search_path = public, auth
as $$
begin
  if auth.uid() is null then raise exception '교사 링크 인증이 필요합니다.'; end if;
  return query select i.grade,i.class_number,i.teacher_label,i.expires_at
  from public.dream_teacher_invites i
  where i.token=invite_token::uuid and i.revoked_at is null and i.expires_at>now()
    and i.grade is not null and i.class_number is not null;
  if not found then raise exception '유효하지 않거나 만료된 학급 초대 링크입니다.'; end if;
end;
$$;
revoke all on function public.get_dream_teacher_class_info(text) from public, anon;
grant execute on function public.get_dream_teacher_class_info(text) to authenticated;

-- 진로교사는 발급한 초대 링크를 즉시 폐기할 수 있습니다.
create or replace function public.revoke_dream_teacher_invite(invite_token text)
returns boolean
language plpgsql security definer
set search_path = public, auth
as $$
declare v_is_teacher boolean := false; v_updated integer;
begin
  if auth.uid() is null then raise exception '진로교사 로그인이 필요합니다.'; end if;
  if to_regclass('public.teacher_admins') is not null then
    execute 'select exists (select 1 from public.teacher_admins ta where ta.user_id = $1)'
      into v_is_teacher using auth.uid();
  end if;
  if not v_is_teacher then raise exception '진로교사 관리자 권한이 필요합니다.'; end if;
  update public.dream_teacher_invites set revoked_at=now()
  where token=invite_token::uuid and created_by=auth.uid() and revoked_at is null;
  get diagnostics v_updated = row_count;
  return v_updated > 0;
end;
$$;
revoke all on function public.revoke_dream_teacher_invite(text) from public, anon;
grant execute on function public.revoke_dream_teacher_invite(text) to authenticated;

-- 해당 초대 링크에 지정된 학급의 카드만 조회. 실명/번호는 이 RPC 결과에만 포함됩니다.
create or replace function public.get_dream_teacher_class_cards(invite_token text)
returns table(
  card_id uuid, grade smallint, class_number smallint, student_number smallint,
  real_name text, nickname text, job text, image_data text, card_status text,
  teacher_label text, created_at timestamptz
)
language plpgsql security definer
set search_path = public, auth
as $$
declare v_invite record;
begin
  if auth.uid() is null then raise exception '교사 링크 인증이 필요합니다.'; end if;
  select i.grade, i.class_number, i.teacher_label into v_invite
  from public.dream_teacher_invites i
  where i.token = invite_token::uuid and i.revoked_at is null and i.expires_at > now();
  if not found or v_invite.grade is null or v_invite.class_number is null then
    raise exception '유효하지 않거나 만료된 학급 초대 링크입니다.';
  end if;
  return query
  select c.id, p.grade, p.class_number, p.student_number, p.real_name,
         c.nickname, c.job, c.image_data, c.status, v_invite.teacher_label, c.created_at
  from public.dream_cards c
  join public.dream_card_private_students p on p.card_id = c.id
  where p.grade = v_invite.grade and p.class_number = v_invite.class_number
    and c.status in ('pending','approved')
  order by p.student_number, c.created_at desc;
end;
$$;
revoke all on function public.get_dream_teacher_class_cards(text) from public, anon;
grant execute on function public.get_dream_teacher_class_cards(text) to authenticated;

-- 진로교사(teacher_admins)만 승인 화면에서 비공개 확인정보와 사진 동의 상태를 확인합니다.
create or replace function public.get_dream_card_private_info_admin(target_card_id uuid)
returns table(grade smallint, class_number smallint, student_number smallint, real_name text,
              has_real_photo boolean, photo_public_consent boolean, consented_at timestamptz)
language plpgsql security definer
set search_path = public, auth
as $$
declare v_is_teacher boolean := false;
begin
  if auth.uid() is null then raise exception '로그인이 필요합니다.'; end if;
  if to_regclass('public.teacher_admins') is not null then
    execute 'select exists (select 1 from public.teacher_admins ta where ta.user_id = $1)'
      into v_is_teacher using auth.uid();
  end if;
  if not v_is_teacher then raise exception '진로교사 관리자 권한이 필요합니다.'; end if;
  return query select p.grade,p.class_number,p.student_number,p.real_name,
    p.has_real_photo,p.photo_public_consent,p.consented_at
  from public.dream_card_private_students p where p.card_id=target_card_id;
end;
$$;
revoke all on function public.get_dream_card_private_info_admin(uuid) from public, anon;
grant execute on function public.get_dream_card_private_info_admin(uuid) to authenticated;

-- 담임 초대 댓글은 해당 학급 카드에만 작성 가능하며 공개 댓글에는 담임교사 표시가 붙습니다.
create or replace function public.add_dream_teacher_comment(
  invite_token text, target_card_id uuid, comment_body text
) returns uuid
language plpgsql security definer
set search_path = public, auth
as $$
declare v_user uuid := auth.uid(); v_invite record; v_comment_id uuid;
  v_body text := left(trim(coalesce(comment_body,'')),120);
begin
  if v_user is null then raise exception '교사 링크 인증이 필요합니다.'; end if;
  select i.grade,i.class_number,i.teacher_label into v_invite
  from public.dream_teacher_invites i
  where i.token=invite_token::uuid and i.revoked_at is null and i.expires_at>now();
  if not found then raise exception '유효하지 않거나 만료된 초대 링크입니다.'; end if;
  if v_body='' then raise exception '댓글 내용을 입력해 주세요.'; end if;
  if not exists (
    select 1 from public.dream_cards c
    join public.dream_card_private_students p on p.card_id=c.id
    where c.id=target_card_id and c.status='approved'
      and p.grade=v_invite.grade and p.class_number=v_invite.class_number
  ) then raise exception '초대된 학급의 승인된 카드에만 응원 댓글을 남길 수 있습니다.'; end if;
  insert into public.dream_comments(card_id,user_id,nickname,body,is_teacher,author_role)
  values(target_card_id,v_user,coalesce(nullif(v_invite.teacher_label,''),'담임교사'),v_body,true,'담임교사')
  returning id into v_comment_id;
  return v_comment_id;
end;
$$;
revoke all on function public.add_dream_teacher_comment(text,uuid,text) from public, anon;
grant execute on function public.add_dream_teacher_comment(text,uuid,text) to authenticated;

create index if not exists dream_card_private_students_class_idx
  on public.dream_card_private_students(grade,class_number,student_number);
comment on table public.dream_card_private_students is '꿈 카드 제출 학생의 교사용 비공개 확인정보 및 실제 얼굴 사진 공개 동의 기록. 직접 조회 권한 없음.';
