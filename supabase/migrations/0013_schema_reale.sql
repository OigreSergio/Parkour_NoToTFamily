-- ============================================================================
-- 0013 — Correzioni nate dalla lettura dello schema reale di produzione.
-- Va eseguita subito dopo 0012. Si può rieseguire.
--
--   1  chat: le policy di chat_members si interrogavano da sole ("infinite
--      recursion"), quindi la chat non rispondeva a nessuno
--   2  foto: il caricamento controllava il nome dello spot invece del percorso
--      del file; ora ognuno scrive solo nella cartella dei propri spot
--   3  commenti: si usa la tabella `comments`, che esiste già, e non una copia
--   4  il sito precedente continua ad aprirsi finché il nuovo non è pronto
-- ============================================================================

-- 1. Chat ---------------------------------------------------------------------
do $$
begin
  if to_regclass('public.chats') is null or to_regclass('public.chat_members') is null then return; end if;
  drop policy if exists chats_select_member on public.chats;
  create policy chats_select_member on public.chats for select to authenticated
    using (created_by = (select auth.uid()) or pk_private.in_chat(id));
  drop policy if exists chat_members_select on public.chat_members;
  create policy chat_members_select on public.chat_members for select to authenticated
    using (user_id = (select auth.uid()) or pk_private.in_chat(chat_id));
  drop policy if exists messages_select_member on public.messages;
  create policy messages_select_member on public.messages for select to authenticated
    using (pk_private.in_chat(chat_id));
  if to_regprocedure('public.has_entitlement(text)') is not null then
    drop policy if exists messages_insert_member on public.messages;
    create policy messages_insert_member on public.messages for insert to authenticated
      with check (public.has_entitlement('chat_499') and sender_id = (select auth.uid()) and pk_private.in_chat(chat_id));
  end if;
end $$;

-- 2. Foto degli spot ------------------------------------------------------------
do $$
begin
  if to_regclass('storage.objects') is null
     or not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'spots' and column_name = 'author_id') then return; end if;
  update storage.buckets set file_size_limit = 5242880, allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp']
  where id = 'spot-photos';
  drop policy if exists spot_photos_upload_author on storage.objects;
  create policy spot_photos_upload_author on storage.objects for insert to authenticated
    with check (bucket_id = 'spot-photos' and exists (
      select 1 from public.spots s
      where s.id::text = (storage.foldername(objects.name))[1] and s.author_id = (select auth.uid())));
exception when insufficient_privilege then
  raise warning 'Regola sulle foto non modificabile da qui: va cambiata dal pannello Storage';
end $$;

-- 3. Commenti -------------------------------------------------------------------
create table if not exists public.comments (
  id         uuid primary key default gen_random_uuid(),
  spot_id    uuid not null references public.spots (id) on delete cascade,
  user_id    uuid not null references auth.users (id) on delete cascade,
  body       text not null,
  created_at timestamptz not null default now()
);
alter table public.comments enable row level security;
do $$
begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'comments') then
    create policy comments_select on public.comments for select
      using (exists (select 1 from public.spots s where s.id = spot_id and s.status = 'verified'));
    create policy comments_insert on public.comments for insert to authenticated with check (user_id = (select auth.uid()));
    create policy comments_delete on public.comments for delete to authenticated
      using (user_id = (select auth.uid()) or (select pk_private.is_admin()));
  end if;
end $$;
-- NOT VALID: vale per i commenti nuovi, senza bloccarsi su quelli già scritti.
alter table public.comments drop constraint if exists comments_body_length;
alter table public.comments add constraint comments_body_length check (char_length(btrim(body)) between 1 and 1000) not valid;

create or replace function public.gw_comments(p_spot uuid, p_viewer uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select coalesce(jsonb_agg(x), '[]') from (
    select c.id, c.body, c.created_at, c.user_id is not distinct from p_viewer as mine,
           (select i.name from pk_private.profile_info(c.user_id) i) as author
    from public.comments c join public.spots s on s.id = c.spot_id and s.status = 'verified'
    where c.spot_id = p_spot order by c.created_at desc limit 100) x;
$$;
drop table if exists public.spot_comments;

-- 4. Privilegi ------------------------------------------------------------------
-- TRUNCATE non passa dalle RLS: nessun client deve averlo.
revoke truncate, references, trigger on all tables in schema public from anon, authenticated;

-- Le pagine del sito precedente chiedono nomi e voti insieme agli spot. Senza
-- il privilegio l'intera richiesta fallisce; con il privilegio le RLS di 0012
-- restituiscono zero righe. Da togliere quando il sito precedente viene spento.
do $$
begin
  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'profiles' and column_name = 'username') then
    grant select (id, username) on public.profiles to anon;
    grant select on public.ratings, public.post_likes to anon;
  end if;
end $$;
