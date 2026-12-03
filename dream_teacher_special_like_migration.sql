-- 서여 꿈 전시관: 담임교사 초대 링크 기반 특별 좋아요 기능
-- dream_private_student_teacher_migration.sql 적용 후 실행하세요.

create table if not exists public.dream_teacher_special_likes (
  id uuid primary key default gen_random_uuid(),
  invite_token uuid not null references public.dream_teacher_invites(token) on delete cascade,
  card_id uuid not null references public.dream_cards(id) on delete cascade,
  created_at timestamptz not null default now(),
  constraint dream_teacher_special_likes_unique unique(invite_token, card_id)
);

alter table public.dream_teacher_special_likes enable row level security;
revoke all on public.dream_teacher_special_likes from public, anon, authenticated;

create or replace function public.add_dream_teacher_special_like(invite_token text, target_card_id uuid)
returns bigint
language plpgsql security definer
set search_path = public, auth
as $$
declare v_invite record; v_count bigint;
begin
  if auth.uid() is null then raise exception '교사 초대 링크 인증이 필요합니다.'; end if;
  select i.grade,i.class_number into v_invite
  from public.dream_teacher_invites i
  where i.token=invite_token::uuid and i.revoked_at is null and i.expires_at>now();
  if not found then raise exception '유효하지 않거나 만료된 초대 링크입니다.'; end if;
  if not exists (
    select 1 from public.dream_cards c
    join public.dream_card_private_students p on p.card_id=c.id
    where c.id=target_card_id and c.status='approved'
      and p.grade=v_invite.grade and p.class_number=v_invite.class_number
  ) then raise exception '초대된 학급의 승인된 카드에만 특별 좋아요를 남길 수 있습니다.'; end if;
  insert into public.dream_teacher_special_likes(invite_token,card_id)
  values(invite_token::uuid,target_card_id) on conflict(invite_token,card_id) do nothing;
  select count(*) into v_count from public.dream_teacher_special_likes where card_id=target_card_id;
  return v_count;
end;
$$;
revoke all on function public.add_dream_teacher_special_like(text,uuid) from public, anon;
grant execute on function public.add_dream_teacher_special_like(text,uuid) to authenticated;

create or replace function public.get_dream_teacher_special_like_counts(invite_token text)
returns table(card_id uuid, like_count bigint, has_liked boolean)
language plpgsql security definer
set search_path = public, auth
as $$
declare v_invite record; v_token uuid := invite_token::uuid;
begin
  if auth.uid() is null then raise exception '교사 초대 링크 인증이 필요합니다.'; end if;
  select i.grade,i.class_number into v_invite
  from public.dream_teacher_invites i
  where i.token=v_token and i.revoked_at is null and i.expires_at>now();
  if not found then raise exception '유효하지 않거나 만료된 초대 링크입니다.'; end if;
  return query
  select c.id, count(l.id)::bigint, bool_or(l.invite_token=v_token)
  from public.dream_cards c
  join public.dream_card_private_students p on p.card_id=c.id
  left join public.dream_teacher_special_likes l on l.card_id=c.id
  where p.grade=v_invite.grade and p.class_number=v_invite.class_number and c.status='approved'
  group by c.id;
end;
$$;
revoke all on function public.get_dream_teacher_special_like_counts(text) from public, anon;
grant execute on function public.get_dream_teacher_special_like_counts(text) to authenticated;
