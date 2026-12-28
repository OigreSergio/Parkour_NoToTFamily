import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { after, before, test } from "node:test";
import { Browser, Harness, linkIn } from "./harness.ts";

const h = new Harness();
const PW = "cavallo-batteria-graffetta", NEW = "un-altra-frase-lunga-42";
let spot = "";
before(async () => {
  await h.start();
  spot = (await h.pool.query("insert into public.spots (name, status) values ('Prova', 'verified') returning id")).rows[0].id;
}, { timeout: 120_000 });
after(() => h.stop());
const count = async (sql: string, args: unknown[] = []) => Number((await h.pool.query(sql, args)).rows[0].count);
const tokenOf = (link: string) => new URL(link, h.origin).searchParams.get("t")!;

test("registrazione: conferma via email, password salvata solo come hash", async () => {
  const b = new Browser(h);
  assert.equal((await b.post("/registrati", { name: "Nuovo Utente", email: "nuovo@example.test", password: PW, birth: "1995-05-01", terms: "3" })).status, 200);
  const { rows: [u] } = await h.pool.query("select * from auth.users where email = 'nuovo@example.test'");
  assert.match(u.encrypted_password, /^\$2[aby]\$/);
  assert.equal((await b.login("nuovo@example.test", PW)).status, 403, "senza conferma non si entra");
  await h.mail("nuovo@example.test", /Conferma/);
  const link = linkIn(await h.mail("nuovo@example.test", /Conferma/), /conferma/);
  await b.go("GET", link);
  assert.equal(await count("select count(*) from auth.users where email = 'nuovo@example.test' and email_confirmed_at is not null"), 0, "aprire il link non basta: i filtri antispam li aprono da soli");
  assert.equal((await b.post("/conferma", { t: tokenOf(link) })).headers.get("Location"), "/", "dall'email dritti nell'app");
  assert.equal((await b.who())?.name, "Nuovo Utente");
  assert.equal((await b.post("/conferma", { t: tokenOf(link) })).status, 410, "una volta sola");
  assert.equal((await b.login("nuovo@example.test", PW)).headers.get("Location"), "/");
  // Nessuna colonna di nessuna tabella contiene la password in chiaro
  const { rows } = await h.pool.query("select table_schema s, table_name t from information_schema.tables where table_schema in ('public','auth','pk_private') and table_type = 'BASE TABLE'");
  for (const { s, t } of rows) assert.equal(await count(`select count(*) from "${s}"."${t}" x where to_jsonb(x)::text like $1`, [`%${PW}%`]), 0, `${s}.${t}`);
});

test("registrazione: controlli sul server, senza quelli del browser", async () => {
  const b = new Browser(h);
  h.breached.set(createHash("sha1").update("password-rubata-99").digest("hex").toUpperCase().slice(0, 5), createHash("sha1").update("password-rubata-99").digest("hex").toUpperCase().slice(5));
  for (const [fields, why] of [
    [{ name: "Va Bene", email: "x@example.test", password: "corta" }, "password corta"],
    [{ name: "Va Bene", email: "x@example.test", password: "aaaaaaaaaaaaaaa" }, "password banale"],
    [{ name: "Va Bene", email: "x@example.test", password: "a1b2".repeat(20) }, "oltre 72 byte"],
    [{ name: "Va Bene", email: "x@example.test", password: "password-rubata-99" }, "password già rubata"],
    [{ name: "<script>alert(1)</script>", email: "x@example.test", password: PW }, "nome con markup"],
    [{ name: "Va Bene", email: "non-una-email", password: PW }, "email non valida"],
    [{ name: "Va Bene", email: "x@example.test", password: PW, birth: "2015-01-01" }, "meno di 16 anni"],
    [{ name: "Va Bene", email: "x@example.test", password: PW, birth: "2001-02-30" }, "data inesistente"],
    [{ name: "Va Bene", email: "x@example.test", password: PW, birth: "" }, "data mancante"],
    [{ name: "Va Bene", email: "x@example.test", password: PW, terms: "" }, "Termini non accettati"],
  ] as [Record<string, string>, string][]) assert.equal((await b.post("/registrati", { birth: "1995-05-01", terms: "3", ...fields })).status, 400, why);
  assert.equal(await count("select count(*) from auth.users where email = 'x@example.test'"), 0);
});

test("un'email già registrata non si distingue da una nuova", async () => {
  await h.user("esiste@example.test", PW, "esiste");
  const b = new Browser(h);
  const a1 = await b.post("/registrati", { name: "Prova Uno", email: "esiste@example.test", password: PW, birth: "1995-05-01", terms: "3" });
  const a2 = await b.post("/registrati", { name: "Prova Uno", email: "mai-vista@example.test", password: PW, birth: "1995-05-01", terms: "3" });
  assert.deepEqual([a1.status, await a1.text()], [a2.status, await a2.text()]);
  const f1 = await b.post("/password-dimenticata", { email: "esiste@example.test" }), f2 = await b.post("/password-dimenticata", { email: "nessuno@example.test" });
  assert.deepEqual([f1.status, await f1.text()], [f2.status, await f2.text()]);
});

test("cookie di sessione, e nessun token o chiave verso il browser", async () => {
  await h.user("cookie@example.test", PW, "cookie");
  const b = new Browser(h);
  const res = await b.login("cookie@example.test", PW);
  const session = res.headers.getSetCookie().find((c) => c.startsWith("__Host-pk_session="))!;
  for (const attr of ["Secure", "HttpOnly", "SameSite=Lax", "Path=/"]) assert.ok(session.includes(attr), attr);
  assert.ok(!session.includes("Domain"));
  let all = "";
  for (const p of ["/account", "/api/session", "/accedi"]) { const r = await b.go("GET", p); all += await r.text() + JSON.stringify([...r.headers]); }
  for (const leak of ["sb_secret_", "sb_publishable_", "eyJ", "access_token", "127.0.0.1"]) assert.ok(!all.includes(leak), leak);
  // Il cookie non sta nel database: chi lo legge non può usarlo
  const id = b.cookies.get("__Host-pk_session")!;
  assert.equal(await count("select count(*) from pk_private.sessions s where to_jsonb(s)::text like $1", [`%${id}%`]), 0);
  assert.equal(await count("select count(*) from pk_private.sessions s where to_jsonb(s)::text like '%eyJ%'"), 0);
});

test("una sessione piantata prima dell'accesso non diventa valida", async () => {
  await h.user("fissa@example.test", PW, "fissa");
  const b = new Browser(h), planted = "A".repeat(43);
  b.cookies.set("__Host-pk_session", planted);
  await b.login("fissa@example.test", PW);
  assert.notEqual(b.cookies.get("__Host-pk_session"), planted);
  const thief = new Browser(h); thief.cookies.set("__Host-pk_session", planted);
  assert.equal(await thief.who(), null);
});

test("5 errori: arriva l'email; «No» chiude la sessione di chi attacca e lo tiene fuori anche con la password giusta", async () => {
  const id = await h.user("vittima@example.test", PW, "vittima");
  const owner = new Browser(h, "203.0.113.1"), thief = new Browser(h, "203.0.113.66", "Mozilla/5.0 Ladro http://truffa.test <b>");
  await owner.login("vittima@example.test", PW);
  for (let i = 0; i < 4; i++) assert.equal((await thief.login("vittima@example.test", `sbagliata-${i}-xxxx`)).status, 401);
  assert.ok(!h.mails.some((m) => m.to === "vittima@example.test"), "prima del quinto errore nessuna email");
  assert.equal((await thief.login("vittima@example.test", "sbagliata-5-xxxx")).status, 401);
  const mail = await h.mail("vittima@example.test", /Stai provando ad accedere/);
  assert.match(mail.text, /Sì, sono io/); assert.match(mail.text, /No, non sono io/); assert.match(mail.text, /reimposta\?t=/);
  assert.ok(!mail.text.includes("truffa.test/") && !mail.text.includes("http://truffa"), "chi attacca non può mettere link nell'email");

  assert.equal((await thief.login("vittima@example.test", PW)).status, 429, "dopo 5 errori nemmeno la password giusta");
  assert.equal((await owner.go("GET", "/account")).status, 200, "il titolare non viene buttato fuori dai tentativi altrui");
  const owner2 = new Browser(h, "203.0.113.1"); owner2.cookies.set("__Host-pk_device", owner.cookies.get("__Host-pk_device")!);
  assert.equal((await owner2.login("vittima@example.test", PW)).status, 303, "e può rientrare dal suo dispositivo");

  // Il caso peggiore: il ladro ha comunque una sessione aperta
  await h.pool.query("update pk_private.login_attempts set cleared_at = now() where user_id = $1", [id]);
  assert.equal((await thief.login("vittima@example.test", PW)).status, 303);
  assert.equal((await thief.who())?.name, "vittima");
  const stolen = new Map(thief.cookies);

  const no = linkIn(mail, /r=no/), phone = new Browser(h, "203.0.113.2");
  assert.equal((await phone.go("GET", no)).status, 200);
  assert.equal((await thief.who())?.name, "vittima", "aprire il link non decide niente: serve il pulsante");
  const done = await phone.post("/sicurezza/accesso", { t: tokenOf(no), r: "no" });
  assert.equal(done.status, 200);

  thief.cookies = stolen;
  assert.equal(await thief.who(), null, "sessione del ladro inutilizzabile");
  assert.equal((await thief.go("GET", "/account")).headers.get("Location"), "/accedi");
  assert.equal(await count("select count(*) from auth.sessions where user_id = $1", [id]), 0, "chiuse anche le sessioni di Supabase");
  assert.equal((await thief.login("vittima@example.test", PW)).status, 429, "dispositivo bloccato anche con la password giusta");
  assert.equal((await phone.post("/sicurezza/accesso", { t: tokenOf(no), r: "yes" })).status, 410, "l'avviso vale una volta sola");

  const fresh = new Browser(h, "203.0.113.200");
  assert.equal((await fresh.login("vittima@example.test", PW)).status, 401, "da un dispositivo e un indirizzo nuovi: password annullata");

  // Il titolare cambia password dal link e rientra
  const reset = (await done.text()).match(/\/reimposta\?t=[\w-]+/)![0];
  assert.equal((await phone.post("/reimposta", { t: tokenOf(reset), password: NEW })).headers.get("Location"), "/");
  assert.equal((await phone.who())?.name, "vittima", "cambiata la password si è già dentro");
  assert.equal((await phone.login("vittima@example.test", PW)).status, 401, "la vecchia password non vale più");
  assert.equal((await phone.login("vittima@example.test", NEW)).status, 303);
});

test("«Sì» sblocca subito", async () => {
  await h.user("smemorato@example.test", PW, "smemorato");
  const b = new Browser(h);
  for (let i = 0; i < 5; i++) await b.login("smemorato@example.test", `sbagliata-${i}-xxxx`);
  assert.equal((await b.login("smemorato@example.test", PW)).status, 429);
  const mail = await h.mail("smemorato@example.test", /Stai provando/);
  await b.post("/sicurezza/accesso", { t: tokenOf(linkIn(mail, /r=si/)), r: "yes" });
  assert.equal((await b.login("smemorato@example.test", PW)).status, 303);
});

test("50 tentativi in parallelo da 50 indirizzi: ne passano 5, parte una sola email", async () => {
  await h.user("parallelo@example.test", PW, "parallelo");
  const bots = Array.from({ length: 50 }, (_, i) => new Browser(h, `192.0.2.${i + 1}`));
  await Promise.all(bots.map((b) => b.csrf()));
  const codes = await Promise.all(bots.map(async (b, i) => (await b.login("parallelo@example.test", `sbagliata-${i}-xxxx`)).status));
  assert.equal(codes.filter((s) => s === 401).length, 5);
  assert.equal(codes.filter((s) => s === 429).length, 45);
  await h.mail("parallelo@example.test", /Stai provando/);
  await new Promise((r) => setTimeout(r, 200));
  assert.ok(!h.mails.some((m) => m.to === "parallelo@example.test"));
});

test("un'email inesistente si comporta uguale ma non riceve posta", async () => {
  const b = new Browser(h), codes = [];
  for (let i = 0; i < 6; i++) codes.push((await b.login("fantasma@example.test", `sbagliata-${i}-xxxx`)).status);
  assert.deepEqual(codes, [401, 401, 401, 401, 401, 429]);
  assert.ok(!h.mails.some((m) => m.to === "fantasma@example.test"));
});

test("password giusta da un dispositivo nuovo: avviso, e «No» lo butta fuori", async () => {
  await h.user("nuovodev@example.test", PW, "nuovodev");
  const owner = new Browser(h), thief = new Browser(h, "203.0.113.99");
  await owner.login("nuovodev@example.test", PW);
  await thief.login("nuovodev@example.test", PW);
  const mail = await h.mail("nuovodev@example.test", /Nuovo accesso/);
  await owner.post("/sicurezza/accesso", { t: tokenOf(linkIn(mail, /r=no/)), r: "no" });
  assert.equal(await thief.who(), null);
  assert.equal((await thief.login("nuovodev@example.test", PW)).status, 429);
  assert.equal((await owner.login("nuovodev@example.test", PW)).status, 401, "il ladro conosceva la password: annullata");
});

test("link di reset: una volta sola, solo l'ultimo, scade, e chiude tutte le sessioni", async () => {
  const id = await h.user("reset@example.test", PW, "reset");
  const b = new Browser(h), other = new Browser(h);
  await other.login("reset@example.test", PW);
  const ask = async () => { await b.post("/password-dimenticata", { email: "reset@example.test" }); return tokenOf(linkIn(await h.mail("reset@example.test", /nuova password/), /reimposta/)); };
  const first = await ask(), second = await ask();
  assert.equal((await b.go("GET", `/reimposta?t=${first}`)).status, 410, "il link vecchio muore quando ne chiedi uno nuovo");
  await h.pool.query("update pk_private.one_time_tokens set expires_at = now() - interval '1 second' where user_id = $1", [id]);
  assert.equal((await b.post("/reimposta", { t: second, password: NEW })).status, 410, "scaduto");
  const third = await ask();
  const ttl = (await h.pool.query("select extract(epoch from expires_at - now()) s from pk_private.one_time_tokens where user_id = $1 and purpose = 'reset'", [id])).rows[0].s;
  assert.ok(ttl > 1700 && ttl <= 1800, "30 minuti");
  assert.equal(await count("select count(*) from pk_private.one_time_tokens where token_hash = $1", [third]), 0, "nel database c'è solo l'impronta");
  assert.equal((await b.post("/reimposta", { t: third, password: "corta" })).status, 400, "password debole: il link resta valido");
  const both = await Promise.all([b.post("/reimposta", { t: third, password: NEW }), b.post("/reimposta", { t: third, password: `${NEW}-bis` })]);
  assert.deepEqual(both.map((r) => r.status).sort(), [303, 410], "due usi insieme: ne passa uno");
  assert.equal(await other.who(), null);
  await h.mail("reset@example.test", /è cambiata/);
});

test("CSRF: niente token, token di un altro, altra origine, origine assente", async () => {
  await h.user("csrf@example.test", PW, "csrf");
  const b = new Browser(h), attacker = new Browser(h);
  await b.login("csrf@example.test", PW);
  const mine = await b.csrf(), theirs = await attacker.csrf();
  const post = (csrf: string, headers = {}) => b.go("POST", "/account/sessioni", { body: new URLSearchParams({ csrf }), headers });
  assert.equal((await post("")).status, 403);
  assert.equal((await post(theirs)).status, 403);
  assert.equal((await post(mine, { Origin: "https://evil.test" })).status, 403);
  assert.equal((await post(mine, { Origin: "null" })).status, 403);
  assert.equal((await post(mine, { "Sec-Fetch-Site": "cross-site" })).status, 403);
  assert.equal((await b.go("POST", "/api/comments", { body: "{}", headers: { "Content-Type": "application/json" } })).status, 403);
  assert.equal((await post(mine)).status, 303, "quello giusto passa");
});

test("XSS: un commento resta testo", async () => {
  await h.user("xss@example.test", PW, "xss");
  const b = new Browser(h, undefined, `"><script>alert('ua')</script>`);
  await b.login("xss@example.test", PW);
  const evil = `<script>alert(1)</script><img src=x onerror=alert(2)>"'\``;
  assert.equal((await b.api("POST", "/api/comments", { spot_id: spot, body: evil })).status, 201);
  const pageRes = await b.go("GET", "/account"), text = await pageRes.text();
  assert.ok(text.includes("&#60;script&#62;alert(1)"), "mostrato, codificato");
  assert.ok(!/<(script|img|b)\b/i.test(text), "nessun tag creato dal testo");
  const csp = pageRes.headers.get("Content-Security-Policy")!;
  assert.ok(csp.includes("default-src 'none'") && !csp.includes("script-src") && !csp.includes("unsafe"));
  const list = await b.go("GET", `/api/comments?spot=${spot}`);
  assert.match(list.headers.get("Content-Type")!, /application\/json/);
  assert.equal(list.headers.get("X-Content-Type-Options"), "nosniff");
  const [c] = await list.json() as Record<string, unknown>[];
  assert.equal(c!.body, evil); assert.ok(!("user_id" in c!));
  // Lo stesso testo riflesso in un errore
  const r = await b.go("POST", "/accedi", { body: new URLSearchParams({ csrf: await b.csrf(), email: "xss@example.test", password: "<script>" }) });
  assert.ok(!(await r.text()).includes("<script>"));
});

test("SQL injection: i valori restano valori", async () => {
  const b = new Browser(h);
  const evil = "a'); drop table public.profiles; --@example.test";
  assert.equal((await b.login(evil, PW)).status, 400);
  assert.equal((await b.login("a@example.test", "' or '1'='1")).status, 401);
  await h.user("sql@example.test", PW, "sql"); await b.login("sql@example.test", PW);
  assert.equal((await b.go("GET", `/api/comments?spot=${encodeURIComponent("' or 1=1 --")}`)).status, 400);
  await b.api("POST", "/api/comments", { spot_id: spot, body: "'); delete from public.spots; --" });
  assert.equal((await b.api("POST", "/api/orders", { product_id: "x' or true --" })).status, 404);
  assert.ok(await count("select count(*) from public.spots") > 0 && await count("select count(*) from public.profiles") > 0);
});

test("ognuno vede solo le proprie cose, anche chiedendo quelle altrui per nome", async () => {
  const ida = await h.user("anna@example.test", PW, "anna"); await h.user("bruno@example.test", PW, "bruno");
  const a = new Browser(h), b = new Browser(h), anon = new Browser(h);
  await a.login("anna@example.test", PW); await b.login("bruno@example.test", PW);
  await h.pool.query("insert into public.ratings (user_id, spot_id, stars) values ($1, $2, 4)", [ida, spot]);
  await a.api("POST", "/api/comments", { spot_id: spot, body: "solo di anna" });
  assert.equal((await (await a.go("GET", "/api/db/ratings")).json() as []).length, 1);
  assert.deepEqual(await (await b.go("GET", `/api/db/ratings?user_id=eq.${ida}`)).json(), []);
  assert.deepEqual(await (await b.go("GET", `/api/db/profiles?id=eq.${ida}`)).json(), []);
  assert.ok(!(await (await b.go("GET", "/account")).text()).includes("solo di anna"));
  for (const t of ["ratings", "profiles", "messages", "shop_orders"]) assert.equal((await anon.go("GET", `/api/db/${t}`)).status, 401, t);
  assert.equal((await b.go("GET", "/api/db/auth_users")).status, 404);
  assert.equal((await b.api("PATCH", "/api/db/profiles?username=eq.bruno", { role: "admin" })).status, 403, "nessuno si promuove admin");
  assert.equal((await b.who())!.role, "user");
  assert.equal((await b.api("PATCH", "/api/db/profiles", { username: "x" })).status, 400, "modifica senza filtro rifiutata");
});

test("area admin: chiusa agli altri, e si chiude subito a chi perde il ruolo", async () => {
  await h.user("normale@example.test", PW, "normale"); const boss = await h.user("capo@example.test", PW, "capo", "admin");
  const u = new Browser(h), anon = new Browser(h), a = new Browser(h);
  await u.login("normale@example.test", PW); await a.login("capo@example.test", PW);
  for (const b of [u, anon]) {
    assert.equal((await b.go("GET", "/admin")).status, 404);
    assert.equal((await b.post("/admin/ordini", { id: spot, s: "paid" })).status, 404);
  }
  assert.ok(!(await (await u.go("GET", "/account")).text()).includes("/admin"));
  assert.equal((await a.go("GET", "/admin")).status, 200);
  const life = (await h.pool.query("select extract(epoch from expires_at - created_at) s, idle_seconds i from pk_private.sessions where user_id = $1", [boss])).rows[0];
  assert.deepEqual([Number(life.s), life.i], [43200, 3600]);
  await h.pool.query("update public.profiles set role = 'user' where id = $1", [boss]);
  assert.equal((await a.go("GET", "/admin")).status, 404);
  await h.pool.query("update public.profiles set banned = true where id = $1", [boss]);
  assert.equal(await a.who(), null, "un utente bannato perde la sessione");
});

test("prezzi e pagamenti: decide il server", async () => {
  await h.pool.query("insert into public.shop_products values ('corso', 'Corso', 2500, 'EUR', true), ('nascosto', 'N', 100, 'EUR', false)");
  await h.user("cliente@example.test", PW, "cliente"); await h.user("cassa@example.test", PW, "cassa", "admin");
  const u = new Browser(h), a = new Browser(h);
  await u.login("cliente@example.test", PW); await a.login("cassa@example.test", PW);
  assert.equal((await u.api("POST", "/api/orders", { product_id: "corso", amount_cents: 1 })).status, 400, "prezzo dal browser: rifiutato");
  assert.equal((await u.api("POST", "/api/orders", { product_id: "nascosto" })).status, 404);
  const order = await (await u.api("POST", "/api/orders", { product_id: "corso" })).json() as { id: string; amount_cents: number; status: string };
  assert.deepEqual([order.amount_cents, order.status], [2500, "pending"]);
  assert.equal((await u.api("PATCH", `/api/db/shop_orders?id=eq.${order.id}`, { status: "paid" })).status, 404);
  assert.equal((await a.post("/admin/ordini", { id: order.id, s: "paid" })).status, 303);
  const { rows: [o] } = await h.pool.query("select status, decided_by is not null as who from public.shop_orders where id = $1", [order.id]);
  assert.deepEqual(o, { status: "paid", who: true });
});

test("file caricati: tipo vero, peso, metadati, proprietario", async () => {
  await h.user("foto@example.test", PW, "foto"); await h.user("curioso@example.test", PW, "curioso");
  const u = new Browser(h), other = new Browser(h), anon = new Browser(h);
  await u.login("foto@example.test", PW); await other.login("curioso@example.test", PW);
  const send = async (data: Buffer, type = "image/jpeg") => u.go("POST", "/api/uploads", { body: new Uint8Array(data), headers: { "Content-Type": type, "X-CSRF-Token": await u.csrf() } });
  const seg = (m: number, d: Buffer) => Buffer.concat([Buffer.from([0xff, m, (d.length + 2) >> 8, (d.length + 2) & 255]), d]);
  const jpg = (w: number) => Buffer.concat([Buffer.from([0xff, 0xd8]), seg(0xe0, Buffer.from("JFIF\0\x01\x01\0\0\x01\0\x01\0\0")), seg(0xe1, Buffer.from("Exif\0\0GPS 41.9028,12.4964")),
    seg(0xc0, Buffer.from([8, w >> 8, w & 255, w >> 8, w & 255, 1, 1, 0x11, 0])), seg(0xda, Buffer.from([1, 1, 0, 0, 63, 0])), Buffer.from([1, 2, 0xff, 0, 3, 0xff, 0xd9]), Buffer.from("<script>coda</script>")]);
  assert.equal((await send(Buffer.from("<html><script>alert(1)</script>"))).status, 415, "HTML travestito da JPEG");
  assert.equal((await send(Buffer.from("<svg onload=alert(1)>"), "image/svg+xml")).status, 415);
  assert.equal((await send(Buffer.from([0xff, 0xd8, 0xff, 0xe0]))).status, 415, "JPEG troncato");
  assert.equal((await send(Buffer.alloc(5 * 1024 * 1024 + 1, 0xff))).status, 413, "oltre 5 MB");
  assert.equal((await send(jpg(20000))).status, 413, "20.000 pixel");
  const ok = await send(jpg(64)); assert.equal(ok.status, 201);
  const { id } = await ok.json() as { id: string };
  const saved = [...h.files.values()].at(-1)!;
  assert.ok(!saved.includes("GPS") && !saved.includes("script"), "via posizione e dati accodati");
  const mine = await u.go("GET", `/api/uploads/${id}`);
  assert.equal(mine.status, 200); assert.equal(mine.headers.get("Content-Type"), "image/jpeg"); assert.equal(mine.headers.get("Cache-Control"), "no-store");
  assert.equal((await other.go("GET", `/api/uploads/${id}`)).status, 404);
  assert.equal((await anon.go("GET", `/api/uploads/${id}`)).status, 401);
});

test("CORS: solo il mio dominio", async () => {
  const b = new Browser(h);
  const evil = await b.go("GET", "/api/session", { headers: { Origin: "https://evil.test" } });
  assert.equal(evil.headers.get("Access-Control-Allow-Origin"), null);
  assert.equal((await b.go("OPTIONS", "/api/session", { headers: { Origin: "https://evil.test" } })).status, 403);
  const good = await b.go("GET", "/api/session", { headers: { Origin: h.origin } });
  assert.equal(good.headers.get("Access-Control-Allow-Origin"), h.origin);
});

test("intestazioni di sicurezza: pagine, API, errori e file statici", async () => {
  const b = new Browser(h);
  for (const p of ["/accedi", "/api/session", "/api/inesistente", "/admin", "/pk.css"]) {
    const r = await b.go("GET", p);
    for (const n of ["Content-Security-Policy", "Strict-Transport-Security", "X-Frame-Options", "Referrer-Policy", "Permissions-Policy", "Cross-Origin-Opener-Policy"]) assert.ok(r.headers.get(n), `${n} su ${p}`);
    assert.equal(r.headers.get("X-Content-Type-Options"), "nosniff", p);
    assert.equal(r.headers.get("X-Powered-By"), null);
  }
});

test("nessun file privato scaricabile", async () => {
  const b = new Browser(h);
  for (const p of ["/.env", "/.dev.vars", "/.git/config", "/wrangler.jsonc", "/package.json", "/src/index.ts", "/../wrangler.jsonc", "/%2e%2e/wrangler.jsonc", "/_headers",
    "/admin-inviti.html", "/backup-quotidiano.json", "/supabase/migrations/0012_accesso_sicuro.sql", "/node_modules/pg/package.json"]) {
    assert.equal((await b.go("GET", p)).status, 404, p);
  }
});

test("gli errori non raccontano niente", async () => {
  const b = new Browser(h);
  await h.user("err@example.test", PW, "err"); await b.login("err@example.test", PW);
  await h.pool.query("alter function public.gw_my_activity(uuid) rename to gw_tmp");
  const r = await b.go("GET", "/account"), text = await r.text();
  await h.pool.query("alter function public.gw_tmp(uuid) rename to gw_my_activity");
  assert.equal(r.status, 500); assert.match(text, /Codice: [0-9a-f]{8}/);
  assert.ok(!/gw_|supabase|at async|\.ts|stack/i.test(text));
  assert.ok(!(await (await b.go("GET", "/api/db/ratings?colonna_inventata=eq.1")).text()).includes("colonna"));
});

test("rate limit", async () => {
  const b = new Browser(h, "192.0.2.200");
  const codes = [];
  for (let i = 0; i < 12; i++) codes.push((await b.post("/password-dimenticata", { email: `n${i}@example.test` })).status);
  assert.deepEqual([codes.filter((s) => s === 200).length, codes.at(-1)], [10, 429]);
  await h.user("chiacchierone@example.test", PW, "chiacchierone"); const c = new Browser(h); await c.login("chiacchierone@example.test", PW);
  const out = []; for (let i = 0; i < 11; i++) out.push((await c.api("POST", "/api/comments", { spot_id: spot, body: `n ${i}` })).status);
  assert.equal(out.at(-1), 429);
});

test("il token scaduto si rinnova sul server; se il rinnovo è revocato si esce", async () => {
  const id = await h.user("rinnovo@example.test", PW, "rinnovo");
  h.accessTtl = 1;
  const b = new Browser(h); await b.login("rinnovo@example.test", PW);
  h.accessTtl = 3600;
  assert.equal((await b.go("GET", "/account")).status, 200);
  await h.pool.query("delete from auth.sessions where user_id = $1", [id]);
  await h.pool.query("update pk_private.sessions set access_exp = now() where user_id = $1", [id]);
  assert.equal((await b.go("GET", "/account")).status, 401);
  assert.equal(await b.who(), null);
});

test("utente cancellato: fuori subito, anche se era collegato", async () => {
  const one = await h.user("cancellato1@example.test", PW, "cancellato1"), two = await h.user("cancellato2@example.test", PW, "cancellato2");
  const a = new Browser(h), b = new Browser(h);
  await a.login("cancellato1@example.test", PW); await b.login("cancellato2@example.test", PW);
  assert.ok(await a.who() && await b.who());
  await h.pool.query("delete from auth.users where id = $1", [one]);
  await h.pool.query("delete from public.profiles where id = $1", [two]);
  assert.equal(await a.who(), null, "cancellato da Authentication");
  assert.equal(await b.who(), null, "cancellato solo dalla tabella profiles");
  assert.equal((await b.login("cancellato2@example.test", PW)).status, 401);
});

test("uscita e «scollega gli altri»", async () => {
  await h.user("esci@example.test", PW, "esci");
  const a = new Browser(h), b = new Browser(h);
  await a.login("esci@example.test", PW); await b.login("esci@example.test", PW);
  await a.post("/account/sessioni", {});
  assert.equal(await b.who(), null); assert.equal((await a.who())?.name, "esci");
  const old = new Map(a.cookies); await a.post("/esci", {}); a.cookies = old;
  assert.equal(await a.who(), null, "il cookie copiato prima dell'uscita non vale più");
});

test("la chiave segreta va solo alle funzioni del server, mai alle tabelle degli utenti", () => {
  for (const s of h.seen.filter((x) => x.path.startsWith("/rest/v1/") && !x.path.startsWith("/rest/v1/rpc/gw_"))) assert.match(s.apikey!, /^sb_publishable_/, s.path);
});

test("app: mappa solo con account e presa d'atto, chat fra due persone, proposta di uno spot", async () => {
  const ida = await h.user("ada@example.test", PW, "Ada Rossi"), idb = await h.user("ben@example.test", PW, "Ben"), boss = await h.user("mod@example.test", PW, "mod", "admin");
  const a = new Browser(h), b = new Browser(h), m = new Browser(h), anon = new Browser(h);
  for (const [x, e] of [[a, "ada"], [b, "ben"], [m, "mod"]] as const) await x.login(`${e}@example.test`, PW);
  const list = async (x: Browser, url: string) => await (await x.go("GET", url)).json() as Record<string, any>[];
  for (const p of ["/api/db/spots", "/api/db/videos", "/api/people?q=ada", "/api/chat-names", `/api/comments?spot=${spot}`]) assert.equal((await anon.go("GET", p)).status, 401, p);

  const text = readFileSync(new URL("../../mobile/assets/legal/safety_notice_v2.md", import.meta.url));
  const ACK = { version: "v2", text_sha256: createHash("sha256").update(text).digest("hex"), experience: "beginner", terms_version: "3" };
  assert.deepEqual(await list(a, "/api/db/spots?select=id"), [], "prima della presa d'atto");
  for (const [wrong, why] of [[{ text_sha256: "x" }, "testo diverso"], [{ experience: null }, "nessuna dichiarazione"], [{ terms_version: null }, "Termini non accettati"],
    [{ version: "v1" }, "versione vecchia"], [{ accepted_at: "2020-01-01" }, "data falsa"]] as const) {
    assert.equal((await a.api("POST", "/api/db/safety_acknowledgements", { user_id: ida, ...ACK, ...wrong })).status, 403, why);
  }
  assert.equal((await a.api("POST", "/api/db/safety_acknowledgements", { user_id: idb, ...ACK })).status, 403, "non a nome di un altro");
  assert.equal((await a.api("POST", "/api/db/safety_acknowledgements", { user_id: ida, ...ACK })).status, 201);
  assert.ok((await list(a, "/api/db/spots?select=id,name,spot_photos(url)")).length > 0);
  const again = await a.api("POST", "/api/db/safety_acknowledgements", { user_id: ida, ...ACK });
  assert.deepEqual([again.status, ((await again.json()) as { code: string }).code], [400, "23505"]);
  const ownAck = `/api/db/safety_acknowledgements?user_id=eq.${ida}&version=eq.v2`;
  assert.equal((await a.api("PATCH", ownAck, { accepted_at: "2020-01-01" })).status, 403, "la data non si riscrive");
  assert.ok((await a.api("PATCH", ownAck, { revoked_at: "2026-01-01T00:00:00Z" })).ok);
  assert.deepEqual(await list(a, "/api/db/spots?select=id"), [], "revocato: niente spot");
  assert.ok((await a.api("PATCH", ownAck, { revoked_at: null, experience: "experienced" })).ok);
  assert.deepEqual((await h.pool.query("select experience, accepted from pk_private.safety_history where user_id = $1 order by id", [ida])).rows,
    [{ experience: "beginner", accepted: true }, { experience: "beginner", accepted: false }, { experience: "experienced", accepted: true }]);

  assert.deepEqual((await list(a, "/api/people?q=ben")).map((p) => p.name), ["Ben"]);
  assert.deepEqual(await list(a, "/api/people?q=en"), [], "né per pezzi di nome, né sotto le tre lettere");
  const chat = await (await a.api("POST", "/api/db/chats?select=id", { is_group: false, created_by: ida }, { Accept: "application/vnd.pgrst.object+json", Prefer: "return=representation" })).json() as { id: string };
  assert.equal((await a.api("POST", "/api/db/chat_members", [{ chat_id: chat.id, user_id: ida }, { chat_id: chat.id, user_id: idb }])).status, 201);
  assert.equal((await a.api("POST", "/api/db/messages", { chat_id: chat.id, sender_id: ida, body: "ciao" })).status, 201);
  assert.equal((await a.api("POST", "/api/db/messages", { chat_id: chat.id, sender_id: idb, body: "falso" })).status, 403);
  assert.deepEqual((await list(b, `/api/db/messages?chat_id=eq.${chat.id}`)).map((x) => x.body), ["ciao"]);
  assert.deepEqual((await list(b, "/api/chat-names")).map((x) => x.name).sort(), ["Ada Rossi", "Ben"]);
  assert.deepEqual(await list(m, "/api/db/messages"), [], "l'admin non legge le chat");
  await b.api("POST", "/api/db/blocked_users?on_conflict=blocker_id,blocked_id", { blocker_id: idb, blocked_id: ida });
  assert.equal((await a.api("POST", "/api/db/messages", { chat_id: chat.id, sender_id: ida, body: "ancora" })).status, 403, "bloccato");
  assert.deepEqual(await list(a, "/api/people?q=ben"), [], "chi mi ha bloccato non si trova");

  assert.equal((await a.api("POST", "/api/db/spots", { name: "Mio", lat: 1, lng: 2, status: "verified", author_id: ida })).status, 403);
  assert.equal((await a.api("POST", "/api/db/spots", { name: "<b>Mio</b>", lat: 1, lng: 2, status: "pending", author_id: ida })).status, 201);
  const page = await (await m.go("GET", "/admin")).text();
  assert.ok(page.includes("&#60;b&#62;Mio"));
  const [mine] = await list(a, "/api/db/spots?status=eq.pending");
  assert.equal((await a.post("/admin/spot", { id: mine!.id, s: "ok" })).status, 404);
  assert.equal((await m.post("/admin/spot", { id: mine!.id, s: "no" })).status, 400, "senza motivo");
  assert.equal((await m.post("/admin/spot", { id: mine!.id, s: "no", reason: "doppione" })).status, 303);
  assert.equal((await list(a, "/api/db/moderation_notices"))[0]!.reason, "doppione");

  await h.pool.query("update public.profiles set suspended_until = now() + interval '1 day' where id = $1", [idb]);
  assert.equal((await b.api("PATCH", `/api/db/profiles?id=eq.${idb}`, { suspended_until: null })).status, 403, "nessuno si toglie la sospensione");
  await h.pool.query("update public.profiles set deletion_requested_at = now() - interval '31 days' where id = $1", [ida]);
  await h.pool.query("select public.gw_maintenance()");
  assert.equal(await count("select count(*) from auth.users where id = $1", [ida]), 0);
  assert.equal(await count("select count(*) from public.messages where body = 'ciao' and sender_id is null"), 1, "il messaggio resta, senza autore");
  assert.ok(boss);
});

test("email: con Gmail parte da lì, firmabile e senza comandi infilati; se Gmail rifiuta passa all'altro servizio", async () => {
  await h.user("posta@example.test", PW, "posta");
  const b = new Browser(h);
  await b.post("/password-dimenticata", { email: "posta@example.test" });
  await h.mail("posta@example.test", /nuova password/); // rifiutata da Gmail, arrivata di riserva
  assert.equal(h.gmail.length, 0);
  assert.ok(h.log.includes("smtp accesso: 535"), "nei registri c'è il motivo");
  assert.ok(!h.log.includes("posta@example.test"), "ma non l'indirizzo");
  assert.ok(!h.log.includes("abcdefghijklmnop"), "la password non finisce nei log");

  h.gmailRefuses = false;
  try {
    await b.post("/password-dimenticata", { email: "posta@example.test" });
    for (let i = 0; i < 100 && !h.gmail.length; i++) await new Promise((r) => setTimeout(r, 30));
    const talk = h.gmail[0]!;
    assert.ok(talk.includes(`AUTH PLAIN ${Buffer.from("\0prova@example.test\0abcdefghijklmnop").toString("base64")}`));
    assert.match(talk, /MAIL FROM:<prova@example\.test>\r\nRCPT TO:<posta@example\.test>\r\nDATA\r\n/);
    assert.match(talk, /multipart\/alternative/);
    const parts = [...talk.matchAll(/base64\r\n\r\n([A-Za-z0-9+/=\r\n]+?)\r\n--/g)].map((m) => Buffer.from(m[1]!, "base64").toString());
    assert.equal(parts.length, 2);
    for (const p of parts) assert.ok(p.includes(`${h.origin}/reimposta?t=`));
    assert.ok(talk.split("\r\n").every((l) => l.length <= 200));
    assert.equal(h.mails.filter((m) => m.to === "posta@example.test").length, 0, "una sola email, non due");
  } finally { h.gmailRefuses = true; }
});

test("dal link valgono le stesse regole dell'accesso con password", async () => {
  const id = await h.user("sospeso@example.test", PW, "sospeso");
  await h.pool.query("update public.profiles set suspended_until = now() + interval '1 day' where id = $1", [id]);
  const b = new Browser(h);
  await b.post("/password-dimenticata", { email: "sospeso@example.test" });
  const res = await b.post("/reimposta", { t: tokenOf(linkIn(await h.mail("sospeso@example.test", /nuova password/), /reimposta/)), password: NEW });
  // La sospensione non vieta l'accesso con password: qui deve valere la stessa regola, né più né meno.
  assert.equal(res.headers.get("Location"), (await new Browser(h).login("sospeso@example.test", NEW)).headers.get("Location") ?? "/accedi?m=password");
});
