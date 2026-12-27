-- ============================================================================
-- 0006 — Privacy dei dati degli utenti (solo in avanti).
--
-- Regola: i dati personali di un membro li vedono il membro stesso, l'admin
-- e, dove il prodotto lo prevede, gli altri membri della stessa conversazione.
-- Il pubblico anonimo non vede nessun dato personale.
--
--   P1  profiles: il nome non è più leggibile da chi non è loggato. Un membro
--       vede il proprio profilo, quello di chi condivide con lui una
--       conversazione, e l'admin vede tutti.
--   P2  spot_likes: non si vede più chi ha messo like a cosa. Il conteggio
--       resta pubblico tramite la vista spot_like_counts.
--   P3  spots.submitted_by: il pubblico anonimo non vede l'autore di uno spot.
--   P4  tabelle personali: il ruolo anon perde ogni privilegio di lettura.
--       Le RLS già negavano; questo è un secondo livello, indipendente dalle
--       policy.
--
-- Eseguire nel SQL Editor di Supabase dopo 0005_security_hardening.sql.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- P1 — profili
-- ----------------------------------------------------------------------------
-- Due membri che condividono una conversazione si vedono il nome. Nessun altro.
create or replace function public.shares_conversation_with(target uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.conversation_members mine
    join public.conversation_members theirs
      on theirs.conversation_id = mine.conversation_id
    where mine.user_id = auth.uid()
      and theirs.user_id = target
  );
$$;

revoke execute on function public.shares_conversation_with(uuid) from public, anon;
grant execute on function public.shares_conversation_with(uuid) to authenticated;

revoke select on public.profiles from anon;
drop policy if exists "profiles are readable by everyone" on public.profiles;

create policy "profiles readable by owner, admin and conversation peers"
  on public.profiles for select
  to authenticated
  using (
    id = auth.uid()
    or public.is_admin()
    or public.shares_conversation_with(id)
  );

-- ----------------------------------------------------------------------------
-- P2 — like: chi ha messo like a cosa resta privato; il conteggio è pubblico
-- ----------------------------------------------------------------------------
drop policy if exists "likes are readable by everyone" on public.spot_likes;

create policy "members read their own likes, admins read all"
  on public.spot_likes for select
  to authenticated
  using (user_id = auth.uid() or public.is_admin());

-- La vista gira con i privilegi del proprietario (security_invoker = false):
-- espone solo spot e conteggio, mai user_id.
create or replace view public.spot_like_counts
with (security_invoker = false)
as
  select spot_id, count(*)::int as likes
  from public.spot_likes
  group by spot_id;

grant select on public.spot_like_counts to anon, authenticated;

-- ----------------------------------------------------------------------------
-- P3 — autore dello spot non visibile al pubblico anonimo
-- ----------------------------------------------------------------------------
-- Il privilegio di tabella va tolto prima: con il grant di tabella il revoke
-- per colonna non avrebbe effetto. Poi si concedono solo le colonne pubbliche.
revoke select on public.spots from anon;
grant select (id, name, description, location, photo_urls, difficulty, water,
              status, created_at)
  on public.spots to anon;

-- ----------------------------------------------------------------------------
-- P4 — il pubblico anonimo non legge tabelle personali (secondo livello)
-- ----------------------------------------------------------------------------
revoke select on
  public.member_profiles,
  public.legal_acceptances,
  public.instructor_certifications,
  public.experience_quiz_attempts,
  public.conversations,
  public.conversation_members,
  public.messages,
  public.spot_moderation_events,
  public.spot_likes
from anon;
