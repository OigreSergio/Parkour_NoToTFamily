-- ============================================================================
-- 0017 — Avviso di sicurezza v2 e Termini v3, con prova di cosa è stato accettato.
--
-- Decisione del titolare del 28/12/2026: chi ha poca esperienza va scoraggiato
-- dall'allenarsi senza un allenatore qualificato; chi è avanzato dichiara di
-- conoscere i rischi e di rispondere delle proprie scelte.
--
-- Non è un esonero (art. 1229 c.c., artt. 33 e 36 Codice del consumo): serve a
-- dimostrare che la persona è stata informata, con quale testo e quando.
-- Si può rieseguire. Il cambio di versione fa ricomparire l'avviso a tutti.
-- ============================================================================
create or replace function public.current_safety_notice_version()
returns text language sql immutable
as $$ select 'v2'::text $$;

alter table public.safety_acknowledgements
  add column if not exists experience    text check (experience in ('beginner', 'experienced')),
  add column if not exists terms_version text;

comment on column public.safety_acknowledgements.experience is
  'Quale delle due dichiarazioni dell''avviso ha confermato: poca esperienza o esperto.';
comment on column public.safety_acknowledgements.terms_version is
  'Versione dei Termini di servizio accettata insieme all''avviso.';

-- La prova vale solo se non la può scrivere a piacere chi la firma: la data la
-- mette il database e l'impronta deve essere quella del testo pubblicato.
revoke insert on public.safety_acknowledgements from anon, authenticated;
grant insert (user_id, version, text_sha256, experience, terms_version)
  on public.safety_acknowledgements to authenticated;

drop policy if exists "0017 solo il testo pubblicato" on public.safety_acknowledgements;
create policy "0017 solo il testo pubblicato" on public.safety_acknowledgements
  as restrictive for insert to authenticated
  with check (
    version = 'v2'
    and text_sha256 = '777c6e8fc4b8dfad8f1c157faf3230afebbf9b7755e6c71b6b0bcbc3263ab563'
    and experience is not null
    and terms_version = '3'
  );

-- I Termini accettati al momento dell'iscrizione, anche da chi poi non apre la mappa.
create table if not exists pk_private.terms_acceptances (
  user_id     uuid not null references auth.users (id) on delete cascade,
  version     text not null,
  accepted_at timestamptz not null default now(),
  primary key (user_id, version)
);
alter table pk_private.terms_acceptances enable row level security;

create or replace function public.gw_terms_accepted(p_user uuid, p_version text)
returns void
language sql security definer set search_path = ''
as $$
  insert into pk_private.terms_acceptances (user_id, version) values (p_user, p_version)
  on conflict do nothing;
$$;
revoke all on function public.gw_terms_accepted(uuid, text) from public, anon, authenticated;
grant execute on function public.gw_terms_accepted(uuid, text) to service_role;

-- L'informativa promette 12 mesi per le segnalazioni: 0016 puliva solo il registro.
create or replace function public.gw_maintenance()
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  perform public.gw_cleanup();
  perform public.pseudonymise_deleted_accounts();
  perform public.purge_old_moderation_events();
  delete from public.reports where created_at < now() - interval '12 months';
end $$;
revoke all on function public.gw_maintenance() from public, anon, authenticated;
grant execute on function public.gw_maintenance() to service_role;
