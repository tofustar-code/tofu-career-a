-- 서여 꿈 전시관: 전시 연도 및 학급 분류 필드 추가
-- Supabase SQL Editor에서 한 번 실행하세요.

alter table public.dream_cards
  add column if not exists exhibition_year integer,
  add column if not exists grade smallint,
  add column if not exists class_number smallint;

-- 기존 카드의 전시 연도는 기존 entry_year 값을 기본값으로 보존
update public.dream_cards
set exhibition_year = entry_year
where exhibition_year is null;

-- 학년/반은 새 신청부터 입력되므로 기존 데이터는 NULL로 유지

-- 욕설·비속어 등 금칙어의 DB 저장도 차단(공백·특수문자를 끼워 넣은 우회 입력 방지)
alter table public.dream_cards
  drop constraint if exists dream_cards_nickname_clean_check;

alter table public.dream_cards
  add constraint dream_cards_nickname_clean_check
  check (
    regexp_replace(lower(coalesce(nickname, '')), '[^가-힣ㄱ-ㅎㅏ-ㅣa-z0-9]', '', 'g')
    !~ '(시발|씨발|ㅅㅂ|병신|븅신|개새끼|새끼|좆|ㅈㄹ|지랄|염병|미친놈|미친년|닥쳐|꺼져|느금마|애미|창녀|걸레|섹스|보지|자지|강간|자살|죽어|한남충|한녀충)'
  );

create index if not exists dream_cards_exhibition_year_grade_class_idx
  on public.dream_cards (exhibition_year, grade, class_number)
  where status = 'approved';

alter table public.dream_cards
  drop constraint if exists dream_cards_grade_valid_check,
  drop constraint if exists dream_cards_class_number_valid_check;

alter table public.dream_cards
  add constraint dream_cards_grade_valid_check
    check (grade is null or grade between 1 and 3),
  add constraint dream_cards_class_number_valid_check
    check (class_number is null or class_number between 1 and 12);
