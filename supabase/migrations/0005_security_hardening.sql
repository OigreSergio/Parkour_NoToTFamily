-- ============================================================================
-- 0005 — Hardening di sicurezza (solo in avanti: non modifica le migrazioni
-- già consegnate). Chiude le falle F2, F3 e F4 dell'audit del 27/12/2026.
--
--   F2  il tetto di contenuto non si applicava a chi non aveva dichiarato la
--       data di nascita: ora il default è il più restrittivo.
--   F3  i visitatori anonimi vedevano l'intero catalogo: ora valgono lo stesso
--       tetto di default degli account senza onboarding.
--   F4  la tabella profiles era leggibile per intero (ruolo, stato): ora i
--       client leggono solo le colonne pubbliche.
--   +   content_allows() concedeva l'accesso se il tetto risultava NULL
--       (fail-open). Ora nega.
--
-- Eseguire nel SQL Editor di Supabase dopo 0004_guest_accounts.sql.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- F4 — profili: solo le colonne pubbliche
-- ----------------------------------------------------------------------------
-- Ruolo (admin/instructor) e stato di ban non devono essere elencabili da chi
-- non è admin. Le policy RLS restano; cambiano le colonne visibili.
revoke select on public.profiles from anon, authenticated;
grant select (id, display_name, created_at) on public.profiles to anon, authenticated;

-- ----------------------------------------------------------------------------
-- F2 — il tetto di default: nessun contenuto oltre il livello base finché
-- l'onboarding non ha dichiarato chi si è (età ed esperienza).
-- ----------------------------------------------------------------------------
create or replace function public.my_content_ceiling()
returns table (max_level text, max_difficulty int)
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  prof public.member_profiles%rowtype;
  band_lvl text;
  band_diff int;
  age_lvl text;
  age_diff int;
  member_age int;
  qualified boolean;
begin
  select * into prof from public.member_profiles where user_id = auth.uid();

  -- Anonimi, account senza profilo e account senza data di nascita: tetto di
  -- default (base, difficoltà 3). Prima era il catalogo completo: un minorenne
  -- che saltava l'onboarding vedeva tutto.
  if prof.user_id is null or prof.birth_date is null then
    return query select 'beginner'::text, 3;
    return;
  end if;

  select exists (
    select 1 from public.instructor_certifications c
    where c.user_id = prof.user_id and c.status = 'approved'
  ) into qualified;

  if prof.practitioner_type = 'instructor' and qualified then
    band_lvl := 'advanced';
    band_diff := 10;
  else
    select b.max_level, b.max_difficulty into band_lvl, band_diff
    from public.band_ceiling(coalesce(prof.verified_band, prof.experience_band)) b;
  end if;

  member_age := extract(year from age(current_date, prof.birth_date))::int;
  if member_age >= 18 then
    return query select band_lvl, band_diff;
    return;
  end if;

  select a.max_level, a.max_difficulty into age_lvl, age_diff
  from public.age_ceiling(member_age) a;

  return query select
    case when public.level_rank(age_lvl) < public.level_rank(band_lvl)
         then age_lvl else band_lvl end,
    least(age_diff, band_diff);
end;
$$;

-- ----------------------------------------------------------------------------
-- +  content_allows: se il tetto non c'è, si nega (prima si concedeva)
-- ----------------------------------------------------------------------------
create or replace function public.content_allows(lvl text, diff int)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select coalesce(
    (
      select public.level_rank(lvl) <= public.level_rank(c.max_level)
         and diff <= c.max_difficulty
      from public.my_content_ceiling() c
    ),
    false
  );
$$;

-- ----------------------------------------------------------------------------
-- F3 — video: niente accesso libero per gli anonimi
-- ----------------------------------------------------------------------------
-- Gli anonimi ricadono nel tetto di default (vedi my_content_ceiling). Gli
-- admin vedono tutto. Il resto dipende dal tetto del visitatore.
drop policy if exists "videos within the viewer's ceiling are readable" on public.videos;
create policy "videos within the viewer's ceiling are readable"
  on public.videos for select
  using (
    public.is_admin()
    or public.content_allows(level, difficulty)
  );
