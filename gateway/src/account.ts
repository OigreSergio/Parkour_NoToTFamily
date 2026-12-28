/** Le pagine di chi ha fatto accesso e l'area admin. */
import { type Context } from "./app.ts";
import { formatDate, formatMoney, html, page, type Markup } from "./html.ts";
import { HttpError, redirect, uuid } from "./security.ts";

const KINDS: Record<string, string> = {
  accesso: "Accesso", accesso_nuovo_dispositivo: "Accesso da un dispositivo nuovo",
  accesso_fallito_5: "5 password sbagliate", avviso_ero_io: "Hai risposto: ero io", avviso_non_ero_io: "Hai risposto: non ero io",
  password_cambiata: "Password cambiata", sessioni_chiuse: "Altri dispositivi scollegati",
  ordine_paid: "Ordine confermato", ordine_cancelled: "Ordine annullato",
};
const csrfField = (value: string): Markup => html`<input type="hidden" name="csrf" value="${value}">`;

export async function accountPage(c: Context): Promise<Response> {
  const session = await c.session();
  if (!session) return redirect("/accedi");
  const [mine, access, csrf] = await Promise.all([
    c.db.rpc<{ sessions: { ua: string; created_at: string; last_seen: string }[]; events: { kind: string; detail: string; at: string }[] }>("gw_my_activity", { p_user: session.user_id }),
    c.accessToken(session), c.csrf(),
  ]);
  // I commenti agli spot sono pubblici: qui servono solo i propri.
  const res = await c.db.rest(`comments?select=body,created_at&user_id=eq.${session.user_id}&order=created_at.desc&limit=30`, {}, access);
  const comments = res.ok ? await res.json() as { body: string; created_at: string }[] : [];

  return page("Il tuo account", html`<p>Ciao <strong>${session.name}</strong> · ${session.email}</p>
<div class="row"><a class="button" href="/">Apri la mappa</a><form method="post" action="/esci">${csrfField(csrf)}<button class="plain">Esci</button></form>
<form method="post" action="/account/sessioni">${csrfField(csrf)}<button class="danger">Scollega gli altri dispositivi</button></form>
${session.role === "admin" ? html`<a class="button" href="/admin">Area admin</a>` : null}</div>
<h2>Dispositivi collegati</h2><div class="scroll"><table><tr><th>Browser</th><th>Dal</th><th>Ultimo uso</th></tr>
${mine.sessions.map((s) => html`<tr><td>${s.ua || "non dichiarato"}</td><td>${formatDate(s.created_at)}</td><td>${formatDate(s.last_seen)}</td></tr>`)}</table></div>
<h2>I tuoi commenti</h2>${comments.length ? comments.map((m) => html`<p>${m.body}<br><span class="hint">${formatDate(m.created_at)}</span></p>`) : html`<p class="hint">Nessun commento.</p>`}
<h2>Attività recente</h2><div class="scroll"><table>${mine.events.map((e) => html`<tr><td>${KINDS[e.kind] ?? e.kind}</td><td>${formatDate(e.at)}</td></tr>`)}</table></div>`, 200, true);
}

export async function closeOthers(c: Context): Promise<Response> {
  const session = await c.requireSession();
  await c.db.rpc("gw_sessions_revoke_user", { p_user: session.user_id, p_except: session.idHash });
  await c.db.rpc("gw_event", { p_user: session.user_id, p_kind: "sessioni_chiuse" });
  return redirect("/account");
}

export async function adminPage(c: Context): Promise<Response> {
  const admin = await c.requireAdmin();
  const csrf = await c.csrf();
  const data = await c.db.rpc<{
    orders: { id: string; product_id: string; amount_cents: number; currency: string; status: string; created_at: string; customer: string }[];
    events: { kind: string; at: string; who: string }[];
  }>("gw_admin_overview", { p_admin: admin.user_id });
  const queue = await c.db.rpc<{
    spots: { id: string; name: string; lat: number; lng: number; description: string; author: string | null }[];
    reports: { id: string; reason: string; created_at: string; target: string; content: string }[];
  }>("gw_admin_queue", { p_admin: admin.user_id });
  const states: Record<string, string> = { pending: "In attesa", paid: "Pagato", cancelled: "Annullato" };
  return page("Area admin", html`<p><a href="/account">Torna al tuo account</a></p>
<h2>Spot da approvare</h2>${queue.spots.length ? queue.spots.map((s) => html`<form method="post" action="/admin/spot">${csrfField(csrf)}<input type="hidden" name="id" value="${s.id}">
<p><strong>${s.name}</strong> · ${s.author ?? "autore cancellato"} · <a href="https://www.openstreetmap.org/?mlat=${s.lat}&mlon=${s.lng}#map=18/${s.lat}/${s.lng}" rel="noreferrer">${s.lat}, ${s.lng}</a><br>${s.description || "Nessuna descrizione."}</p>
<label for="r-${s.id}">Motivo, se rifiuti</label><input id="r-${s.id}" name="reason" maxlength="300">
<button name="s" value="ok">Approva</button> <button class="danger" name="s" value="no">Rifiuta</button></form>`) : html`<p class="hint">Nessuno spot in attesa.</p>`}
<h2>Segnalazioni</h2>${queue.reports.length ? html`<div class="scroll"><table><tr><th>Cosa</th><th>Contenuto</th><th>Motivo</th><th></th></tr>${queue.reports.map((r) => html`<tr><td>${r.target}</td><td>${r.content}</td><td>${r.reason}</td>
<td><form method="post" action="/admin/segnalazioni">${csrfField(csrf)}<input type="hidden" name="id" value="${r.id}"><button name="s" value="ok">Accolta</button><button class="plain" name="s" value="no">Respinta</button></form></td></tr>`)}</table></div>` : html`<p class="hint">Nessuna segnalazione aperta.</p>`}
<h2>Ordini</h2>${data.orders.length ? html`<div class="scroll"><table><tr><th>Cliente</th><th>Prodotto</th><th>Importo</th><th>Stato</th><th></th></tr>
${data.orders.map((o) => html`<tr><td>${o.customer}</td><td>${o.product_id}</td><td>${formatMoney(o.amount_cents, o.currency)}</td><td>${states[o.status] ?? o.status}</td><td>${o.status === "pending"
    ? html`<form method="post" action="/admin/ordini">${csrfField(csrf)}<input type="hidden" name="id" value="${o.id}"><button name="s" value="paid">Pagato</button><button class="plain" name="s" value="cancelled">Annulla</button></form>` : null}</td></tr>`)}</table></div>` : html`<p class="hint">Nessun ordine.</p>`}
<h2>Eventi di sicurezza</h2>${data.events.length ? html`<div class="scroll"><table>${data.events.map((e) => html`<tr><td>${e.kind.replaceAll("_", " ")}</td><td>${e.who}</td><td>${formatDate(e.at)}</td></tr>`)}</table></div>` : html`<p class="hint">Nessun evento.</p>`}`, 200, true);
}

export async function decideOrder(c: Context, form: Map<string, string>): Promise<Response> {
  const admin = await c.requireAdmin();
  const status = form.get("s");
  if (status !== "paid" && status !== "cancelled") throw new HttpError(400, "Stato non valido.");
  await c.db.rpc("gw_order_decide", { p_admin: admin.user_id, p_order: uuid(form.get("id")), p_status: status });
  return redirect("/admin");
}

export async function decideSpot(c: Context, form: Map<string, string>): Promise<Response> {
  const admin = await c.requireAdmin();
  const approve = form.get("s") === "ok", reason = (form.get("reason") ?? "").trim().slice(0, 300);
  if (!approve && !reason) throw new HttpError(400, "Per rifiutare uno spot serve un motivo: lo leggerà chi l'ha proposto.");
  await c.db.rpc("gw_admin_spot", { p_admin: admin.user_id, p_spot: uuid(form.get("id")), p_approve: approve, p_reason: approve ? null : reason });
  return redirect("/admin");
}

export async function decideReport(c: Context, form: Map<string, string>): Promise<Response> {
  const admin = await c.requireAdmin();
  await c.db.rpc("gw_admin_report", { p_admin: admin.user_id, p_report: uuid(form.get("id")), p_accept: form.get("s") === "ok" });
  return redirect("/admin");
}
