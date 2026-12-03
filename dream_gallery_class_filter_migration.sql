-- 서여 꿈 전시관: 반별 작품관 공개 분류 조회용 추가 SQL
-- 개인정보(학년, 번호, 실제 이름)는 반환하지 않고, 승인된 카드의 card_id와 반 번호만 공개합니다.
-- 기존 dream_private_student_teacher_migration.sql 실행 후 한 번 실행하세요.

create or replace function public.get_public_dream_card_class_map()
returns table(card_id uuid, class_number smallint)
language sql
stable
security definer
set search_path = public
as $$
  select c.id, p.class_number
  from public.dream_cards c
  join public.dream_card_private_students p on p.card_id = c.id
  where c.status = 'approved'
    and p.class_number between 1 and 6;
$$;

revoke all on function public.get_public_dream_card_class_map() from public;
grant execute on function public.get_public_dream_card_class_map() to anon, authenticated;
