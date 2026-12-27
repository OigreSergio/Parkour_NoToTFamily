-- ============================================================================
-- Schema con la FORMA di quello di produzione, solo per i test.
--
-- Ricostruito dalle colonne osservate dall'esterno (backup pubblico e
-- `0003_production_baseline.sql` del branch parkour-app-launch-plan). Non è un
-- dump: tipi, vincoli e soprattutto policy reali restano sconosciuti. Qui le
-- policy sono volutamente le peggiori possibili ("tutti leggono tutto"), per
-- provare che 0012 stringe qualunque cosa trovi.
-- ============================================================================
create table public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  username text, avatar_url text, role text not null default 'user',
  banned boolean not null default false, created_at timestamptz not null default now());
create table public.spots (
  id uuid primary key default gen_random_uuid(), name text not null, lat double precision, lng double precision,
  description text, skill_level text, crowd_level text, has_fountain boolean, status text not null default 'pending',
  rejection_reason text, author_id uuid, verified_by uuid, created_at timestamptz default now(), verified_at timestamptz);
create table public.videos (id uuid primary key default gen_random_uuid(), title text, url text, category text, level text, created_at timestamptz default now());
create table public.ratings (user_id uuid, spot_id uuid, value int, primary key (user_id, spot_id));
create table public.reports (id uuid primary key default gen_random_uuid(), reporter_id uuid, reason text);
create table public.blocked_users (blocker_id uuid, blocked_id uuid);
create table public.chats (id uuid primary key default gen_random_uuid(), created_by uuid);
create table public.chat_members (chat_id uuid, user_id uuid);
create table public.messages (id uuid primary key default gen_random_uuid(), chat_id uuid, sender_id uuid, body text);

create function public.handle_new_user() returns trigger language plpgsql security definer set search_path = public as $$
begin insert into public.profiles (id, username) values (new.id, new.raw_user_meta_data ->> 'username'); return new; end $$;
create trigger on_auth_user_created after insert on auth.users for each row execute function public.handle_new_user();

do $$ declare t text; begin
  foreach t in array array['profiles', 'spots', 'videos', 'ratings', 'reports', 'chats', 'chat_members', 'messages'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('create policy "aperta a tutti" on public.%I for all using (true) with check (true)', t);
  end loop;
end $$;
-- blocked_users resta apposta senza RLS.
