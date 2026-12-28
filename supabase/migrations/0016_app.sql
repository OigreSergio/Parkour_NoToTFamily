-- ============================================================================
-- 0016 — Le tabelle dell'app: presa d'atto, contributi, moderazione, video.
--
-- Raccoglie le migrazioni 0005-0009 e 0011 del branch
-- `claude/parkour-app-launch-plan-ki06d8`, mai applicate, rese rieseguibili e
-- allineate a 0012-0015. Restano fuori: la correzione della chat (già in 0013),
-- gli accessi tramite genitore, che richiedono un servizio non ancora scritto,
-- e la 0010, sostituita qui sotto.
--
-- Solo per lo schema di produzione: quello di 0001 ha tabelle diverse.
-- ============================================================================

-- Vincoli creati a mano, con valori che non conoscono il catalogo dell'app.
do $$
declare c record;
begin
  for c in select k.conname from pg_constraint k
           where k.conrelid = 'public.videos'::regclass and k.contype = 'c'
             and k.conkey <@ (select array_agg(attnum) from pg_attribute where attrelid = k.conrelid
                              and attname in ('level', 'category', 'status', 'min_entitlement')) loop
    execute format('alter table public.videos drop constraint %I', c.conname);
  end loop;
end $$;

alter table public.profiles
  add column if not exists age_confirmed_at        timestamptz,
  add column if not exists supervised              boolean not null default false,
  add column if not exists supervisor_confirmed_at timestamptz,
  add column if not exists chat_enabled            boolean not null default true,
  add column if not exists deletion_requested_at   timestamptz;

comment on column public.profiles.supervised is
  'Account aperto da un adulto per un minore sotto i 16 anni che lo usa sotto '
  'la sua supervisione. Il titolare dell''account è l''adulto: non esiste un '
  'account del minore, quindi non si tratta nessuna email di minore e non '
  'scatta l''art. 8 GDPR.';

comment on column public.profiles.chat_enabled is
  'Sugli account supervisionati nasce false: il rischio più serio in una '
  'community aperta è il contatto adulto-minore. Il genitore può attivarla. '
  'Il vincolo è applicato nelle policy di messages/chat_members, non solo in UI.';

comment on column public.profiles.deletion_requested_at is
  'Inizio dei 30 giorni di grazia prima della cancellazione definitiva '
  '(art. 17 GDPR). Alla scadenza i messaggi vengono pseudonimizzati, non '
  'rimossi dalle conversazioni altrui.';

-- Un account supervisionato deve avere una conferma dell'adulto: senza, è solo
-- un flag messo a caso.
alter table public.profiles
  drop constraint if exists profiles_supervised_needs_confirmation;
alter table public.profiles
  add constraint profiles_supervised_needs_confirmation
  check (not supervised or supervisor_confirmed_at is not null);

-- L'utente può cambiare solo ciò che è suo, e mai il proprio ruolo.
-- Il privilegio va tolto dall'intera tabella prima di darlo per colonne.
revoke update on public.profiles from authenticated;
grant update (username, avatar_url, chat_enabled, deletion_requested_at)
  on public.profiles to authenticated;

-- ----------------------------------------------------------------------------
-- Il testo del gate di sicurezza, versionato
-- ----------------------------------------------------------------------------
-- La versione corrente vive qui, in una sola funzione. Quando il testo cambia:
-- nuova migration che la ridefinisce, e il gate ricompare a tutti.
--
-- Deve restare allineata a `mobile/assets/legal/safety_notice_<versione>.md` e
-- alla costante nel client. Il test `safety_notice_test.dart` verifica che
-- l'hash del file corrisponda a quello che il client dichiara.
create or replace function public.current_safety_notice_version()
returns text
language sql
immutable
as $$ select 'v1'::text $$;

-- ----------------------------------------------------------------------------
-- safety_acknowledgements — la presa d'atto, registrata
-- ----------------------------------------------------------------------------
-- Senza registrazione il gate in giudizio vale zero: serve poter dimostrare
-- *quale testo esatto* è stato mostrato e *quando*. Da qui version + hash.
create table if not exists public.safety_acknowledgements (
  user_id     uuid not null references auth.users (id) on delete cascade,
  version     text not null,
  text_sha256 text not null,
  accepted_at timestamptz not null default now(),
  revoked_at  timestamptz,
  primary key (user_id, version)
);

comment on table public.safety_acknowledgements is
  'Presa d''atto del carattere informativo della mappa e assunzione del '
  'rischio. NON è un esonero di responsabilità: verso un consumatore una '
  'clausola che limita la responsabilità per danni alla persona è nulla '
  '(artt. 33 e 36 Cod. Consumo; art. 1229 c.c. per dolo e colpa grave).';

comment on column public.safety_acknowledgements.revoked_at is
  'Revoca. La riga resta: cancellarla distruggerebbe la prova che a suo tempo '
  'il testo era stato accettato.';

alter table public.safety_acknowledgements enable row level security;

drop policy if exists "ognuno legge le proprie prese d''atto" on public.safety_acknowledgements;
create policy "ognuno legge le proprie prese d''atto"
  on public.safety_acknowledgements for select
  to authenticated
  using (user_id = auth.uid());

drop policy if exists "ognuno registra la propria presa d''atto" on public.safety_acknowledgements;
create policy "ognuno registra la propria presa d''atto"
  on public.safety_acknowledgements for insert
  to authenticated
  with check (user_id = auth.uid());

-- L'update serve solo per revocare o riaccettare. Il testo e l'hash non si
-- toccano: sono il contenuto della prova.
drop policy if exists "ognuno revoca o riaccetta la propria" on public.safety_acknowledgements;
create policy "ognuno revoca o riaccetta la propria"
  on public.safety_acknowledgements for update
  to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid());

revoke update on public.safety_acknowledgements from authenticated;
grant update (revoked_at) on public.safety_acknowledgements to authenticated;

-- ----------------------------------------------------------------------------
-- Il controllo, isolato dalla RLS
-- ----------------------------------------------------------------------------
create or replace function public.has_accepted_safety_notice()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.safety_acknowledgements a
    where a.user_id = auth.uid()
      and a.version = public.current_safety_notice_version()
      and a.revoked_at is null
  );
$$;

revoke all on function public.has_accepted_safety_notice() from public;
grant execute on function public.has_accepted_safety_notice() to authenticated;

-- ----------------------------------------------------------------------------
-- Niente spot senza presa d'atto
-- ----------------------------------------------------------------------------
-- RESTRICTIVE: si combina in AND con le policy esistenti su `spots`, che
-- restano intatte. Chi rifiuta il gate vede la mappa vuota **anche
-- interrogando l'API a mano** — un rifiuto aggirabile disattivando JavaScript
-- non sarebbe un rifiuto.
--
-- L'autore vede sempre i propri spot (deve poter seguire una proposta in
-- attesa) e l'admin sempre tutto (altrimenti la moderazione si autobloccherebbe).
--
-- Nota: perché questo valga anche per chi non ha un account, il client apre una
-- sessione anonima (Supabase Auth → Anonymous sign-ins, da abilitare nella
-- dashboard). Senza quella, un visitatore non autenticato non ha `auth.uid()`
-- e questa policy gli nega gli spot in blocco.
drop policy if exists "spot solo dopo la presa d'atto" on public.spots;
create policy "spot solo dopo la presa d'atto"
  on public.spots as restrictive for select
  to authenticated
  using (
    public.has_accepted_safety_notice()
    or author_id = auth.uid()
    or public.is_admin()
  );

-- ----------------------------------------------------------------------------
-- La chat non è per gli account supervisionati, salvo scelta del genitore
-- ----------------------------------------------------------------------------
create or replace function public.can_use_chat()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select coalesce(
    (select p.chat_enabled and not coalesce(p.banned, false)
       from public.profiles p where p.id = auth.uid()),
    false
  );
$$;

revoke all on function public.can_use_chat() from public;
grant execute on function public.can_use_chat() to authenticated;

drop policy if exists "chat disattivabile per account supervisionati" on public.messages;
create policy "chat disattivabile per account supervisionati"
  on public.messages as restrictive for insert
  to authenticated
  with check (public.can_use_chat());

drop policy if exists "chat disattivabile per account supervisionati" on public.chat_members;
create policy "chat disattivabile per account supervisionati"
  on public.chat_members as restrictive for insert
  to authenticated
  with check (public.can_use_chat());



alter table public.spots alter column skill_level  drop not null;
alter table public.spots alter column crowd_level  drop not null;
alter table public.spots alter column has_fountain drop not null;

comment on column public.spots.skill_level is
  'principiante | intermedio | avanzato, oppure NULL = nessuno l''ha valutato. '
  'NULL non è un buco da riempire con un default: è l''unica risposta onesta '
  'finché qualcuno non ci va.';

comment on column public.spots.has_fountain is
  'NULL = non lo sappiamo. Diverso da false, che significa "abbiamo guardato e '
  'non c''è". La differenza conta per chi parte con una borraccia mezza vuota.';

-- ----------------------------------------------------------------------------
-- Località e paese, campi veri
-- ----------------------------------------------------------------------------
-- Erano sepolti nella descrizione («Bologna, Italia. Dalla lista community…»),
-- che è anche l'unico posto in cui la si poteva leggere. Estratti da
-- clean_spots.py, servono al cruscotto di copertura e ai filtri.
alter table public.spots
  add column if not exists locality text,
  add column if not exists country  text;

create index if not exists spots_country_idx on public.spots (country);

-- ----------------------------------------------------------------------------
-- Stato di completezza
-- ----------------------------------------------------------------------------
alter table public.spots
  add column if not exists completeness text not null default 'da_completare';

alter table public.spots drop constraint if exists spots_completeness_check;
alter table public.spots add constraint spots_completeness_check
  check (completeness in ('da_completare', 'arricchito', 'verificato'));

comment on column public.spots.completeness is
  'da_completare = solo coordinate e nome; arricchito = toponimo reale, '
  'contesto OSM e almeno una foto con licenza; verificato = una persona c''è '
  'stata e l''ha descritto. Serve a distinguere sulla mappa gli spot raccontati '
  'dai segnaposto, invece di farli sembrare la stessa cosa.';

create index if not exists spots_completeness_idx on public.spots (completeness);

-- ----------------------------------------------------------------------------
-- Provenienza delle foto
-- ----------------------------------------------------------------------------
-- `spot_photos` aveva solo (id, spot_id, url, position). Mancava tutto ciò che
-- serve per pubblicare legalmente una foto: Mapillary è CC-BY-SA 4.0 e
-- Wikimedia Commons richiede l'attribuzione. Senza questi campi le uniche foto
-- pubblicabili sarebbero quelle caricate dagli utenti.
alter table public.spot_photos
  add column if not exists source     text,
  add column if not exists author     text,
  add column if not exists license    text,
  add column if not exists source_url text,
  add column if not exists created_at timestamptz not null default now();

alter table public.spot_photos drop constraint if exists spot_photos_source_check;
alter table public.spot_photos add constraint spot_photos_source_check
  check (source is null or source in ('mapillary', 'wikimedia', 'community'));

-- Una foto di terzi senza licenza nota non va pubblicata. Il vincolo lo rende
-- impossibile invece di lasciarlo alla disciplina di chi scrive il codice.
alter table public.spot_photos drop constraint if exists spot_photos_credit_required;
alter table public.spot_photos add constraint spot_photos_credit_required
  check (source is null or source = 'community' or (author is not null and license is not null));

-- ----------------------------------------------------------------------------
-- Il percorso "Inizia da qui"
-- ----------------------------------------------------------------------------
alter table public.videos
  add column if not exists is_starter  boolean not null default false,
  add column if not exists order_index integer;

create index if not exists videos_starter_idx on public.videos (is_starter, order_index);

-- ----------------------------------------------------------------------------
-- Segnalazioni: due lacune che bloccano gli obblighi DSA
-- ----------------------------------------------------------------------------
-- `reports` aveva (id, reporter_id, post_id, comment_id, message_id, reason,
-- created_at). Mancava `spot_id`, quindi **uno spot pericoloso non era
-- segnalabile** — su una mappa di luoghi fisici è la segnalazione che conta di
-- più. E mancava qualunque stato, quindi non c'era modo di sapere se una
-- segnalazione fosse stata trattata, né di documentarlo.
alter table public.reports
  add column if not exists spot_id     uuid references public.spots (id) on delete cascade,
  add column if not exists status      text not null default 'aperta',
  add column if not exists resolution  text,
  add column if not exists resolved_at timestamptz,
  add column if not exists resolved_by uuid references public.profiles (id) on delete set null;

alter table public.reports drop constraint if exists reports_status_check;
alter table public.reports add constraint reports_status_check
  check (status in ('aperta', 'in_esame', 'accolta', 'respinta'));

create index if not exists reports_status_idx on public.reports (status, created_at);

comment on column public.reports.resolution is
  'Motivazione della decisione, da comunicare a chi ha segnalato e all''autore '
  'del contenuto: art. 17 DSA (statement of reasons).';

-- ----------------------------------------------------------------------------
-- Contributi della community su uno spot
-- ----------------------------------------------------------------------------
-- Livello, affollamento e "cosa ci si allena" non esistono in nessuna API:
-- l'unica fonte è chi c'è stato. Questa tabella raccoglie le proposte, che
-- passano dalla moderazione come una proposta di spot.
create table if not exists public.spot_contributions (
  id           uuid primary key default gen_random_uuid(),
  spot_id      uuid not null references public.spots (id) on delete cascade,
  author_id    uuid not null references public.profiles (id) on delete cascade,
  description  text,
  skill_level  text,
  crowd_level  text,
  has_fountain boolean,
  status       text not null default 'pending'
                 check (status in ('pending', 'accepted', 'rejected')),
  review_note  text,
  created_at   timestamptz not null default now(),
  reviewed_at  timestamptz,
  reviewed_by  uuid references public.profiles (id) on delete set null
);

create index if not exists spot_contributions_spot_idx
  on public.spot_contributions (spot_id, status);

alter table public.spot_contributions enable row level security;

drop policy if exists "ognuno vede i propri contributi, gli admin tutti" on public.spot_contributions;
create policy "ognuno vede i propri contributi, gli admin tutti"
  on public.spot_contributions for select
  to authenticated
  using (author_id = auth.uid() or public.is_admin());

drop policy if exists "gli utenti contribuiscono come sé stessi" on public.spot_contributions;
create policy "gli utenti contribuiscono come sé stessi"
  on public.spot_contributions for insert
  to authenticated
  with check (author_id = auth.uid() and status = 'pending');

drop policy if exists "gli admin moderano i contributi" on public.spot_contributions;
create policy "gli admin moderano i contributi"
  on public.spot_contributions for update
  to authenticated
  using (public.is_admin())
  with check (public.is_admin());

-- ----------------------------------------------------------------------------
-- Verifica dopo l'applicazione
-- ----------------------------------------------------------------------------
--   select completeness, count(*) from spots group by 1;
--     → nessuno spot 'arricchito' o 'verificato' senza qualcosa da mostrare
--   select count(*) from spots where skill_level is null;
--     → deve essere alto: è il numero di spot che nessuno ha ancora valutato
--   insert into spot_photos(spot_id, url, source) values (…, …, 'mapillary');
--     → deve FALLIRE: manca il credito


alter table public.blocked_users enable row level security;

drop policy if exists "ognuno vede e gestisce i propri blocchi" on public.blocked_users;
create policy "ognuno vede e gestisce i propri blocchi"
  on public.blocked_users for all
  to authenticated
  using (blocker_id = auth.uid())
  with check (blocker_id = auth.uid());

comment on table public.blocked_users is
  'Chi ha bloccato chi. La lista di un utente è visibile solo a lui: sapere di '
  'essere stati bloccati è un''informazione che non spetta a chi blocca dare.';

-- Uno dei due ha bloccato l'altro?
create or replace function public.is_blocked_between(a uuid, b uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.blocked_users
    where (blocker_id = a and blocked_id = b)
       or (blocker_id = b and blocked_id = a)
  );
$$;

revoke all on function public.is_blocked_between(uuid, uuid) from public;
grant execute on function public.is_blocked_between(uuid, uuid) to authenticated;

-- ----------------------------------------------------------------------------
-- Il blocco vale davvero, non solo nell'interfaccia
-- ----------------------------------------------------------------------------
-- In una conversazione a due, se uno dei due ha bloccato l'altro nessuno dei
-- due scrive più. Nasconderlo solo lato client lascerebbe passare i messaggi
-- via API: un blocco aggirabile con curl non è un blocco.
create or replace function public.can_write_to_chat(target_chat uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select not exists (
    select 1
    from public.chat_members other
    join public.chats c on c.id = other.chat_id
    where other.chat_id = target_chat
      and c.is_group = false
      and other.user_id <> auth.uid()
      and public.is_blocked_between(auth.uid(), other.user_id)
  );
$$;

revoke all on function public.can_write_to_chat(uuid) from public;
grant execute on function public.can_write_to_chat(uuid) to authenticated;

drop policy if exists "niente messaggi fra utenti che si sono bloccati" on public.messages;
create policy "niente messaggi fra utenti che si sono bloccati"
  on public.messages as restrictive for insert
  to authenticated
  with check (public.can_write_to_chat(chat_id));

-- ----------------------------------------------------------------------------
-- Limite di frequenza, applicato dal database
-- ----------------------------------------------------------------------------
-- Un limite scritto nel client non è un limite: chi vuole inondare una chat non
-- passa dal client. Questo trigger è la versione che conta.
--
-- 20 messaggi al minuto: una conversazione concitata ne fa una decina, uno
-- script ne farebbe migliaia.
create or replace function public.enforce_message_rate_limit()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  recent integer;
begin
  select count(*) into recent
  from public.messages
  where sender_id = new.sender_id
    and created_at > now() - interval '1 minute';

  if recent >= 20 then
    raise exception 'Troppi messaggi: aspetta qualche secondo.'
      using errcode = '53400';
  end if;

  return new;
end;
$$;

drop trigger if exists messages_rate_limit on public.messages;
create trigger messages_rate_limit
  before insert on public.messages
  for each row execute function public.enforce_message_rate_limit();

-- Senza questo indice il conteggio scandisce l'intera tabella a ogni messaggio.
create index if not exists messages_sender_recent_idx
  on public.messages (sender_id, created_at desc);

-- ----------------------------------------------------------------------------
-- Solo con email confermata
-- ----------------------------------------------------------------------------
-- Una chat aperta a indirizzi non verificati è una chat aperta a chiunque, e
-- rende inutile il ban: basta rifarsi un account con un'email inventata.
create or replace function public.has_confirmed_email()
returns boolean
language sql
stable
security definer
set search_path = auth, public
as $$
  select coalesce(
    (select u.email_confirmed_at is not null
       from auth.users u where u.id = auth.uid()),
    false
  );
$$;

revoke all on function public.has_confirmed_email() from public;
grant execute on function public.has_confirmed_email() to authenticated;

drop policy if exists "serve un'email confermata per scrivere" on public.messages;
create policy "serve un'email confermata per scrivere"
  on public.messages as restrictive for insert
  to authenticated
  with check (public.has_confirmed_email());

-- ----------------------------------------------------------------------------
-- Cancellare i propri messaggi
-- ----------------------------------------------------------------------------
-- Solo i propri, e solo cancellarli: un messaggio già letto non si riscrive.
drop policy if exists "ognuno cancella i propri messaggi" on public.messages;
create policy "ognuno cancella i propri messaggi"
  on public.messages for delete
  to authenticated
  using (sender_id = auth.uid());

-- ----------------------------------------------------------------------------
-- Cancellazione dell'account: pseudonimizzare, non cancellare
-- ----------------------------------------------------------------------------
-- Alla scadenza dei 30 giorni di grazia, i messaggi già inviati **restano**
-- nelle conversazioni, senza più un autore identificabile.
--
-- Non è una scorciatoia: cancellarli toglierebbe agli altri partecipanti metà
-- della loro conversazione, e loro non hanno chiesto niente. È il bilanciamento
-- standard fra l'art. 17 GDPR e l'interesse legittimo degli altri interessati,
-- e va scritto nell'informativa perché l'utente lo sappia prima di cancellarsi.
create or replace function public.pseudonymise_deleted_accounts()
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  affected integer := 0;
  victim   uuid;
begin
  for victim in
    select id from public.profiles
    where deletion_requested_at is not null
      and deletion_requested_at < now() - interval '30 days'
  loop
    -- L'autore diventa nullo: il messaggio resta leggibile, la persona no.
    update public.messages set sender_id = null where sender_id = victim;

    delete from public.spot_contributions where author_id = victim;
    delete from public.chat_members         where user_id  = victim;
    delete from public.blocked_users        where blocker_id = victim or blocked_id = victim;
    delete from public.profiles             where id = victim;

    -- La riga in auth.users va rimossa a parte, con l'Admin API: da SQL non è
    -- raggiungibile. Vedi docs/OPS_TODO.md.
    affected := affected + 1;
  end loop;

  return affected;
end;
$$;

revoke all on function public.pseudonymise_deleted_accounts() from public;

comment on function public.pseudonymise_deleted_accounts() is
  'Da schedulare (pg_cron, giornaliero). Chiude le richieste di cancellazione '
  'scadute. Se non gira, il pulsante "elimina account" segna soltanto una data '
  'e non cancella niente — cioè il diritto dell''art. 17 resta sulla carta.';

-- `sender_id` deve poter essere nullo perché la pseudonimizzazione funzioni.
alter table public.messages alter column sender_id drop not null;

comment on column public.messages.sender_id is
  'NULL = account eliminato. Il messaggio resta nella conversazione degli '
  'altri partecipanti, senza autore.';

-- ----------------------------------------------------------------------------
-- Verifica dopo l'applicazione
-- ----------------------------------------------------------------------------
--   select * from chats limit 1;      -- 200 e lista vuota, non più 500
--   -- 21 insert di fila nello stesso minuto → il 21° deve fallire con 53400
--   -- bloccato A→B, poi B scrive nella chat diretta → deve fallire
--   -- utente con email non confermata che scrive → deve fallire


drop policy if exists "premium videos require a subscription" on public.videos;
drop policy if exists "subscribers watch premium videos"      on public.videos;
drop policy if exists "entitlements gate videos"              on public.videos;

drop policy if exists "i video sono di tutti" on public.videos;
create policy "i video sono di tutti"
  on public.videos for select
  to authenticated
  using (true);

comment on table public.videos is
  'Catalogo dei video. Leggibile da chiunque, anche senza account e senza aver '
  'accettato il gate di sicurezza: per chi inizia è la porta d''ingresso, e '
  'guardare un video non comporta nessun rischio da segnalare.';

-- ----------------------------------------------------------------------------
-- Quello che serve al percorso per chi inizia
-- ----------------------------------------------------------------------------
alter table public.videos
  add column if not exists description  text,
  add column if not exists safety_note  text,
  add column if not exists author       text,
  add column if not exists source       text not null default 'youtube',
  add column if not exists stage        text;

comment on column public.videos.safety_note is
  'La riga di sicurezza specifica di questa tappa. Non è la stessa per tutti: '
  'quello che serve sapere prima di una rullata non è quello che serve prima '
  'di un salto di precisione.';

comment on column public.videos.author is
  'Chi ha fatto il video. Verificato via oEmbed al momento del seed, non '
  'trascritto a mano: attribuire un video alla persona sbagliata è peggio che '
  'non attribuirlo.';

comment on column public.videos.stage is
  'La tappa del percorso "Inizia da qui" (riscaldamento, atterraggio, …). '
  'NULL per i video che non ne fanno parte.';

-- Una tappa del percorso deve avere una posizione: senza, l'ordine dipende
-- dall'ordine di inserimento, che non è un ordine didattico.
alter table public.videos drop constraint if exists videos_starter_needs_order;
alter table public.videos add constraint videos_starter_needs_order
  check (not is_starter or order_index is not null);

create unique index if not exists videos_starter_stage_idx
  on public.videos (stage) where is_starter;

-- ----------------------------------------------------------------------------
-- La scrittura resta agli admin
-- ----------------------------------------------------------------------------
drop policy if exists "solo gli admin curano il catalogo" on public.videos;
create policy "solo gli admin curano il catalogo"
  on public.videos for all
  to authenticated
  using (public.is_admin())
  with check (public.is_admin());

-- ----------------------------------------------------------------------------
-- Verifica dopo l'applicazione
-- ----------------------------------------------------------------------------
--   -- da anonimo, senza presa d'atto del gate: i video si devono vedere
--   select count(*) from videos;
--   -- nessun video "starter" senza posizione
--   select count(*) from videos where is_starter and order_index is null;  -- 0


drop policy if exists "una segnalazione la vedono solo chi l''ha fatta e i moderatori"
  on public.reports;
create policy "una segnalazione la vedono solo chi l''ha fatta e i moderatori"
  on public.reports as restrictive for select
  to anon, authenticated
  using (reporter_id = auth.uid() or public.is_admin());

comment on table public.reports is
  'Segnalazioni della community. Chi segnala vede le proprie, i moderatori '
  'tutte, nessun altro nessuna. Chi viene segnalato non sa chi l''ha fatto.';

-- ----------------------------------------------------------------------------
-- Stessa lettura aperta su due tabelle che non dovrebbero averla
-- ----------------------------------------------------------------------------
-- `post_saves` (user_id, post_id) dice cosa una persona ha salvato: sono i suoi
-- interessi, e non riguardano nessun altro. `entitlements` (user_id, active)
-- dice se ha un abbonamento — informazione che oggi non serve a niente, visto
-- che il servizio è gratuito, ma che resta esposta.
alter table public.post_saves enable row level security;
drop policy if exists "i salvataggi sono affari propri" on public.post_saves;
create policy "i salvataggi sono affari propri"
  on public.post_saves as restrictive for select
  to anon, authenticated
  using (user_id = auth.uid());

alter table public.entitlements enable row level security;
drop policy if exists "gli entitlement sono affari propri" on public.entitlements;
create policy "gli entitlement sono affari propri"
  on public.entitlements as restrictive for select
  to anon, authenticated
  using (user_id = auth.uid() or public.is_admin());

-- ----------------------------------------------------------------------------
-- Si può segnalare anche uno spot e una persona
-- ----------------------------------------------------------------------------
-- `spot_id` lo aggiunge la 0006. Manca il bersaglio «profilo»: senza, non c'è
-- modo di segnalare un utente molesto se non attraverso un suo messaggio, e su
-- una community con minori è la segnalazione che serve di più.
alter table public.reports
  add column if not exists profile_id uuid references public.profiles (id) on delete cascade;

-- Una segnalazione senza bersaglio non è una segnalazione.
alter table public.reports drop constraint if exists reports_needs_target;
alter table public.reports add constraint reports_needs_target
  check (
    num_nonnulls(spot_id, post_id, comment_id, message_id, profile_id) = 1
  );

-- Nessuno segnala sé stesso, e nessuno segnala a nome di un altro.
drop policy if exists "si segnala come sé stessi" on public.reports;
create policy "si segnala come sé stessi"
  on public.reports for insert
  to authenticated
  with check (reporter_id = auth.uid() and profile_id is distinct from auth.uid());

drop policy if exists "i moderatori trattano le segnalazioni" on public.reports;
create policy "i moderatori trattano le segnalazioni"
  on public.reports for update
  to authenticated
  using (public.is_admin())
  with check (public.is_admin());

-- ----------------------------------------------------------------------------
-- Il registro delle azioni di moderazione
-- ----------------------------------------------------------------------------
-- `spot_moderation_events` della migration 0001 **non esiste in produzione**
-- (404 sull'API): il registro non c'è mai stato. Questo lo crea per tutti i
-- tipi di contenuto, non solo per gli spot.
--
-- Serve a due cose diverse: sapere chi ha deciso cosa quando qualcuno contesta,
-- e accorgersi se un moderatore sta esagerando. Conservazione 12 mesi.
create table if not exists public.moderation_events (
  id           uuid primary key default gen_random_uuid(),
  actor_id     uuid not null references public.profiles (id) on delete cascade,
  target_kind  text not null check (target_kind in ('spot', 'message', 'comment', 'post', 'profile', 'contribution')),
  target_id    uuid not null,
  action       text not null check (action in ('verificato', 'rifiutato', 'rimosso', 'sospeso', 'riattivato', 'bannato', 'sbannato', 'ruolo')),
  reason       text,
  report_id    uuid references public.reports (id) on delete set null,
  created_at   timestamptz not null default now()
);

create index if not exists moderation_events_target_idx
  on public.moderation_events (target_kind, target_id, created_at desc);

alter table public.moderation_events enable row level security;

drop policy if exists "solo i moderatori leggono il registro" on public.moderation_events;
create policy "solo i moderatori leggono il registro"
  on public.moderation_events for select
  to authenticated
  using (public.is_admin());

drop policy if exists "il registro si scrive a proprio nome" on public.moderation_events;
create policy "il registro si scrive a proprio nome"
  on public.moderation_events for insert
  to authenticated
  with check (public.is_admin() and actor_id = auth.uid());

-- Nessun update, nessun delete: un registro modificabile non è un registro.

create or replace function public.purge_old_moderation_events()
returns integer
language sql
security definer
set search_path = public
as $$
  with gone as (
    delete from public.moderation_events
    where created_at < now() - interval '12 months'
    returning 1
  )
  select count(*)::int from gone;
$$;

revoke all on function public.purge_old_moderation_events() from public;

-- ----------------------------------------------------------------------------
-- La motivazione all'autore — art. 17 DSA
-- ----------------------------------------------------------------------------
-- Quando un contenuto viene rimosso o rifiutato, chi l'ha scritto ha diritto di
-- sapere perché. Non basta scriverlo nel registro interno: deve arrivargli.
--
-- `rejection_reason` su `spots` copriva solo gli spot. Questa tabella copre
-- tutto, e tiene traccia di quando l'autore l'ha letta.
create table if not exists public.moderation_notices (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references public.profiles (id) on delete cascade,
  target_kind text not null,
  target_id   uuid,
  action      text not null,
  reason      text not null,
  created_at  timestamptz not null default now(),
  read_at     timestamptz
);

create index if not exists moderation_notices_user_idx
  on public.moderation_notices (user_id, created_at desc);

alter table public.moderation_notices enable row level security;

drop policy if exists "ognuno legge le motivazioni che lo riguardano" on public.moderation_notices;
create policy "ognuno legge le motivazioni che lo riguardano"
  on public.moderation_notices for select
  to authenticated
  using (user_id = auth.uid());

drop policy if exists "si può segnare come letta la propria" on public.moderation_notices;
create policy "si può segnare come letta la propria"
  on public.moderation_notices for update
  to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid());

revoke update on public.moderation_notices from authenticated;
grant update (read_at) on public.moderation_notices to authenticated;

drop policy if exists "i moderatori scrivono le motivazioni" on public.moderation_notices;
create policy "i moderatori scrivono le motivazioni"
  on public.moderation_notices for insert
  to authenticated
  with check (public.is_admin());

-- ----------------------------------------------------------------------------
-- Sospensione, prima del ban
-- ----------------------------------------------------------------------------
-- `banned` esiste già ed è definitivo. Fra «non fare niente» e «fuori per
-- sempre» ci vuole qualcosa: la maggior parte dei casi è una brutta giornata,
-- non un molestatore seriale.
alter table public.profiles
  add column if not exists suspended_until   timestamptz,
  add column if not exists suspension_reason text;

create or replace function public.is_suspended()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select coalesce(
    (select p.suspended_until > now() from public.profiles p where p.id = auth.uid()),
    false
  );
$$;

revoke all on function public.is_suspended() from public;
grant execute on function public.is_suspended() to authenticated;

-- Un sospeso legge ma non scrive. Vale sul database, non nell'interfaccia.
drop policy if exists "i sospesi non scrivono" on public.messages;
create policy "i sospesi non scrivono"
  on public.messages as restrictive for insert
  to authenticated
  with check (not public.is_suspended());

drop policy if exists "i sospesi non propongono spot" on public.spots;
create policy "i sospesi non propongono spot"
  on public.spots as restrictive for insert
  to authenticated
  with check (not public.is_suspended());

drop policy if exists "i sospesi non contribuiscono" on public.spot_contributions;
create policy "i sospesi non contribuiscono"
  on public.spot_contributions as restrictive for insert
  to authenticated
  with check (not public.is_suspended());

-- ----------------------------------------------------------------------------
-- Una decisione di moderazione, in un colpo solo
-- ----------------------------------------------------------------------------
-- Registro e motivazione all'autore devono andare insieme: una decisione
-- annotata ma non comunicata viola l'art. 17, e una comunicata ma non annotata
-- non è dimostrabile. Farlo in una funzione toglie la possibilità di
-- dimenticarne una.
create or replace function public.record_moderation(
  p_target_kind text,
  p_target_id   uuid,
  p_action      text,
  p_reason      text,
  p_author_id   uuid default null,
  p_report_id   uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  event_id uuid;
begin
  if not public.is_admin() then
    raise exception 'Serve un account di moderazione.' using errcode = '42501';
  end if;

  if coalesce(trim(p_reason), '') = '' then
    raise exception 'La motivazione è obbligatoria (art. 17 DSA).'
      using errcode = '23514';
  end if;

  insert into public.moderation_events
    (actor_id, target_kind, target_id, action, reason, report_id)
  values (auth.uid(), p_target_kind, p_target_id, p_action, p_reason, p_report_id)
  returning id into event_id;

  -- Se si sa a chi appartiene il contenuto, la motivazione gli arriva.
  if p_author_id is not null then
    insert into public.moderation_notices
      (user_id, target_kind, target_id, action, reason)
    values (p_author_id, p_target_kind, p_target_id, p_action, p_reason);
  end if;

  if p_report_id is not null then
    update public.reports
    set status = 'accolta', resolution = p_reason,
        resolved_at = now(), resolved_by = auth.uid()
    where id = p_report_id;
  end if;

  return event_id;
end;
$$;

revoke all on function public.record_moderation(text, uuid, text, text, uuid, uuid) from public;
grant execute on function public.record_moderation(text, uuid, text, text, uuid, uuid) to authenticated;

-- ----------------------------------------------------------------------------
-- Verifica dopo l'applicazione
-- ----------------------------------------------------------------------------
--   -- da anonimo: nessuna di queste deve restituire righe altrui
--   GET /rest/v1/reports?select=*
--   GET /rest/v1/post_saves?select=*
--   GET /rest/v1/moderation_events?select=*
--
--   -- una decisione senza motivazione deve fallire
--   select record_moderation('spot', '<uuid>', 'rifiutato', '');
--
--   -- un utente sospeso non deve poter inserire in messages


delete from public.videos a
using public.videos b
where a.url is not null
  and a.url = b.url
  and a.created_at > b.created_at;

-- `url` diventa la chiave naturale: è l'unica cosa che identifica davvero un
-- video, molto più del titolo (che l'autore può cambiare) o del nostro id.
-- Parziale, perché una tappa del percorso senza video ha `url` a null e più
-- tappe possono trovarsi in quello stato insieme.
create unique index if not exists videos_url_idx
  on public.videos (url)
  where url is not null;

comment on index public.videos_url_idx is
  'Chiave naturale per il caricamento del catalogo: scripts/seed_videos.mjs '
  'fa upsert su questa, così rilanciarlo aggiorna invece di duplicare.';

-- ----------------------------------------------------------------------------
-- Nota su `thumbnail_url`
-- ----------------------------------------------------------------------------
-- Resta vuota di proposito per i video di YouTube, e vale la pena scriverlo
-- qui perché è il genere di campo che qualcuno riempirà «per completezza».
--
-- Le anteprime stanno su `i.ytimg.com`. Riempire quella colonna significa che
-- l'app le scarica appena si apre la lista: una richiesta a Google prima che
-- l'utente tocchi qualcosa, mentre l'informativa dichiara che non ne parte
-- nessuna. La CSP la bloccherebbe comunque (`img-src` non include ytimg), e il
-- risultato sarebbe un riquadro rotto invece del segnaposto disegnato in
-- locale.
--
-- Se un giorno servissero delle anteprime: si scaricano una volta e si mettono
-- in Supabase Storage, servite dal nostro dominio.


-- ----------------------------------------------------------------------------
-- Mappa solo per chi ha un account (decisione del titolare, 28/12/2026).
-- RESTRICTIVE: vale qualunque altra policy ci sia, e anche per chi chiama il
-- database saltando il sito. Foto e commenti seguono, perché passano da `spots`.
-- ----------------------------------------------------------------------------
drop policy if exists "0016 niente spot senza account" on public.spots;
create policy "0016 niente spot senza account" on public.spots
  as restrictive for select to anon using (false);

-- I propri commenti si rileggono sempre, anche senza la presa d'atto che apre gli spot.
drop policy if exists "0016 rileggo i miei commenti" on public.comments;
create policy "0016 rileggo i miei commenti" on public.comments
  for select to authenticated using (user_id = (select auth.uid()));

-- Tolte insieme agli accessi a pagamento: tenevano i video riservati.
drop policy if exists videos_select_entitled on public.videos;

-- ----------------------------------------------------------------------------
-- I contributi e gli avvisi seguono la regola di 0012: solo il titolare o un
-- admin. Sospensione, età e supervisione non se le cambia nessuno da solo.
-- ----------------------------------------------------------------------------
create or replace function pk_private.guard_profile()
returns trigger
language plpgsql set search_path = ''
as $$
declare field text;
begin
  if current_user not in ('anon', 'authenticated') or pk_private.is_admin() then return new; end if;
  if tg_op = 'INSERT' then
    if coalesce(to_jsonb(new) ->> 'role', 'user') in ('admin', 'instructor', 'moderator') then
      raise exception 'ruolo non modificabile' using errcode = '42501';
    end if;
    return new;
  end if;
  foreach field in array array['role', 'banned', 'suspended_until', 'suspension_reason', 'age_confirmed_at',
                               'supervised', 'supervisor_confirmed_at'] loop
    if to_jsonb(new) ->> field is distinct from to_jsonb(old) ->> field then
      raise exception 'campo non modificabile: %', field using errcode = '42501';
    end if;
  end loop;
  return new;
end $$;

-- ----------------------------------------------------------------------------
-- Trovare una persona per aprire una chat: solo chi ha un nome che inizia così,
-- mai l'elenco degli iscritti. Restano fuori bannati e chi ha la chat spenta.
-- ----------------------------------------------------------------------------
create or replace function public.find_people(q text)
returns table (user_id uuid, name text)
language sql stable security definer set search_path = ''
as $$
  select p.id, p.username from public.profiles p
  where pk_private.is_member() and char_length(btrim(q)) >= 3
    and starts_with(lower(p.username), lower(btrim(q)))
    and p.id <> auth.uid() and p.chat_enabled and not p.banned
    and not public.is_blocked_between(p.id, auth.uid())
  order by p.username limit 10;
$$;
revoke all on function public.find_people(text) from public, anon;
grant execute on function public.find_people(text) to authenticated;

-- ----------------------------------------------------------------------------
-- Cancellazione degli account dopo i 30 giorni: via anche l'accesso, non solo
-- il profilo. Un account che non si riesce a cancellare non ferma gli altri.
-- ----------------------------------------------------------------------------
create or replace function public.pseudonymise_deleted_accounts()
returns integer
language plpgsql security definer set search_path = ''
as $$
declare
  affected integer := 0;
  victim uuid;
begin
  for victim in select id from public.profiles where deletion_requested_at < now() - interval '30 days' loop
    begin
      update public.messages set sender_id = null where sender_id = victim;
      delete from public.comments where user_id = victim;
      delete from public.ratings where user_id = victim;
      delete from public.spot_contributions where author_id = victim;
      delete from public.chat_members where user_id = victim;
      delete from public.blocked_users where blocker_id = victim or blocked_id = victim;
      update public.spots set author_id = null where author_id = victim;
      delete from public.profiles where id = victim;
      delete from auth.users where id = victim;
      affected := affected + 1;
    exception when others then
      raise warning 'account non cancellato: %', sqlerrm;
    end;
  end loop;
  return affected;
end $$;
revoke all on function public.pseudonymise_deleted_accounts() from public, anon, authenticated;
revoke all on function public.purge_old_moderation_events() from public, anon, authenticated;

create or replace function public.gw_maintenance()
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  perform public.gw_cleanup();
  perform public.pseudonymise_deleted_accounts();
  perform public.purge_old_moderation_events();
end $$;

create or replace function public.gw_age_confirmed(p_user uuid)
returns void
language sql security definer set search_path = ''
as $$ update public.profiles set age_confirmed_at = now() where id = p_user; $$;

-- ----------------------------------------------------------------------------
-- Area admin: spot proposti e segnalazioni aperte.
-- ----------------------------------------------------------------------------
create or replace function public.gw_admin_queue(p_admin uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not exists (select 1 from pk_private.profile_info(p_admin) i where i.role = 'admin' and not i.banned) then
    raise exception 'non autorizzato' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'spots', coalesce((select jsonb_agg(x) from (
      select s.id, s.name, s.lat, s.lng, s.description,
             (select i.name from pk_private.profile_info(s.author_id) i) as author
      from public.spots s where s.status = 'pending' order by s.created_at limit 50) x), '[]'),
    'reports', coalesce((select jsonb_agg(x) from (
      select r.id, r.reason, r.created_at,
             case when r.spot_id is not null then 'spot' when r.message_id is not null then 'messaggio'
                  when r.comment_id is not null then 'commento' when r.profile_id is not null then 'persona' else 'post' end as target,
             coalesce((select m.body from public.messages m where m.id = r.message_id),
                      (select c.body from public.comments c where c.id = r.comment_id),
                      (select s.name from public.spots s where s.id = r.spot_id),
                      (select i.name from pk_private.profile_info(r.profile_id) i), '') as content
      from public.reports r where r.status in ('aperta', 'in_esame') order by r.created_at limit 50) x), '[]'));
end $$;

create or replace function public.gw_admin_spot(p_admin uuid, p_spot uuid, p_approve boolean, p_reason text)
returns boolean
language plpgsql security definer set search_path = ''
as $$
declare author uuid;
begin
  if not exists (select 1 from pk_private.profile_info(p_admin) i where i.role = 'admin' and not i.banned) then
    raise exception 'non autorizzato' using errcode = '42501';
  end if;
  update public.spots set status = case when p_approve then 'verified' else 'rejected' end,
    verified_by = p_admin, verified_at = now(), rejection_reason = case when p_approve then null else p_reason end
  where id = p_spot and status = 'pending' returning author_id into author;
  if not found then return false; end if;
  insert into public.moderation_events (actor_id, target_kind, target_id, action, reason)
  values (p_admin, 'spot', p_spot, case when p_approve then 'verificato' else 'rifiutato' end, p_reason);
  if not p_approve and author is not null then
    insert into public.moderation_notices (user_id, target_kind, target_id, action, reason)
    values (author, 'spot', p_spot, 'rifiutato', p_reason);
  end if;
  return true;
end $$;

create or replace function public.gw_admin_report(p_admin uuid, p_report uuid, p_accept boolean)
returns boolean
language plpgsql security definer set search_path = ''
as $$
begin
  if not exists (select 1 from pk_private.profile_info(p_admin) i where i.role = 'admin' and not i.banned) then
    raise exception 'non autorizzato' using errcode = '42501';
  end if;
  update public.reports set status = case when p_accept then 'accolta' else 'respinta' end,
    resolved_at = now(), resolved_by = p_admin
  where id = p_report and status in ('aperta', 'in_esame');
  return found;
end $$;

do $$
declare f regprocedure;
begin
  for f in select p.oid::regprocedure from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname like 'gw\_%' loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;
revoke truncate, references, trigger on all tables in schema public from anon, authenticated;
revoke all on public.spot_contributions, public.moderation_events, public.moderation_notices, public.safety_acknowledgements from anon;
