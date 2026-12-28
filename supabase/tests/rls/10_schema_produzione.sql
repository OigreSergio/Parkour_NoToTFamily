-- ============================================================================
-- Schema di produzione, solo per i test.
--
-- Colonne e policy sono quelle reali, esportate dal database il 28/12/2026.
-- Ricostruiti a mano: chiavi, valori predefiniti e corpo delle funzioni, che
-- l'esportazione non contiene. Nessun dato reale.
-- ============================================================================
create table public.blocked_users (
  blocker_id uuid not null,
  blocked_id uuid not null,
  created_at timestamptz default now() not null,
  primary key (blocker_id, blocked_id)
);
create table public.chat_members (
  chat_id uuid not null,
  user_id uuid not null,
  joined_at timestamptz default now() not null,
  primary key (chat_id, user_id)
);
create table public.chats (
  id uuid default gen_random_uuid() not null,
  is_group bool default false not null,
  name text,
  created_by uuid,
  created_at timestamptz default now() not null,
  primary key (id)
);
create table public.comments (
  id uuid default gen_random_uuid() not null,
  spot_id uuid not null,
  user_id uuid not null,
  body text default '' not null,
  created_at timestamptz default now() not null,
  primary key (id)
);
create table public.entitlements (
  user_id uuid not null,
  entitlement text default '' not null,
  active bool default false not null,
  updated_at timestamptz default now() not null,
  primary key (user_id, entitlement)
);
create table public.fountains (
  id uuid default gen_random_uuid() not null,
  lat float8 default 0 not null,
  lng float8 default 0 not null,
  spot_id uuid,
  status text default 'pending' not null,
  primary key (id)
);
create table public.messages (
  id uuid default gen_random_uuid() not null,
  chat_id uuid not null,
  sender_id uuid not null,
  type text default '' not null,
  body text,
  spot_id uuid,
  created_at timestamptz default now() not null,
  primary key (id)
);
create table public.post_likes (
  post_id uuid not null,
  user_id uuid not null,
  primary key (post_id, user_id)
);
create table public.post_saves (
  post_id uuid not null,
  user_id uuid not null,
  primary key (post_id, user_id)
);
create table public.posts (
  id uuid default gen_random_uuid() not null,
  spot_id uuid not null,
  author_id uuid not null,
  photo_url text default '' not null,
  caption text default '' not null,
  created_at timestamptz default now() not null,
  primary key (id)
);
create table public.profiles (
  id uuid not null,
  username text,
  avatar_url text,
  role text default 'user' not null,
  banned bool default false not null,
  created_at timestamptz default now() not null,
  primary key (id)
);
create table public.ratings (
  user_id uuid not null,
  spot_id uuid not null,
  stars int4 default 0 not null,
  updated_at timestamptz default now() not null,
  primary key (user_id, spot_id)
);
create table public.reports (
  id uuid default gen_random_uuid() not null,
  reporter_id uuid not null,
  message_id uuid,
  comment_id uuid,
  post_id uuid,
  reason text default '' not null,
  created_at timestamptz default now() not null,
  primary key (id)
);
create table public.spot_photos (
  id uuid default gen_random_uuid() not null,
  spot_id uuid not null,
  url text default '' not null,
  position int4 default 0 not null,
  primary key (id)
);
create table public.spots (
  id uuid default gen_random_uuid() not null,
  name text default '' not null,
  lat float8 default 0 not null,
  lng float8 default 0 not null,
  description text default '' not null,
  skill_level text default '' not null,
  crowd_level text default '' not null,
  has_fountain bool default false not null,
  status text default 'pending' not null,
  rejection_reason text,
  author_id uuid,
  verified_by uuid,
  created_at timestamptz default now() not null,
  verified_at timestamptz,
  primary key (id)
);
create table public.video_progress (
  user_id uuid not null,
  video_id uuid not null,
  seconds int4 default 0 not null,
  updated_at timestamptz default now() not null,
  primary key (user_id, video_id)
);
create table public.videos (
  id uuid default gen_random_uuid() not null,
  title text default '' not null,
  level text,
  category text default '' not null,
  min_entitlement text default '' not null,
  url text default '' not null,
  status text default 'pending' not null,
  created_at timestamptz default now() not null,
  primary key (id)
);
alter table public.profiles add foreign key (id) references auth.users (id) on delete cascade;
create function public.is_admin() returns boolean language sql stable security definer set search_path = public as
  $$ select exists (select 1 from profiles where id = auth.uid() and role = 'admin') $$;
create function public.has_entitlement(e text) returns boolean language sql stable security definer set search_path = public as
  $$ select exists (select 1 from entitlements where user_id = auth.uid() and entitlement = e and active) $$;
create function public.has_any_entitlement() returns boolean language sql stable security definer set search_path = public as
  $$ select exists (select 1 from entitlements where user_id = auth.uid() and active) $$;
create function public.handle_new_user() returns trigger language plpgsql security definer set search_path = public as
  $$ begin insert into profiles (id, username) values (new.id, new.raw_user_meta_data ->> 'username'); return new; end $$;
create trigger on_auth_user_created after insert on auth.users for each row execute function public.handle_new_user();

-- Storage: solo le parti che le policy e le migrazioni toccano.
create schema storage;
create table storage.buckets (id text primary key, name text, public boolean default false, file_size_limit bigint, allowed_mime_types text[]);
create table storage.objects (id uuid primary key default gen_random_uuid(), bucket_id text, name text);
create function storage.foldername(name text) returns text[] language sql immutable as $$ select (string_to_array(name, '/'))[1:array_length(string_to_array(name, '/'), 1) - 1] $$;
alter table storage.objects enable row level security;
grant usage on schema storage to anon, authenticated, service_role;
grant all on storage.objects to anon, authenticated;
insert into storage.buckets (id, name, public) values ('spot-photos', 'spot-photos', true), ('webapp', 'webapp', true);

alter table public.chats enable row level security;
alter table public.posts enable row level security;
alter table public.spots enable row level security;
alter table public.videos enable row level security;
alter table public.ratings enable row level security;
alter table public.reports enable row level security;
alter table public.comments enable row level security;
alter table public.messages enable row level security;
alter table public.profiles enable row level security;
alter table public.fountains enable row level security;
alter table public.post_likes enable row level security;
alter table public.post_saves enable row level security;
alter table public.spot_photos enable row level security;
alter table public.chat_members enable row level security;
alter table public.entitlements enable row level security;
alter table public.blocked_users enable row level security;
alter table public.video_progress enable row level security;
create policy profiles_select on public.profiles for SELECT to public
  using (true);
create policy profiles_update_own on public.profiles for UPDATE to public
  using ((( SELECT auth.uid() AS uid) = id))
  with check (((( SELECT auth.uid() AS uid) = id) AND (role = 'user'::text)));
create policy profiles_admin_update on public.profiles for UPDATE to public
  using (is_admin());
create policy entitlements_select_own on public.entitlements for SELECT to public
  using ((( SELECT auth.uid() AS uid) = user_id));
create policy spots_select on public.spots for SELECT to public
  using (((status = 'verified'::text) OR (author_id = ( SELECT auth.uid() AS uid)) OR is_admin()));
create policy spots_insert_base on public.spots for INSERT to public
  with check ((has_entitlement('base_099'::text) AND (author_id = ( SELECT auth.uid() AS uid)) AND (status = 'pending'::text)));
create policy spots_update_own_pending on public.spots for UPDATE to public
  using (((author_id = ( SELECT auth.uid() AS uid)) AND (status = 'pending'::text)))
  with check (((author_id = ( SELECT auth.uid() AS uid)) AND (status = 'pending'::text)));
create policy spots_admin_all on public.spots for ALL to public
  using (is_admin());
create policy spot_photos_select on public.spot_photos for SELECT to public
  using ((EXISTS ( SELECT 1
   FROM spots s
  WHERE ((s.id = spot_photos.spot_id) AND ((s.status = 'verified'::text) OR (s.author_id = ( SELECT auth.uid() AS uid)) OR is_admin())))));
create policy spot_photos_insert on public.spot_photos for INSERT to public
  with check ((EXISTS ( SELECT 1
   FROM spots s
  WHERE ((s.id = spot_photos.spot_id) AND (s.author_id = ( SELECT auth.uid() AS uid))))));
create policy spot_photos_admin_delete on public.spot_photos for DELETE to public
  using (is_admin());
create policy fountains_select_base on public.fountains for SELECT to public
  using (has_entitlement('base_099'::text));
create policy fountains_admin_all on public.fountains for ALL to public
  using (is_admin());
create policy ratings_select on public.ratings for SELECT to public
  using (true);
create policy ratings_upsert_own on public.ratings for INSERT to public
  with check ((has_entitlement('base_099'::text) AND (user_id = ( SELECT auth.uid() AS uid))));
create policy comments_delete on public.comments for DELETE to public
  using (((user_id = ( SELECT auth.uid() AS uid)) OR is_admin()));
create policy ratings_update_own on public.ratings for UPDATE to public
  using ((user_id = ( SELECT auth.uid() AS uid)))
  with check ((user_id = ( SELECT auth.uid() AS uid)));
create policy ratings_delete_own on public.ratings for DELETE to public
  using (((user_id = ( SELECT auth.uid() AS uid)) OR is_admin()));
create policy comments_select on public.comments for SELECT to public
  using ((EXISTS ( SELECT 1
   FROM spots s
  WHERE ((s.id = comments.spot_id) AND ((s.status = 'verified'::text) OR (s.author_id = ( SELECT auth.uid() AS uid)) OR is_admin())))));
create policy comments_insert_base on public.comments for INSERT to public
  with check ((has_entitlement('base_099'::text) AND (user_id = ( SELECT auth.uid() AS uid))));
create policy posts_select on public.posts for SELECT to public
  using (true);
create policy posts_insert_base on public.posts for INSERT to public
  with check ((has_entitlement('base_099'::text) AND (author_id = ( SELECT auth.uid() AS uid))));
create policy posts_delete on public.posts for DELETE to public
  using (((author_id = ( SELECT auth.uid() AS uid)) OR is_admin()));
create policy post_likes_select on public.post_likes for SELECT to public
  using (true);
create policy post_likes_insert on public.post_likes for INSERT to public
  with check ((has_entitlement('base_099'::text) AND (user_id = ( SELECT auth.uid() AS uid))));
create policy post_likes_delete on public.post_likes for DELETE to public
  using ((user_id = ( SELECT auth.uid() AS uid)));
create policy post_saves_select_own on public.post_saves for SELECT to public
  using ((user_id = ( SELECT auth.uid() AS uid)));
create policy post_saves_insert on public.post_saves for INSERT to public
  with check ((has_entitlement('base_099'::text) AND (user_id = ( SELECT auth.uid() AS uid))));
create policy post_saves_delete on public.post_saves for DELETE to public
  using ((user_id = ( SELECT auth.uid() AS uid)));
create policy chats_select_member on public.chats for SELECT to public
  using (((EXISTS ( SELECT 1
   FROM chat_members m
  WHERE ((m.chat_id = chats.id) AND (m.user_id = ( SELECT auth.uid() AS uid))))) OR is_admin()));
create policy spot_photos_upload_author on storage.objects for INSERT to authenticated
  with check (((bucket_id = 'spot-photos'::text) AND (EXISTS ( SELECT 1
   FROM spots s
  WHERE (((s.id)::text = (storage.foldername(s.name))[1]) AND (s.author_id = ( SELECT auth.uid() AS uid)))))));
create policy chats_insert_chats on public.chats for INSERT to public
  with check ((has_entitlement('chat_499'::text) AND (created_by = ( SELECT auth.uid() AS uid))));
create policy chat_members_select on public.chat_members for SELECT to public
  using (((user_id = ( SELECT auth.uid() AS uid)) OR (EXISTS ( SELECT 1
   FROM chat_members m
  WHERE ((m.chat_id = m.chat_id) AND (m.user_id = ( SELECT auth.uid() AS uid))))) OR is_admin()));
create policy chat_members_insert on public.chat_members for INSERT to public
  with check ((has_entitlement('chat_499'::text) AND (EXISTS ( SELECT 1
   FROM chats c
  WHERE ((c.id = chat_members.chat_id) AND (c.created_by = ( SELECT auth.uid() AS uid)))))));
create policy messages_select_member on public.messages for SELECT to public
  using (((EXISTS ( SELECT 1
   FROM chat_members m
  WHERE ((m.chat_id = messages.chat_id) AND (m.user_id = ( SELECT auth.uid() AS uid))))) OR is_admin()));
create policy messages_insert_member on public.messages for INSERT to public
  with check ((has_entitlement('chat_499'::text) AND (sender_id = ( SELECT auth.uid() AS uid)) AND (EXISTS ( SELECT 1
   FROM chat_members m
  WHERE ((m.chat_id = messages.chat_id) AND (m.user_id = ( SELECT auth.uid() AS uid)))))));
create policy blocked_users_own on public.blocked_users for ALL to public
  using ((blocker_id = ( SELECT auth.uid() AS uid)))
  with check ((blocker_id = ( SELECT auth.uid() AS uid)));
create policy reports_insert on public.reports for INSERT to public
  with check ((reporter_id = ( SELECT auth.uid() AS uid)));
create policy reports_admin_select on public.reports for SELECT to public
  using (is_admin());
create policy videos_select_entitled on public.videos for SELECT to public
  using ((is_admin() OR ((status = 'approvato'::text) AND (((category = 'stretching'::text) AND has_any_entitlement()) OR ((category = ANY (ARRAY['tutorial'::text, 'corso'::text])) AND has_entitlement('video_10'::text))))));
create policy videos_admin_all on public.videos for ALL to public
  using (is_admin());
create policy video_progress_own on public.video_progress for ALL to public
  using ((user_id = ( SELECT auth.uid() AS uid)))
  with check ((user_id = ( SELECT auth.uid() AS uid)));
create policy spot_photos_delete_admin on storage.objects for DELETE to authenticated
  using (((bucket_id = 'spot-photos'::text) AND is_admin()));
create policy fountains_insert_spot_author on public.fountains for INSERT to public
  with check (((spot_id IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM spots s
  WHERE ((s.id = fountains.spot_id) AND (s.author_id = ( SELECT auth.uid() AS uid)))))));
