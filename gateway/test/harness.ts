/**
 * Banco di prova: il Worker gira in `workerd`, il runtime vero di Cloudflare;
 * il database è un PostgreSQL vero con la migrazione 0012 e lo schema che ha la
 * forma di quello di produzione.
 *
 * Supabase è sostituito da un piccolo server che parla con quel database:
 * esegue le funzioni e le letture con i ruoli service_role, authenticated e
 * anon, quindi privilegi e RLS sono quelli reali. Per Auth riproduce codici
 * d'errore e regole letti dal sorgente di github.com/supabase/auth
 * (internal/api/token.go, admin.go). NON è Supabase: il collaudo finale va
 * fatto su un progetto di prova.
 */
import { type ChildProcess, spawn } from "node:child_process";
import { createHmac, randomBytes, randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import { type IncomingMessage, type Server, type ServerResponse, createServer } from "node:http";
import { type AddressInfo, type Server as TcpServer, createServer as createTcp } from "node:net";
import { fileURLToPath } from "node:url";
import pg from "pg";

const path = (p: string) => fileURLToPath(new URL(p, import.meta.url));
const SECRET = "sb_secret_solo-per-i-test-000000", PUBLISHABLE = "sb_publishable_solo-per-i-test";
const JWT = "chiave-di-prova";
export interface Mail { to: string; subject: string; text: string }

export class Harness {
  origin = "";
  mails: Mail[] = [];
  /** Cosa ha ricevuto il finto Supabase: serve a dimostrare cosa NON esce dal server. */
  seen: { path: string; apikey: string | undefined; auth: string | undefined }[] = [];
  files = new Map<string, Buffer>();
  /** Finto Gmail: conversazioni ricevute; con `gmailRefuses` rifiuta la password. */
  gmail: string[] = [];
  gmailRefuses = true;
  private smtp!: TcpServer;
  accessTtl = 3600;
  log = "";
  pool!: pg.Pool;
  private server!: Server;
  private worker!: ChildProcess;

  async start(): Promise<void> {
    const name = `pk_gateway_${process.pid}`;
    const admin = new pg.Client({ database: "postgres" });
    await admin.connect();
    await admin.query(`drop database if exists ${name}`);
    await admin.query(`create database ${name}`);
    await admin.end();
    this.pool = new pg.Pool({ database: name, max: 20 });
    this.pool.on("error", () => {});
    await this.pool.query("create extension pgcrypto");
    for (const f of ["../../supabase/tests/rls/00_supabase_stub.sql", "../../supabase/tests/rls/10_schema_produzione.sql", "../../supabase/migrations/0012_accesso_sicuro.sql", "../../supabase/migrations/0013_schema_reale.sql", "../../supabase/migrations/0014_spot_del_mondo.sql", "../../supabase/migrations/0015_lancio_gratuito.sql", "../../supabase/migrations/0016_app.sql", "../../supabase/migrations/0017_avvisi.sql", "../../supabase/migrations/0018_livelli_video.sql"]) {
      await this.pool.query(readFileSync(path(f), "utf8"));
    }

    this.server = createServer((req, res) => void this.handle(req, res).catch((e) => { res.writeHead(500); res.end(String(e)); }));
    await new Promise<void>((done) => this.server.listen(0, "127.0.0.1", done));
    const upstream = `http://127.0.0.1:${(this.server.address() as AddressInfo).port}`;

    this.smtp = createTcp((s) => {
      let talk = "", data = false, seen = 0;
      s.on("error", () => {});
      s.write("220 finto\r\n");
      s.on("data", (d) => {
        talk += d;
        for (let end; (end = talk.indexOf(data ? "\r\n.\r\n" : "\r\n", seen)) >= 0;) {
          const line = talk.slice(seen, end); seen = end + (data ? 5 : 2);
          if (data) { data = false; this.gmail.push(talk); s.write("250 ok\r\n"); }
          else if (line.startsWith("EHLO")) s.write("250-finto\r\n250 AUTH PLAIN\r\n");
          else if (line.startsWith("AUTH")) s.write(this.gmailRefuses ? "535 no\r\n" : "235 ok\r\n");
          else if (line === "DATA") { data = true; s.write("354 vai\r\n"); }
          else s.write("250 ok\r\n");
        }
      });
    });
    await new Promise<void>((done) => this.smtp.listen(0, "127.0.0.1", done));

    const port = 20000 + Math.floor(Math.random() * 20000);
    this.origin = `http://localhost:${port}`;
    const vars = {
      ENVIRONMENT: "development", APP_ORIGIN: this.origin, SUPABASE_URL: upstream, SUPABASE_PUBLISHABLE_KEY: PUBLISHABLE,
      SUPABASE_SECRET_KEY: SECRET, SESSION_KEY: randomBytes(32).toString("base64"), MAIL_PROVIDER: "brevo",
      MAIL_FROM: "prova@example.test", MAIL_API_KEY: "chiave-posta-di-prova", MAIL_API_URL: `${upstream}/mail`, BREACH_CHECK_URL: `${upstream}/range/`,
      GMAIL_APP_PASSWORD: "abcd efgh ijkl mnop", GMAIL_TEST_PORT: String((this.smtp.address() as AddressInfo).port),
    };
    this.worker = spawn(path("../node_modules/.bin/wrangler"), ["dev", "--ip", "127.0.0.1", "--port", String(port), "--show-interactive-dev-session=false",
      ...Object.entries(vars).flatMap(([k, v]) => ["--var", `${k}:${v}`])],
      { cwd: path(".."), detached: true, env: { ...process.env, WRANGLER_SEND_METRICS: "false", CI: "1" } });
    for (const s of [this.worker.stdout!, this.worker.stderr!]) s.on("data", (d) => { this.log += d; });
    for (let i = 0; ; i++) {
      try { await fetch(`${this.origin}/pk.css`); break; } catch { if (i > 240) throw new Error(`il Worker non parte:\n${this.log}`); }
      await new Promise((r) => setTimeout(r, 250));
    }
  }

  async stop(): Promise<void> {
    try { process.kill(-this.worker.pid!, "SIGTERM"); } catch { /* già fermo */ }
    this.smtp.close();
    this.server.closeAllConnections();
    this.server.close();
    await this.pool.end();
  }

  async user(email: string, password: string, name: string, role = "user"): Promise<string> {
    const id = randomUUID();
    await this.pool.query("insert into auth.users (id, email, encrypted_password, email_confirmed_at, raw_user_meta_data) values ($1, $2, crypt($3, gen_salt('bf', 6)), now(), $4)",
      [id, email, password, { username: name }]);
    await this.pool.query("update public.profiles set role = $2 where id = $1", [id, role]);
    return id;
  }

  /** La posta parte dopo la risposta: si aspetta che arrivi. */
  async mail(to: string, subject: RegExp): Promise<Mail> {
    for (let i = 0; i < 100; i++) {
      const at = this.mails.findIndex((m) => m.to === to && subject.test(m.subject));
      if (at >= 0) return this.mails.splice(at, 1)[0]!;
      await new Promise((r) => setTimeout(r, 30));
    }
    throw new Error(`nessuna email ${subject} per ${to}`);
  }

  private jwt(claims: object): string {
    const body = `${Buffer.from('{"alg":"HS256"}').toString("base64url")}.${Buffer.from(JSON.stringify(claims)).toString("base64url")}`;
    return `${body}.${createHmac("sha256", JWT).update(body).digest("base64url")}`;
  }

  private async handle(req: IncomingMessage, res: ServerResponse): Promise<void> {
    const url = new URL(req.url!, "http://x"), chunks: Buffer[] = [];
    for await (const c of req) chunks.push(c as Buffer);
    const raw = Buffer.concat(chunks);
    const body = () => JSON.parse(raw.toString() || "{}");
    const send = (status: number, data?: unknown) => { res.writeHead(status, { "Content-Type": "application/json" }); res.end(data === undefined ? "" : JSON.stringify(data)); };
    const apikey = req.headers.apikey as string | undefined, auth = req.headers.authorization;

    if (url.pathname === "/mail") { const m = body(); this.mails.push({ to: m.to[0].email, subject: m.subject, text: m.textContent }); return send(201, {}); }
    if (url.pathname.startsWith("/range/")) {
      res.writeHead(200); res.end(`${this.breached.get(url.pathname.slice(7)) ?? "0".repeat(35)}:42\r\n`); return;
    }
    this.seen.push({ path: url.pathname + url.search, apikey, auth });
    if (apikey !== SECRET && apikey !== PUBLISHABLE) return send(401, { message: "Invalid API key" });
    const service = apikey === SECRET;

    const issue = async (u: { id: string }) => {
      const refresh = randomBytes(9).toString("base64url");
      await this.pool.query("insert into auth.sessions (user_id, refresh) values ($1, $2)", [u.id, refresh]);
      send(200, { access_token: this.jwt({ sub: u.id, role: "authenticated", exp: Date.now() / 1000 + this.accessTtl }), refresh_token: refresh, expires_in: this.accessTtl, user: { id: u.id } });
    };
    if (url.pathname === "/auth/v1/token") {
      const b = body();
      if (url.searchParams.get("grant_type") === "refresh_token") {
        const { rows: [s] } = await this.pool.query("delete from auth.sessions where refresh = $1 returning user_id as id", [b.refresh_token]);
        return s ? issue(s) : send(400, { code: 400, error_code: "refresh_token_not_found", msg: "x" });
      }
      const { rows: [u] } = await this.pool.query("select id, email_confirmed_at, encrypted_password = crypt($2, encrypted_password) as ok from auth.users where email = $1", [b.email, b.password]);
      if (!u?.ok) return send(400, { code: 400, error_code: "invalid_credentials", msg: "Invalid login credentials" });
      if (!u.email_confirmed_at) return send(400, { code: 400, error_code: "email_not_confirmed", msg: "Email not confirmed" });
      return issue(u);
    }
    if (url.pathname === "/auth/v1/admin/generate_link") {
      if (!service) return send(401, { code: 401, error_code: "no_authorization" });
      const { rows: [u] } = await this.pool.query("select id from auth.users where email = $1", [body().email]);
      const hashed = randomBytes(12).toString("hex");
      this.links.set(hashed, u.id);
      return send(200, { hashed_token: hashed, verification_type: "magiclink" });
    }
    if (url.pathname === "/auth/v1/verify") {
      const id = this.links.get(body().token_hash);
      this.links.delete(body().token_hash);
      return id ? issue({ id }) : send(403, { code: 403, error_code: "otp_expired" });
    }
    if (url.pathname.startsWith("/auth/v1/admin/users")) {
      if (!service) return send(401, { code: 401, error_code: "no_authorization" });
      const b = body(), id = url.pathname.split("/")[5];
      if (req.method === "PUT") {
        await this.pool.query("update auth.users set encrypted_password = coalesce(crypt($2, gen_salt('bf', 6)), encrypted_password), email_confirmed_at = case when $3 then now() else email_confirmed_at end where id = $1", [id, b.password ?? null, b.email_confirm ?? false]);
        if (b.password) await this.pool.query("delete from auth.sessions where user_id = $1", [id]);
        return send(200, { id });
      }
      if ((await this.pool.query("select 1 from auth.users where email = $1", [b.email])).rowCount) return send(422, { code: 422, error_code: "email_exists", msg: "x" });
      const nid = randomUUID();
      await this.pool.query("insert into auth.users (id, email, encrypted_password, raw_user_meta_data) values ($1, $2, crypt($3, gen_salt('bf', 6)), $4)", [nid, b.email, b.password, b.user_metadata]);
      return send(200, { id: nid });
    }
    if (url.pathname.startsWith("/storage/v1/object/pk-uploads/")) {
      if (!service) return send(403, {});
      const key = url.pathname.slice(30);
      if (req.method === "POST") { this.files.set(key, raw); return send(200, {}); }
      const f = this.files.get(key);
      if (!f) return send(404, {});
      res.writeHead(200); res.end(f); return;
    }
    if (url.pathname.startsWith("/rest/v1/")) return this.rest(url, req.method!, body, service, auth, send, (req.headers.accept ?? "").includes("pgrst.object"));
    send(404, {});
  }
  private links = new Map<string, string>();
  breached = new Map<string, string>();

  /** Il sottoinsieme di PostgREST che serve, con i ruoli veri del database. */
  private async rest(url: URL, method: string, body: () => any, service: boolean, auth: string | undefined, send: (s: number, d?: unknown) => void, one = false): Promise<void> {
    const claims = auth ? Buffer.from(auth.split(".")[1]!, "base64url").toString() : "{}";
    const db = await this.pool.connect();
    try {
      await db.query("begin");
      await db.query("select set_config('request.jwt.claims', $1, true)", [claims]);
      await db.query(`set local role ${service ? "service_role" : auth ? "authenticated" : "anon"}`);
      const id = (s: string) => { if (!/^[a-z_][a-z0-9_]*$/.test(s)) throw new Error("nome"); return `"${s}"`; };
      const name = url.pathname.slice(9);
      let out: unknown;
      if (name.startsWith("rpc/")) {
        const args = Object.entries(body()), fn = name.slice(4);
        const call = `public.${id(fn)}(${args.map(([k], i) => `${id(k)} => $${i + 1}`).join(", ")})`;
        // PostgREST restituisce un elenco per le funzioni che danno più righe.
        const set = (await db.query("select proretset from pg_proc where proname = $1", [fn])).rows[0]?.proretset;
        out = set ? (await db.query(`select * from ${call}`, args.map(([, v]) => v))).rows : (await db.query(`select to_jsonb(${call}) as v`, args.map(([, v]) => v))).rows[0]?.v ?? null;
      } else {
        const p = url.searchParams, where: string[] = [], values: unknown[] = [], t = `public.${id(name)}`;
        for (const [k, v] of p) {
          if (["select", "order", "limit", "offset", "on_conflict", "columns"].includes(k)) continue;
          if (v.startsWith("in.")) { values.push(v.slice(4, -1).split(",").map((x) => x.replace(/^"|"$/g, ""))); where.push(`${id(k)}::text = any($${values.length})`); }
          else { values.push(v.replace(/^eq\./, "")); where.push(`${id(k)}::text = $${values.length}`); }
        }
        const cond = where.length ? ` where ${where.join(" and ")}` : "";
        const cols = (p.get("select") ?? "*").replace(/\s/g, "").split(/,(?![^(]*\))/).map((c) => {
          const nested = /^([a-z_]+)(?:!inner)?\((.*)\)$/.exec(c);
          if (!nested) return c === "*" ? "*" : id(c);
          const [, rel = "", sub = ""] = nested, inner = sub.split(",").map(id).join(", ");
          // Solo i collegamenti che l'app usa davvero.
          const link = ({ spot_photos: "r.spot_id = t.id", chat_members: "r.chat_id = t.id", chats: "r.id = t.chat_id" } as Record<string, string>)[rel];
          if (!link) throw new Error(`collegamento sconosciuto: ${rel}`);
          return `(select coalesce(jsonb_agg(x), '[]') from (select ${inner} from public.${id(rel)} r where ${link}) x) as ${id(rel)}`;
        }).join(", ");
        const order = p.get("order"), tail = `${order ? ` order by ${order.split(",").map((o) => { const [k = "", dir] = o.split("."); return `${id(k)} ${dir === "desc" ? "desc" : "asc"}`; }).join(", ")}` : ""} limit ${Math.min(Number(p.get("limit") ?? 1000), 1000)} offset ${Number(p.get("offset") ?? 0)}`;
        if (method === "GET") out = (await db.query(`select ${cols} from ${t} t${cond.replace("where", "where")}${tail}`, values)).rows;
        else if (method === "DELETE") await db.query(`delete from ${t}${cond}`, values);
        else if (method === "PATCH") {
          const e = Object.entries(body());
          await db.query(`update ${t} set ${e.map(([k], i) => `${id(k)} = $${values.length + i + 1}`).join(", ")}${cond}`, [...values, ...e.map(([, v]) => v)]);
        } else {
          const data = body(), rows = (Array.isArray(data) ? data : [data]) as Record<string, unknown>[], keys = Object.keys(rows[0]!), args: unknown[] = [];
          const lines = rows.map((r) => `(${keys.map((k) => { args.push(r[k]); return `$${args.length}`; }).join(", ")})`).join(", ");
          const conflict = p.get("on_conflict");
          const res = await db.query(`insert into ${t} as t (${keys.map(id).join(", ")}) values ${lines}${conflict ? ` on conflict (${conflict.split(",").map(id).join(", ")}) do update set ${keys.map((k) => `${id(k)} = excluded.${id(k)}`).join(", ")}` : ""}${p.has("select") ? ` returning ${cols}` : ""}`, args);
          if (p.has("select")) out = res.rows;
        }
        if (one) { if ((out as unknown[]).length !== 1) { await db.query("rollback"); return send(406, { code: "PGRST116", message: "righe" }); } out = (out as unknown[])[0]; }
      }
      await db.query("commit");
      send(method === "POST" && !name.startsWith("rpc/") ? 201 : 200, out);
    } catch (e) {
      await db.query("rollback");
      const code = (e as { code?: string }).code;
      send(code === "42501" ? 403 : code === "23503" ? 409 : 400, { code, message: String(e) });
    } finally { db.release(); }
  }
}

/** Un browser: tiene i cookie e manda le intestazioni che un browser manderebbe. */
export class Browser {
  readonly h: Harness;
  readonly ip: string;
  readonly ua: string;
  cookies = new Map<string, string>();
  constructor(h: Harness, ip = `198.51.100.${Math.floor(Math.random() * 250) + 1}`, ua = "Mozilla/5.0 Prova") { this.h = h; this.ip = ip; this.ua = ua; }

  async go(method: string, url: string, init: { body?: BodyInit; headers?: Record<string, string> } = {}): Promise<Response> {
    const headers: Record<string, string> = { "User-Agent": this.ua, "CF-Connecting-IP": this.ip, Cookie: [...this.cookies].map(([k, v]) => `${k}=${v}`).join("; "),
      ...(method === "GET" ? {} : { Origin: this.h.origin, "Sec-Fetch-Site": "same-origin" }), ...init.headers };
    const res = await fetch(this.h.origin + url, { method, headers, redirect: "manual", ...(init.body === undefined ? {} : { body: init.body }) });
    for (const c of res.headers.getSetCookie()) {
      const [pair = "", ...attrs] = c.split("; "), at = pair.indexOf("=");
      if (attrs.includes("Max-Age=0")) this.cookies.delete(pair.slice(0, at)); else this.cookies.set(pair.slice(0, at), pair.slice(at + 1));
    }
    return res;
  }
  async csrf(): Promise<string> { return ((await (await this.go("GET", "/api/session")).json()) as { csrf: string }).csrf; }
  async post(url: string, fields: Record<string, string>): Promise<Response> {
    return this.go("POST", url, { body: new URLSearchParams({ csrf: await this.csrf(), ...fields }) });
  }
  async api(method: string, url: string, data?: unknown, headers: Record<string, string> = {}): Promise<Response> {
    return this.go(method, url, { body: data === undefined ? undefined : JSON.stringify(data), headers: { "Content-Type": "application/json", "X-CSRF-Token": await this.csrf(), ...headers } } as never);
  }
  login(email: string, password: string): Promise<Response> { return this.post("/accedi", { email, password }); }
  async who(): Promise<{ name: string; role: string } | null> { return ((await (await this.go("GET", "/api/session")).json()) as { user: { name: string; role: string } | null }).user; }
}
export const linkIn = (mail: Mail, pattern: RegExp): string => {
  const found = mail.text.match(/https?:\/\/\S+/g)?.find((l) => pattern.test(l));
  if (!found) throw new Error("link non trovato");
  const u = new URL(found);
  return u.pathname + u.search;
};
