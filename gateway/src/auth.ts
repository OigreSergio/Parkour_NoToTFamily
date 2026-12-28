/** Accesso, registrazione, password e avvisi di sicurezza. */
import { type Context } from "./app.ts";
import { isToken, randomToken, sha256 } from "./crypto.ts";
import { formatDate, html, page, type Markup } from "./html.ts";
import { type Line, mails, sendMail } from "./mail.ts";
import { HttpError, email, redirect } from "./security.ts";
import type { Tokens } from "./supabase.ts";

const RESET_TTL = 30 * 60;
const CONFIRM_TTL = 24 * 3600;
const WRONG = "Email o password non corrette. Dopo 5 errori avvisiamo il titolare dell'account via email.";
const BLOCKED = "Troppi tentativi. Se l'account è tuo, controlla la posta: trovi come sbloccarlo e come cambiare la password. Altrimenti riprova fra 15 minuti.";

type Form = Map<string, string>;
const error = (message: string | undefined): Markup | undefined => message ? html`<p class="error" role="alert">${message}</p>` : undefined;
const token = (value: string): Markup => html`<input type="hidden" name="csrf" value="${value}">`;

/** Toglie dai tempi di risposta l'informazione "questa email esiste". */
async function steady<T>(work: Promise<T>, ms: number): Promise<T> {
  const [result] = await Promise.allSettled([work, new Promise((done) => setTimeout(done, ms))]);
  if (result.status === "rejected") throw result.reason;
  return result.value;
}

const mailTo = (c: Context, to: string, [subject, lines]: [string, Line[]]): void =>
  c.defer(sendMail(c.config, to, subject, lines));

async function oneTimeToken(c: Context, user: string, purpose: "reset" | "confirm"): Promise<string> {
  const value = randomToken();
  await c.db.rpc("gw_token_create", {
    p_token_hash: await sha256(value), p_user: user, p_purpose: purpose, p_ttl: purpose === "reset" ? RESET_TTL : CONFIRM_TTL,
  });
  return value;
}

export async function passwordProblem(c: Context, password: string, address: string): Promise<string | undefined> {
  if ([...password].length < 12) return "La password deve avere almeno 12 caratteri.";
  // bcrypt ignora tutto dopo 72 byte: accettarne di più darebbe una sicurezza finta.
  if (new TextEncoder().encode(password).length > 72) return "La password è troppo lunga: massimo 72 caratteri.";
  if (address && password.toLowerCase().includes(address.split("@")[0]!) && address.split("@")[0]!.length > 3) {
    return "La password non deve contenere la tua email.";
  }
  if (new Set(password).size < 5) return "La password è troppo semplice.";
  if (!c.config.breachUrl) return undefined;
  // Elenco delle password già rubate. Escono solo 5 caratteri dell'impronta:
  // il servizio non può sapere quale password si sta controllando.
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-1", new TextEncoder().encode(password)));
  const hex = [...digest].map((b) => b.toString(16).padStart(2, "0")).join("").toUpperCase();
  try {
    const res = await fetch(c.config.breachUrl + hex.slice(0, 5), { headers: { "Add-Padding": "true" }, signal: AbortSignal.timeout(2000) });
    if (res.ok && (await res.text()).split("\n").some((l) => l.startsWith(`${hex.slice(5)}:`) && !l.trim().endsWith(":0"))) {
      return "Questa password compare in archivi di password rubate. Scegline un'altra.";
    }
  } catch { /* Servizio irraggiungibile: gli altri controlli restano, l'iscrizione non si blocca. */ }
  return undefined;
}

// --- Accesso ---------------------------------------------------------------

const NOTES: Record<string, string> = {
  uscito: "Sei uscito.",
  password: "Password cambiata. Ora puoi accedere.",
  confermata: "Email confermata. Accedi per aprire l'app.",
};

export async function loginPage(c: Context, problem?: string, status = 200, address = ""): Promise<Response> {
  if (!problem && await c.session()) return redirect("/");
  const note = NOTES[c.url.searchParams.get("m") ?? ""];
  return page("Accedi", html`${error(problem)}${note && !problem ? html`<p class="done" role="status">${note}</p>` : null}
<form method="post" action="/accedi">${token(await c.csrf())}
<label for="email">Email</label><input id="email" name="email" type="email" autocomplete="username" required maxlength="254" value="${address}">
<label for="password">Password</label><input id="password" name="password" type="password" autocomplete="current-password" required maxlength="200">
<button>Accedi</button></form>
<p><a href="/password-dimenticata">Password dimenticata?</a></p><p>Non hai un account? <a href="/registrati">Registrati</a></p>`, status);
}

export async function login(c: Context, form: Form): Promise<Response> {
  const address = email(form.get("email"));
  const password = form.get("password") ?? "";
  await c.limit("login-ip", await c.ipHash(), 30, 300);
  const [ip, device] = [await c.ipHash(), await c.deviceHash()];
  const gate = await c.db.rpc<{ allowed: boolean; attempt?: number }>("gw_login_begin", {
    p_email: address, p_email_hash: await c.vault.tag("email", address), p_ip: ip, p_device: device,
  });
  if (!gate.allowed) return loginPage(c, BLOCKED, 429, address);

  const result = await steady(c.db.signIn(address, password, c.ip), c.config.production ? 600 : 0);

  if (result === "wrong") {
    const alert = randomToken();
    const failed = await c.db.rpc<{ alert: boolean; user_id?: string }>("gw_login_failed", {
      p_attempt: gate.attempt, p_token_hash: await sha256(alert),
    });
    if (failed.alert && failed.user_id) await sendAlert(c, "failed_logins", failed.user_id, address, alert);
    return loginPage(c, WRONG, 401, address);
  }
  if (result === "unconfirmed") {
    // La password era giusta, quindi dirlo non rivela niente a un estraneo.
    const user = await c.db.rpc<{ id: string } | null>("gw_user_by_email", { p_email: address });
    if (user) {
      await c.limit("confirm-mail", address, 3, 3600);
      mailTo(c, address, mails.confirm(c.config, await oneTimeToken(c, user.id, "confirm")));
    }
    return loginPage(c, "Prima devi confermare l'email: ti abbiamo appena mandato un nuovo link.", 403, address);
  }

  return await openSession(c, gate.attempt, result, address) ? redirect("/") : loginPage(c, WRONG, 401, address);
}

async function openSession(c: Context, attempt: number | undefined, result: Tokens, address: string): Promise<boolean> {
  const [ip, device] = [await c.ipHash(), await c.deviceHash()];
  // Identificativo sempre nuovo: uno piantato in anticipo nel browser non diventa mai valido.
  const id = randomToken(), idHash = await sha256(id), alert = randomToken();
  const opened = await c.db.rpc<{ ok: boolean; notify?: boolean }>("gw_login_ok", {
    p_attempt: attempt, p_user: result.userId, p_id_hash: idHash, ...await c.sealed(result, idHash),
    p_ip: ip, p_device: device, p_ua: c.userAgent, p_alert_hash: await sha256(alert),
  });
  if (!opened.ok) return false;
  if (opened.notify) await sendAlert(c, "new_device", result.userId, address, alert);
  c.setSession(id);
  return true;
}

/**
 * Dal link nell'email dritti nell'app. Passa dagli stessi controlli di un
 * accesso normale (blocchi, sospensioni); se qualcosa non va, la password o la
 * conferma restano valide e si entra dalla pagina di accesso.
 */
async function enter(c: Context, user: string, otherwise: string, tokens: (address: string) => Promise<Tokens | string>): Promise<Response> {
  try {
    const owner = await c.db.rpc<{ email: string } | null>("gw_user_by_id", { p_user: user });
    if (owner) {
      const gate = await c.db.rpc<{ allowed: boolean; attempt?: number }>("gw_login_begin", {
        p_email: owner.email, p_email_hash: await c.vault.tag("email", owner.email), p_ip: await c.ipHash(), p_device: await c.deviceHash(),
      });
      const result = gate.allowed ? await tokens(owner.email) : "";
      if (typeof result !== "string" && await openSession(c, gate.attempt, result, owner.email)) return redirect("/");
    }
  } catch (failure) {
    console.error("ingresso dal link:", String(failure));
  }
  return redirect(otherwise);
}

async function sendAlert(c: Context, kind: "failed_logins" | "new_device", user: string, to: string, alert: string): Promise<void> {
  const cf = (c.request as Request & { cf?: { city?: string; country?: string } }).cf;
  const place = [cf?.city, cf?.country].filter(Boolean).join(", ") || "luogo non disponibile";
  // Il browser lo dichiara chi si collega: solo caratteri innocui, niente indirizzi web.
  const agent = c.userAgent.replace(/[^A-Za-z0-9 .;()_-]/g, " ").slice(0, 120);
  const where = `Quando: ${formatDate(new Date().toISOString())} (ora italiana)\nDa dove, circa: ${place}\nBrowser: ${agent || "non dichiarato"}`;
  mailTo(c, to, mails.alert(c.config, kind, alert, await oneTimeToken(c, user, "reset"), where));
}

export async function logout(c: Context): Promise<Response> {
  const session = await c.session();
  if (session) await c.db.rpc("gw_session_revoke", { p_id_hash: session.idHash });
  c.clearSession();
  return redirect("/accedi?m=uscito");
}

// --- Registrazione ---------------------------------------------------------

export async function signupPage(c: Context, problem?: string, status = 200, values: Form = new Map()): Promise<Response> {
  return page("Registrati", html`${error(problem)}<form method="post" action="/registrati">${token(await c.csrf())}
<label for="name">Nome pubblico</label><input id="name" name="name" autocomplete="nickname" required minlength="3" maxlength="30" value="${values.get("name")}">
<label for="email">Email</label><input id="email" name="email" type="email" autocomplete="username" required maxlength="254" value="${values.get("email")}">
<label for="password">Password</label><input id="password" name="password" type="password" autocomplete="new-password" required minlength="12" maxlength="200">
<p class="hint">Almeno 12 caratteri. Una frase che ricordi va benissimo.</p>
<label for="birth">Data di nascita</label><input id="birth" name="birth" type="date" autocomplete="bday" required value="${values.get("birth")}">
<p class="hint">Serve solo a controllare che tu abbia almeno 16 anni: non la conserviamo.</p>
<label class="check"><input name="terms" type="checkbox" value="${TERMS_VERSION}" required> Ho letto e accetto i <a href="/legale/termini">Termini di servizio</a>. So che PkFAMILY è solo uno strumento informativo e che il parkour comporta <a href="/legale/sicurezza">rischi anche gravi</a>.</label>
<p class="hint">Leggi come trattiamo i dati nell'<a href="/legale/privacy">informativa privacy</a>.</p><button>Crea account</button></form>
<p>Hai già un account? <a href="/accedi">Accedi</a></p>`, status);
}

/** Versione dei Termini in vigore: la stessa di `termini.md`, dell'app e di 0017_avvisi.sql. */
const TERMS_VERSION = "3";

/** Età minima scelta dal titolare (la legge italiana ne chiede 14 per il consenso ai dati). La data si usa qui e si butta: resta solo quando è stata confermata. */
export function ageProblem(value: string | undefined, today = new Date()): string | undefined {
  const [, y, m, d] = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value ?? "")?.map(Number) ?? [];
  const birth = y && m && d ? new Date(Date.UTC(y, m - 1, d)) : undefined;
  if (!birth || birth.getUTCMonth() + 1 !== m || birth > today || today.getUTCFullYear() - y! > 120) return "La data di nascita non è valida.";
  const sixteen = new Date(Date.UTC(y! + 16, m! - 1, d));
  return sixteen > today ? "Per aprire un account servono almeno 16 anni." : undefined;
}

export async function signup(c: Context, form: Form): Promise<Response> {
  await c.limit("signup-ip", await c.ipHash(), 10, 3600);
  const address = email(form.get("email")), password = form.get("password") ?? "";
  const name = (form.get("name") ?? "").normalize("NFKC").trim();
  if (!/^[\p{L}\p{N}][\p{L}\p{N} ._-]{1,28}[\p{L}\p{N}]$/u.test(name)) {
    return signupPage(c, "Il nome deve avere da 3 a 30 caratteri: lettere, numeri, spazi, punti e trattini.", 400, form);
  }
  const problem = (form.get("terms") === TERMS_VERSION ? undefined : "Per creare un account devi accettare i Termini di servizio.") ?? ageProblem(form.get("birth")) ?? await passwordProblem(c, password, address);
  if (problem) return signupPage(c, problem, 400, form);

  const created = await steady(c.db.createUser(address, password, name), c.config.production ? 900 : 0);
  if (created === "weak") return signupPage(c, "La password è troppo semplice.", 400, form);
  if (created === "exists") {
    // Stessa pagina di chi si iscrive davvero: chi prova indirizzi altrui non impara niente.
    if (await c.db.rpc<boolean>("gw_rate_hit", { p_key: `exists:${await c.vault.tag("rate", address)}`, p_max: 2, p_window: 86400 })) {
      mailTo(c, address, mails.exists(c.config));
    }
  } else {
    await c.db.rpc("gw_age_confirmed", { p_user: created });
    await c.db.rpc("gw_terms_accepted", { p_user: created, p_version: TERMS_VERSION });
    mailTo(c, address, mails.confirm(c.config, await oneTimeToken(c, created, "confirm")));
  }
  return page("Controlla la posta", html`<p>Se l'indirizzo è corretto, fra poco ricevi un'email con il link per entrare.</p><p class="hint">Non la trovi? Guarda nello spam e segnala «Non è spam».</p>`);
}

// I link nelle email aprono una pagina con un pulsante e non agiscono da soli:
// i filtri antispam li visitano in automatico, e risponderebbero al posto tuo.

const expired = (): Response => page("Link non valido", html`<p>È scaduto, è già stato usato, oppure ne hai chiesto uno più recente: funziona solo l'ultimo.</p>
<p>Se avevi già confermato, ti basta accedere. Se manca la conferma, accedendo ricevi un link nuovo.</p>
<div class="row"><a class="button" href="/accedi">Accedi</a></div><p><a href="/password-dimenticata">Non ricordo la password</a></p>`, 410);

async function linkToken(value: string | null | undefined): Promise<string | null> {
  return isToken(value) ? sha256(value) : null;
}

export async function confirmPage(c: Context): Promise<Response> {
  const value = c.url.searchParams.get("t"), hash = await linkToken(value);
  if (!hash || !await c.db.rpc<boolean>("gw_token_valid", { p_token_hash: hash, p_purpose: "confirm" })) return expired();
  return page("Conferma la tua email", html`<form method="post" action="/conferma">${token(await c.csrf())}
<input type="hidden" name="t" value="${value}"><button>Conferma ed entra nell'app</button></form>`);
}

export async function confirm(c: Context, form: Form): Promise<Response> {
  const hash = await linkToken(form.get("t"));
  const user = hash && await c.db.rpc<string | null>("gw_token_claim", { p_token_hash: hash, p_purpose: "confirm" });
  if (!user) return expired();
  await c.db.updateUser(user, { email_confirm: true });
  return enter(c, user, "/accedi?m=confermata", (address) => c.db.signInConfirmed(address));
}

// --- Password dimenticata --------------------------------------------------

export async function forgotPage(c: Context): Promise<Response> {
  return page("Password dimenticata", html`<p>Scrivi la tua email: se esiste un account, ti mandiamo un link per scegliere una nuova password.</p>
<form method="post" action="/password-dimenticata">${token(await c.csrf())}
<label for="email">Email</label><input id="email" name="email" type="email" autocomplete="username" required maxlength="254"><button>Mandami il link</button></form>`);
}

export async function forgot(c: Context, form: Form): Promise<Response> {
  const address = email(form.get("email"));
  await c.limit("forgot-ip", await c.ipHash(), 10, 3600);
  await steady((async () => {
    if (!await c.db.rpc<boolean>("gw_rate_hit", { p_key: `forgot:${await c.vault.tag("rate", address)}`, p_max: 3, p_window: 3600 })) { console.warn("posta: limite di 3 richieste all'ora raggiunto, non spedita"); return; }
    const user = await c.db.rpc<{ id: string } | null>("gw_user_by_email", { p_email: address });
    if (user) mailTo(c, address, mails.reset(c.config, await oneTimeToken(c, user.id, "reset")));
    else console.warn("posta: nessun account con l'indirizzo richiesto, non spedita");
  })(), c.config.production ? 600 : 0);
  return page("Controlla la posta", html`<p>Se esiste un account con questo indirizzo, fra poco ricevi il link. Vale 30 minuti e una volta sola.</p><p class="hint">Funziona solo l'ultimo link chiesto, e se ne possono chiedere 3 all'ora. Guarda anche nello spam.</p>`);
}

export async function resetPage(c: Context, problem?: string, value = c.url.searchParams.get("t")): Promise<Response> {
  const hash = await linkToken(value);
  if (!hash || !await c.db.rpc<boolean>("gw_token_valid", { p_token_hash: hash, p_purpose: "reset" })) return expired();
  return page("Scegli una nuova password", html`${error(problem)}<form method="post" action="/reimposta">${token(await c.csrf())}
<input type="hidden" name="t" value="${value}">
<label for="password">Nuova password</label><input id="password" name="password" type="password" autocomplete="new-password" required minlength="12" maxlength="200">
<p class="hint">Almeno 12 caratteri. Verrai scollegato da tutti gli altri dispositivi.</p><button>Cambia password ed entra</button></form>`, problem ? 400 : 200);
}

export async function reset(c: Context, form: Form): Promise<Response> {
  await c.limit("reset-ip", await c.ipHash(), 20, 3600);
  const value = form.get("t") ?? "", password = form.get("password") ?? "";
  const hash = await linkToken(value);
  if (!hash) return expired();
  const problem = await passwordProblem(c, password, "");
  if (problem) return resetPage(c, problem, value);

  const user = await c.db.rpc<string | null>("gw_token_claim", { p_token_hash: hash, p_purpose: "reset" });
  if (!user) return expired();
  let changed: boolean;
  try {
    // Chi apre il link ha la casella: l'email è anche confermata.
    changed = await c.db.updateUser(user, { password, email_confirm: true });
  } catch (failure) {
    await c.db.rpc("gw_token_release", { p_token_hash: hash });
    throw failure;
  }
  if (!changed) {
    await c.db.rpc("gw_token_release", { p_token_hash: hash });
    return resetPage(c, "Password non accettata: scegline una diversa e più lunga.", value);
  }
  await c.db.rpc("gw_password_changed", { p_user: user, p_device: await c.deviceHash(), p_ip: await c.ipHash() });
  const owner = await c.db.rpc<{ email: string } | null>("gw_user_by_id", { p_user: user });
  if (owner) mailTo(c, owner.email, mails.changed(c.config));
  c.clearSession();
  return enter(c, user, "/accedi?m=password", (address) => c.db.signIn(address, password, c.ip));
}

// --- "Stai provando ad accedere?" -----------------------------------------

export async function alertPage(c: Context): Promise<Response> {
  const value = c.url.searchParams.get("t"), hash = await linkToken(value);
  const alert = hash && await c.db.rpc<{ kind: string; since: string } | null>("gw_alert_get", { p_token_hash: hash });
  if (!alert) return expired();
  const choice = c.url.searchParams.get("r");
  const yes = html`<button class="${choice === "no" ? "plain" : ""}" name="r" value="yes">Sì, sono io</button>`;
  const no = html`<button class="${choice === "si" ? "plain" : ""}" name="r" value="no">No, non sono io</button>`;
  return page("Stai provando ad accedere?", html`<p>${alert.kind === "failed_logins"
    ? `Dal ${formatDate(alert.since)} qualcuno ha sbagliato 5 volte la password del tuo account.`
    : `Il ${formatDate(alert.since)} qualcuno è entrato nel tuo account da un dispositivo nuovo.`}</p>
<form method="post" action="/sicurezza/accesso">${token(await c.csrf())}<input type="hidden" name="t" value="${value}">
<div class="row">${choice === "no" ? [no, yes] : [yes, no]}</div></form>
<p class="hint">Con «No» chiudiamo tutte le sessioni aperte e blocchiamo il dispositivo da cui è partito il tentativo.</p>`);
}

export async function alertAnswer(c: Context, form: Form): Promise<Response> {
  const answer = form.get("r");
  if (answer !== "yes" && answer !== "no") throw new HttpError(400, "Risposta non valida.");
  const hash = await linkToken(form.get("t"));
  const done = hash && await c.db.rpc<{ user_id: string; compromised: boolean } | null>("gw_alert_answer", { p_token_hash: hash, p_answer: answer });
  if (!done) return expired();
  if (answer === "yes") {
    return page("Tutto a posto", html`<p class="done">Grazie. Abbiamo azzerato i tentativi: puoi riprovare ad accedere.</p>
<div class="row"><a class="button" href="/accedi">Accedi</a></div><p><a href="/password-dimenticata">Non ricordo la password</a></p>`);
  }
  c.clearSession();
  // Chi è entrato conosce la password: se ne mette una casuale che nessuno vede.
  if (done.compromised) await c.db.updateUser(done.user_id, { password: randomToken() });
  const value = await oneTimeToken(c, done.user_id, "reset");
  return page("Account protetto", html`<p class="done">Sessioni chiuse e dispositivo bloccato.</p>
<p>${done.compromised
    ? "Chi è entrato conosceva la password, quindi l'abbiamo annullata: per rientrare scegline una nuova."
    : "Se la password è facile da indovinare o la usi anche altrove, cambiala adesso."}</p>
<a class="button" href="/reimposta?t=${value}">Cambia password</a>`);
}
