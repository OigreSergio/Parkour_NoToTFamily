-- ============================================================================
-- 0014 — La mappa del mondo: spot segnalati dalla community.
--
-- Decisione del titolare del 28/12/2026: sulla mappa si vedono anche gli spot
-- non verificati, riconoscibili dallo stato `community`. Chi li pubblica resta
-- l'admin (0012): un utente può proporre solo spot in attesa.
--
-- Livello, affollamento e fontanella possono essere vuoti: "nessuno l'ha
-- valutato" è diverso da "intermedio". Le colonne hanno gli stessi nomi usati
-- dal branch `claude/parkour-app-launch-plan-ki06d8`. Si può rieseguire.
-- ============================================================================
do $$
declare c record;
begin
  -- Solo lo schema di produzione: quello di 0001 ha colonne diverse.
  if not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'spots' and column_name = 'skill_level') then
    raise notice 'Schema senza skill_level: 0014 non si applica';
    return;
  end if;

  alter table public.spots
    alter column skill_level drop not null, alter column crowd_level drop not null, alter column has_fountain drop not null,
    add column if not exists external_id text, add column if not exists locality text, add column if not exists country text,
    add column if not exists completeness text not null default 'da_completare';
  create unique index if not exists spots_external_id_idx on public.spots (external_id);
  create index if not exists spots_lat_lng_idx on public.spots (lat, lng);

  -- I vincoli su `status` creati a mano non conoscono 'community'.
  for c in select conname from pg_constraint k
           where k.conrelid = 'public.spots'::regclass and k.contype = 'c'
             and k.conkey = (select array_agg(attnum) from pg_attribute where attrelid = k.conrelid and attname = 'status') loop
    execute format('alter table public.spots drop constraint %I', c.conname);
  end loop;
  alter table public.spots add constraint spots_status_check check (status in ('pending', 'verified', 'rejected', 'community'));

  drop policy if exists "0014 spot community visibili" on public.spots;
  create policy "0014 spot community visibili" on public.spots for select to anon, authenticated using (status = 'community');
  drop policy if exists "0014 foto degli spot community" on public.spot_photos;
  create policy "0014 foto degli spot community" on public.spot_photos for select to anon, authenticated
    using (exists (select 1 from public.spots s where s.id = spot_id and s.status = 'community'));
  drop policy if exists "0014 commenti degli spot community" on public.comments;
  create policy "0014 commenti degli spot community" on public.comments for select to anon, authenticated
    using (exists (select 1 from public.spots s where s.id = spot_id and s.status = 'community'));
end $$;

create or replace function public.gw_comments(p_spot uuid, p_viewer uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select coalesce(jsonb_agg(x), '[]') from (
    select c.id, c.body, c.created_at, c.user_id is not distinct from p_viewer as mine,
           (select i.name from pk_private.profile_info(c.user_id) i) as author
    from public.comments c join public.spots s on s.id = c.spot_id and s.status in ('verified', 'community')
    where c.spot_id = p_spot order by c.created_at desc limit 100) x;
$$;
