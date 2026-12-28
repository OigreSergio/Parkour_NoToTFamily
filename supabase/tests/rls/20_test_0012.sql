-- Prove di 0012, 0013 e 0014 sullo schema con la forma di produzione.
\set ON_ERROR_STOP on
begin;
create function pg_temp.act(uid uuid) returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claims', case when uid is null then '{}' else json_build_object('sub', uid)::text end, false);
  execute case when uid is null then 'set role anon' else 'set role authenticated' end; end $$;
create function pg_temp.root() returns void language plpgsql as $$ begin perform set_config('request.jwt.claims', '{}', false); reset role; end $$;
create function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$ begin if not coalesce(c, false) then raise exception 'FALLITO: %', m; end if; end $$;
create function pg_temp.denied(q text) returns boolean language plpgsql as $$ begin execute q; return false; exception when insufficient_privilege then return true; end $$;

insert into auth.users (id, email, raw_user_meta_data) values
  ('00000000-0000-0000-0000-0000000000a1', 'a@example.test', '{"username":"anna"}'),
  ('00000000-0000-0000-0000-0000000000b2', 'b@example.test', '{"username":"bruno"}'),
  ('00000000-0000-0000-0000-0000000000c3', 'c@example.test', '{"username":"capo"}');
update public.profiles set role = 'admin' where username = 'capo';
insert into public.ratings (user_id, spot_id, stars) values ('00000000-0000-0000-0000-0000000000a1', gen_random_uuid(), 7);
insert into public.reports (reporter_id, reason) values ('00000000-0000-0000-0000-0000000000a1', 'x');
insert into public.entitlements (user_id, entitlement, active) select id, e, true from public.profiles, unnest(array['base_099', 'chat_499']) e;
insert into public.blocked_users values ('00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000000b2');
insert into public.shop_products values ('p', 'Prova', 500, 'EUR', true);
insert into public.shop_orders (user_id, product_id, amount_cents, currency) values ('00000000-0000-0000-0000-0000000000a1', 'p', 500, 'EUR');

insert into public.chats (id, created_by) values ('00000000-0000-0000-0000-00000000000d', '00000000-0000-0000-0000-0000000000a1');
insert into public.chat_members values ('00000000-0000-0000-0000-00000000000d', '00000000-0000-0000-0000-0000000000a1');
insert into public.messages (chat_id, sender_id, body) values ('00000000-0000-0000-0000-00000000000d', '00000000-0000-0000-0000-0000000000a1', 'privato');
insert into public.spots (name, status) values ('pubblico', 'verified'), ('dal mondo', 'community');

do $$ declare n int; t text; begin
  -- Anonimo: privilegio negato, non solo zero righe
  perform pg_temp.act(null);
  foreach t in array array['profiles','reports','blocked_users','shop_orders','user_uploads','messages','chat_members'] loop
    perform pg_temp.ok(pg_temp.denied('select * from public.' || t), 'anonimo legge ' || t);
  end loop;
  -- Il sito precedente: la richiesta riesce, ma senza dati personali
  select count(*) into n from (select id, username from public.profiles) x; perform pg_temp.ok(n = 0, 'anonimo vede i nomi');
  select count(*) into n from public.ratings; perform pg_temp.ok(n = 0, 'anonimo vede i voti');
  perform pg_temp.ok(pg_temp.denied('select role from public.profiles'), 'anonimo legge i ruoli');
  perform pg_temp.ok(pg_temp.denied('select banned from public.profiles'), 'anonimo legge i ban');
  select count(*) into n from public.spots; perform pg_temp.ok(n = 2, 'anonimo non vede gli spot verificati e community');
  perform pg_temp.ok(pg_temp.denied('select public.gw_user_by_email(''a@example.test'')'), 'anonimo esegue gw_user_by_email');
  perform pg_temp.root();

  -- Bruno non vede niente di Anna
  perform pg_temp.act('00000000-0000-0000-0000-0000000000b2');
  foreach t in array array['ratings','reports','blocked_users','shop_orders','messages','chat_members'] loop
    execute 'select count(*) from public.' || t into n; perform pg_temp.ok(n = 0, 'estraneo legge ' || t);
  end loop;
  select count(*) into n from public.profiles; perform pg_temp.ok(n = 1, 'estraneo vede altri profili');
  perform pg_temp.ok(pg_temp.denied('update public.profiles set role = ''admin'' where username = ''bruno'''), 'utente si promuove admin');
  perform pg_temp.ok(pg_temp.denied('update public.profiles set banned = true where username = ''bruno'''), 'utente cambia il proprio ban');
  perform pg_temp.ok(pg_temp.denied('select * from pk_private.sessions'), 'utente legge le sessioni');
  perform pg_temp.ok(pg_temp.denied('select public.gw_order_decide(auth.uid(), gen_random_uuid(), ''paid'')'), 'utente esegue gw_order_decide');
  perform pg_temp.ok(pg_temp.denied('insert into public.shop_orders (user_id, product_id, amount_cents, currency) values (auth.uid(), ''p'', 1, ''EUR'')'), 'utente crea un ordine a 1 centesimo');
  perform pg_temp.ok(pg_temp.denied('update public.shop_orders set status = ''paid'''), 'utente si segna pagato');
  -- Scritture a nome d'altri e spot che si pubblicano da soli
  perform pg_temp.ok(pg_temp.denied('insert into public.ratings (user_id, spot_id, stars) values (''00000000-0000-0000-0000-0000000000a1'', gen_random_uuid(), 1)'), 'voto a nome di un altro');
  perform pg_temp.ok(pg_temp.denied('insert into public.messages (chat_id, sender_id, body) values (''00000000-0000-0000-0000-00000000000d'', auth.uid(), ''x'')'), 'messaggio in una chat altrui');
  perform pg_temp.ok(pg_temp.denied('insert into public.spots (name, status, author_id) values (''x'', ''verified'', auth.uid())'), 'spot auto-verificato');
  perform pg_temp.ok(pg_temp.denied('insert into public.spots (name, status, author_id) values (''x'', ''community'', auth.uid())'), 'spot community pubblicato da un utente');
  insert into public.spots (name, status, author_id) values ('mio', 'pending', auth.uid());
  perform pg_temp.ok(pg_temp.denied('update public.spots set status = ''verified'' where name = ''mio'''), 'spot approvato da chi lo propone');
  -- Foto: solo nella cartella di un proprio spot, anche se il nome dello spot imita un percorso
  update public.spots set name = id::text || '/x' where author_id = auth.uid();
  perform pg_temp.ok(pg_temp.denied('insert into storage.objects (bucket_id, name) values (''spot-photos'', ''cartella-altrui/x.jpg'')'), 'foto nella cartella di un altro');
  execute format('insert into storage.objects (bucket_id, name) select ''spot-photos'', id || ''/x.jpg'' from public.spots where author_id = auth.uid()');
  update public.spots set name = 'rubato' where name = 'pubblico'; get diagnostics n = row_count;
  perform pg_temp.ok(n = 0, 'utente modifica uno spot pubblicato');
  update public.profiles set username = 'bruno2' where username = 'bruno'; get diagnostics n = row_count;
  perform pg_temp.ok(n = 1, 'utente non riesce a cambiare il proprio nome');
  perform pg_temp.root();

  perform pg_temp.act('00000000-0000-0000-0000-0000000000a1');
  select count(*) into n from public.ratings; perform pg_temp.ok(n = 1, 'titolare non vede i suoi voti');
  select count(*) into n from public.messages; perform pg_temp.ok(n = 1, 'membro non legge la sua chat');
  perform pg_temp.ok(pg_temp.denied('insert into public.messages (chat_id, sender_id, body) values (''00000000-0000-0000-0000-00000000000d'', ''00000000-0000-0000-0000-0000000000b2'', ''x'')'), 'messaggio firmato da un altro');
  perform pg_temp.root();
  perform pg_temp.act('00000000-0000-0000-0000-0000000000c3');
  select count(*) into n from public.profiles; perform pg_temp.ok(n = 3, 'admin non vede i profili');
  select count(*) into n from public.messages; perform pg_temp.ok(n = 0, 'admin legge le chat altrui');
  perform pg_temp.root();

  -- Ogni funzione gw_* è chiusa ai client
  select count(*) into n from pg_proc p join pg_namespace s on s.oid = p.pronamespace
  where s.nspname = 'public' and p.proname like 'gw\_%'
    and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute'));
  perform pg_temp.ok(n = 0, 'funzioni gw_* eseguibili dai client: ' || n);
end $$;
rollback;
\echo 'Test 0012 sullo schema di produzione: tutti superati'
