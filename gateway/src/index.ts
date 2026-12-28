/** Ingresso del Worker: ordine dei controlli, rotte, risposta agli errori. */
import * as account from "./account.ts";
import * as api from "./api.ts";
import { Context } from "./app.ts";
import * as auth from "./auth.ts";
import { type Config, ConfigError, type Env, loadConfig } from "./config.ts";
import { Vault } from "./crypto.ts";
import { html, page } from "./html.ts";
import { DYNAMIC_HEADERS, HttpError, assertSameOrigin, json, readForm, redirect } from "./security.ts";
import { Supabase } from "./supabase.ts";

type Form = Map<string, string>;
const PAGES: Record<string, (c: Context) => Promise<Response>> = {
  "/accedi": (c) => auth.loginPage(c), "/registrati": (c) => auth.signupPage(c), "/password-dimenticata": auth.forgotPage,
  "/reimposta": (c) => auth.resetPage(c), "/conferma": auth.confirmPage, "/sicurezza/accesso": auth.alertPage,
  "/account": account.accountPage, "/admin": account.adminPage,
  "/api/session": api.sessionInfo, "/api/comments": api.listComments, "/api/products": api.products,
  "/api/people": api.people, "/api/chat-names": api.chatNames,
};
const FORMS: Record<string, (c: Context, form: Form) => Promise<Response>> = {
  "/accedi": auth.login, "/registrati": auth.signup, "/password-dimenticata": auth.forgot, "/reimposta": auth.reset,
  "/conferma": auth.confirm, "/sicurezza/accesso": auth.alertAnswer, "/esci": auth.logout,
  "/account/sessioni": account.closeOthers, "/admin/ordini": account.decideOrder, "/admin/spot": account.decideSpot, "/admin/segnalazioni": account.decideReport,
};
const POSTS: Record<string, (c: Context) => Promise<Response>> = {
  "/api/comments": api.addComment, "/api/uploads": api.upload, "/api/orders": api.createOrder,
};

const find = <T>(routes: Record<string, T>, path: string): T | undefined => Object.hasOwn(routes, path) ? routes[path] : undefined;

async function route(c: Context): Promise<Response> {
  const { pathname: path } = c.url;
  const method = c.request.method;
  const tableName = /^\/api\/db\/([a-z_]+)$/.exec(path)?.[1];
  const fileId = /^\/api\/uploads\/([0-9a-f-]{36})$/.exec(path)?.[1];

  if (method === "GET" || method === "HEAD") {
    const handler = find(PAGES, path);
    if (handler) return handler(c);
    if (fileId) return api.download(c, fileId);
    if (tableName) return api.table(c, tableName);
    if (path === "/") return redirect("/account"); // solo finché in public/ non c'è l'app
    throw new HttpError(404, "Pagina non trovata.");
  }

  assertSameOrigin(c.request, c.config.origin);
  // Chi non è admin riceve 404 prima ancora che si guardi il modulo.
  if (path.startsWith("/admin")) await c.requireAdmin();
  const form = method === "POST" ? find(FORMS, path) : undefined;
  if (form) {
    const data = await readForm(c.request);
    await c.checkCsrf(data.get("csrf"));
    return form(c, data);
  }
  await c.checkCsrf(c.request.headers.get("X-CSRF-Token"));
  const post = method === "POST" ? find(POSTS, path) : undefined;
  if (post) return post(c);
  if (tableName) return api.table(c, tableName);
  throw new HttpError(404, "Pagina non trovata.");
}

function finish(response: Response, cookies: string[], request: Request, config?: Config): Response {
  const out = new Response(response.body, response);
  for (const [name, value] of Object.entries(DYNAMIC_HEADERS)) out.headers.set(name, value);
  for (const value of cookies) out.headers.append("Set-Cookie", value);
  // CORS: un solo dominio, scritto per intero. Per gli altri nessuna intestazione,
  // e il browser impedisce alla loro pagina di leggere la risposta.
  out.headers.append("Vary", "Origin");
  if (config && request.headers.get("Origin") === config.origin) {
    out.headers.set("Access-Control-Allow-Origin", config.origin);
    out.headers.set("Access-Control-Allow-Credentials", "true");
  }
  return out;
}

const fail = (request: Request, status: number, message: string): Response =>
  new URL(request.url).pathname.startsWith("/api/") ? json({ error: message }, status)
    : page(status === 404 ? "Pagina non trovata" : "Qualcosa non va", html`<p class="error">${message}</p><p><a href="/accedi">Torna all'accesso</a></p>`, status);

let ready: Promise<{ config: Config; vault: Vault }> | undefined;
let readyFor: Env | undefined;
function setup(env: Env): Promise<{ config: Config; vault: Vault }> {
  if (!ready || readyFor !== env) {
    readyFor = env;
    ready = (async () => { const config = loadConfig(env); return { config, vault: await Vault.open(config.sessionKey) }; })();
  }
  return ready;
}

export default {
  async fetch(request: Request, env: Env, ctx: { waitUntil(work: Promise<unknown>): void }): Promise<Response> {
    let c: Context | undefined;
    try {
      const { config, vault } = await setup(env);
      const url = new URL(request.url);
      if (config.production && url.protocol === "http:") {
        return finish(new Response(null, { status: 308, headers: { Location: `${config.origin}${url.pathname}${url.search}` } }), [], request);
      }
      if (request.method === "OPTIONS") {
        const allowed = request.headers.get("Origin") === config.origin;
        return finish(new Response(null, { status: allowed ? 204 : 403, headers: allowed
          ? { "Access-Control-Allow-Methods": "GET, POST, PATCH, DELETE", "Access-Control-Allow-Headers": "Content-Type, X-CSRF-Token, Prefer, Range", "Access-Control-Max-Age": "600" } : {} }), [], request, config);
      }
      c = new Context(request, config, vault, (work) => ctx.waitUntil(work.catch((e: unknown) => console.error("lavoro differito:", String(e)))));
      return finish(await route(c), c.cookies, request, config);
    } catch (error) {
      if (error instanceof HttpError) return finish(fail(request, error.status, error.message), c?.cookies ?? [], request);
      // Il dettaglio va nei log con un codice; all'utente solo il codice.
      const id = crypto.randomUUID().slice(0, 8);
      console.error(`errore ${id}:`, error instanceof ConfigError ? `configurazione: ${error.message}` : String(error));
      // I nomi delle variabili sono già pubblici nel repository. Si dice solo quali
      // mancano; gli altri problemi di configurazione restano nei log.
      const missing = error instanceof ConfigError ? [...error.message.matchAll(/([A-Z_]+) mancante/g)].map((m) => m[1]).join(", ") : "";
      return finish(fail(request, error instanceof ConfigError ? 503 : 500,
        missing ? `Il sito non è ancora configurato. Manca: ${missing}.` : `Errore temporaneo. Codice: ${id}`), [], request);
    }
  },

  async scheduled(_event: unknown, env: Env): Promise<void> {
    const { config } = await setup(env);
    await new Supabase(config).rpc("gw_maintenance", {});
  },
};
