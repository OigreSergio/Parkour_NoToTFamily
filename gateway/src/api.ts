/** API JSON per l'app. Stesso dominio, stesso cookie, token CSRF in `X-CSRF-Token`. */
import { type Context } from "./app.ts";
import { MAX_UPLOAD, cleanImage } from "./images.ts";
import { HttpError, json, readBody, readJson, uuid } from "./security.ts";

export async function sessionInfo(c: Context): Promise<Response> {
  const s = await c.session();
  return json({ user: s ? { id: s.user_id, name: s.name, role: s.role, email: s.email } : null, csrf: await c.csrf() });
}

export async function listComments(c: Context): Promise<Response> {
  const viewer = await c.requireSession();
  return json(await c.db.rpc("gw_comments", { p_spot: uuid(c.url.searchParams.get("spot")), p_viewer: viewer.user_id }));
}

/** Funzioni del database chiamate come l'utente: decidono loro che cosa può vedere. */
async function asUser(c: Context, name: "chat_peer_names" | "find_people", args: Record<string, string>): Promise<Response> {
  const session = await c.requireSession();
  await c.limit(name, session.user_id, 60, 60);
  const res = await c.db.rest(`rpc/${name}`, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(args) }, await c.accessToken(session));
  if (!res.ok) throw new Error(`${name}: ${res.status}`);
  return json(await res.json());
}
export const chatNames = (c: Context): Promise<Response> => asUser(c, "chat_peer_names", {});
export const people = (c: Context): Promise<Response> => asUser(c, "find_people", { q: (c.url.searchParams.get("q") ?? "").slice(0, 30) });

export async function addComment(c: Context): Promise<Response> {
  const session = await c.requireSession();
  await c.limit("comment", session.user_id, 10, 300);
  const input = await readJson(c.request, ["spot_id", "body"]);
  const body = typeof input.body === "string" ? input.body.trim() : "";
  if (!body || body.length > 1000) throw new HttpError(400, "Il commento deve avere da 1 a 1000 caratteri.");
  // Caratteri invisibili di controllo e di inversione: servono solo a ingannare chi legge.
  if (/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u202a-\u202e\u2066-\u2069]/.test(body)) throw new HttpError(400, "Il commento contiene caratteri non ammessi.");
  const res = await c.db.rest("comments", {
    method: "POST", headers: { "Content-Type": "application/json", Prefer: "return=minimal" },
    body: JSON.stringify({ spot_id: uuid(input.spot_id), user_id: session.user_id, body }),
  }, await c.accessToken(session));
  if (res.status === 403) throw new HttpError(403, "Non puoi commentare con questo account.");
  if (!res.ok) throw new HttpError(res.status === 409 ? 404 : 400, "Commento non salvato.");
  return json({ ok: true }, 201);
}

export async function upload(c: Context): Promise<Response> {
  const session = await c.requireSession();
  await c.limit("upload", session.user_id, 20, 3600);
  const image = cleanImage(await readBody(c.request, MAX_UPLOAD));
  const id = await c.db.rpc<string | null>("gw_upload_create", { p_user: session.user_id, p_mime: image.mime, p_bytes: image.data.length });
  if (!id) throw new HttpError(409, "Hai raggiunto il massimo di 50 foto.");
  // Il nome sul server è l'identificativo: quello del file originale non arriva da nessuna parte.
  const res = await c.db.file(`${session.user_id}/${id}`, { method: "POST", headers: { "Content-Type": image.mime }, body: image.data });
  if (!res.ok) {
    await c.db.rpc("gw_upload_delete", { p_id: id });
    throw new Error(`storage: ${res.status}`);
  }
  return json({ id }, 201);
}

export async function download(c: Context, id: string): Promise<Response> {
  const session = await c.requireSession();
  // Con il token dell'utente: se le RLS non gli mostrano la riga, per lui il file non esiste.
  const row = await c.db.rest(`user_uploads?select=owner_id,mime&id=eq.${uuid(id)}`, {}, await c.accessToken(session));
  const [found] = row.ok ? await row.json() as { owner_id: string; mime: string }[] : [];
  if (!found) throw new HttpError(404, "File non trovato.");
  const file = await c.db.file(`${found.owner_id}/${id}`);
  if (!file.ok) throw new HttpError(404, "File non trovato.");
  return new Response(file.body, { headers: { "Content-Type": found.mime, "Content-Disposition": `inline; filename="foto-${id}"` } });
}

export async function products(c: Context): Promise<Response> {
  const res = await c.db.rest("shop_products?select=id,name,price_cents,currency&order=id", {}, null);
  return json(res.ok ? await res.json() : []);
}

export async function createOrder(c: Context): Promise<Response> {
  const session = await c.requireSession();
  await c.limit("order", session.user_id, 10, 3600);
  // Solo il prodotto. Se la richiesta contiene un prezzo, `readJson` la rifiuta.
  const { product_id: product } = await readJson(c.request, ["product_id"]);
  if (typeof product !== "string") throw new HttpError(400, "Prodotto non valido.");
  const order = await c.db.rpc("gw_order_create", { p_user: session.user_id, p_product: product });
  if (!order) throw new HttpError(404, "Prodotto non disponibile.");
  return json(order, 201);
}

/**
 * Passaggio verso le tabelle, con il token dell'utente al posto del cookie.
 * Fuori da questo elenco non passa niente; su ciò che passa decidono le RLS.
 */
const TABLES: Record<string, readonly string[]> = {
  spots: ["GET", "POST"], spot_photos: ["GET"], videos: ["GET"], fountains: ["GET"],
  profiles: ["GET", "PATCH"], ratings: ["GET", "POST", "PATCH", "DELETE"], video_progress: ["GET", "POST", "PATCH"],
  safety_acknowledgements: ["GET", "POST", "PATCH"], spot_contributions: ["GET", "POST"], reports: ["POST"],
  chats: ["GET", "POST"], chat_members: ["GET", "POST", "PATCH", "DELETE"], messages: ["GET", "POST", "DELETE"],
  blocked_users: ["GET", "POST", "DELETE"], moderation_notices: ["GET", "PATCH"], shop_orders: ["GET"], user_uploads: ["GET"],
};
/** Gli unici codici che l'app traduce in un messaggio: limite di frequenza, permesso negato, riga già presente, valore non valido. */
const KNOWN_CODES = new Set(["53400", "42501", "23505", "23514"]);

export async function table(c: Context, name: string): Promise<Response> {
  const method = c.request.method;
  if (!Object.hasOwn(TABLES, name) || !TABLES[name]!.includes(method)) throw new HttpError(404, "Non trovato.");
  const session = await c.requireSession();
  await c.limit("db", session.user_id, 300, 60);
  // Una modifica senza filtro toccherebbe tutte le righe visibili: dev'essere per forza una svista o un abuso.
  if ((method === "PATCH" || method === "DELETE") && ![...c.url.searchParams.values()].some((v) => /^(eq|in)\./.test(v))) {
    throw new HttpError(400, "Manca il filtro.");
  }
  const headers = new Headers();
  for (const h of ["Content-Type", "Prefer", "Range", "Range-Unit", "Accept"]) {
    const value = c.request.headers.get(h);
    if (value) headers.set(h, value);
  }
  const res = await c.db.rest(`${name}${c.url.search}`, {
    method, headers, ...(method === "POST" || method === "PATCH" ? { body: await readBody(c.request, 64 * 1024) } : {}),
  }, await c.accessToken(session));
  // Gli errori di PostgREST nominano colonne e vincoli: restano nei log.
  if (!res.ok) {
    const { code = "" } = await res.json().catch(() => ({})) as { code?: string };
    console.warn(`tabella ${name} ${method}: ${res.status} ${code}`);
    const status = res.status === 401 || res.status === 403 ? 403 : res.status >= 500 ? 502 : 400;
    return json({ message: "Richiesta non accettata.", ...(KNOWN_CODES.has(code) ? { code } : {}) }, status);
  }
  const out = new Headers({ "Content-Type": "application/json; charset=utf-8" });
  const range = res.headers.get("Content-Range");
  if (range) out.set("Content-Range", range);
  return new Response(res.status === 204 ? null : res.body, { status: res.status, headers: out });
}
