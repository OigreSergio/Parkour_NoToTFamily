/** Il contesto di una richiesta: configurazione, sessione, CSRF, limiti. */
import type { Config } from "./config.ts";
import { Vault, isToken, randomToken, sha256 } from "./crypto.ts";
import { HttpError, cookie, readCookie } from "./security.ts";
import { Supabase, UpstreamError, type SessionRow, type Tokens } from "./supabase.ts";

const YEAR = 365 * 24 * 3600;
export interface Session extends SessionRow { idHash: string }

export class Context {
  readonly request: Request;
  readonly url: URL;
  readonly config: Config;
  readonly vault: Vault;
  readonly db: Supabase;
  /** Cookie da aggiungere alla risposta. */
  readonly cookies: string[] = [];
  readonly defer: (work: Promise<unknown>) => void;
  /** Numero casuale del browser: lega il token CSRF e riconosce i dispositivi. */
  readonly device: string;
  readonly ip: string;
  private readonly sessionId: string | undefined;
  private loaded: Promise<Session | null> | undefined;

  constructor(request: Request, config: Config, vault: Vault, defer: (work: Promise<unknown>) => void) {
    this.request = request;
    this.url = new URL(request.url);
    this.config = config;
    this.vault = vault;
    this.db = new Supabase(config);
    this.defer = defer;
    // Cloudflare imposta questa intestazione e scarta quella del client.
    // X-Forwarded-For la scrive chiunque, quindi non si usa.
    this.ip = request.headers.get("CF-Connecting-IP") ?? "0.0.0.0";
    const known = readCookie(request, "pk_device");
    this.device = isToken(known) ? known : randomToken();
    if (this.device !== known) this.cookies.push(cookie("pk_device", this.device, YEAR));
    const id = readCookie(request, "pk_session");
    this.sessionId = isToken(id) ? id : undefined;
  }

  get userAgent(): string { return (this.request.headers.get("User-Agent") ?? "").slice(0, 200); }

  /** Impronte per il database: né IP né dispositivo ci arrivano in chiaro. */
  ipHash(): Promise<string> {
    // Chi ha un IPv6 ne ha miliardi: si conta la rete /64, non il singolo indirizzo.
    const net = this.ip.includes(":") ? expandV6(this.ip).slice(0, 4).join(":") : this.ip;
    return this.vault.tag("ip", net);
  }
  deviceHash(): Promise<string> { return this.vault.tag("device", this.device); }

  session(): Promise<Session | null> {
    return this.loaded ??= (async () => {
      if (!this.sessionId) return null;
      const idHash = await sha256(this.sessionId);
      const row = await this.db.rpc<SessionRow | null>("gw_session_get", { p_id_hash: idHash });
      if (!row) { this.cookies.push(cookie("pk_session", "", 0)); return null; }
      return { ...row, idHash };
    })();
  }

  async requireSession(): Promise<Session> {
    const session = await this.session();
    if (!session) throw new HttpError(401, "Devi accedere.");
    return session;
  }

  /** Per chi non è admin l'area non esiste: 404, non 403. */
  async requireAdmin(): Promise<Session> {
    const session = await this.session();
    if (session?.role !== "admin") throw new HttpError(404, "Pagina non trovata.");
    return session;
  }

  setSession(id: string): void { this.cookies.push(cookie("pk_session", id, 30 * 24 * 3600)); }
  clearSession(): void { this.cookies.push(cookie("pk_session", "", 0)); }

  /** Il token di Supabase, che resta sul server; lo rinnova quando sta per scadere. */
  async accessToken(session: Session): Promise<string> {
    if (session.access_exp > Date.now() / 1000 + 60) return this.vault.unseal(session.access_enc, session.idHash);
    const fresh = await this.db.refresh(await this.vault.unseal(session.refresh_enc, session.idHash));
    if (!fresh) {
      await this.db.rpc("gw_session_revoke", { p_id_hash: session.idHash });
      this.clearSession();
      throw new HttpError(401, "Sessione scaduta: accedi di nuovo.");
    }
    await this.db.rpc("gw_session_refresh", { p_id_hash: session.idHash, ...await this.sealed(fresh, session.idHash) });
    return fresh.access;
  }

  async sealed(tokens: Tokens, idHash: string): Promise<{ p_access: string; p_refresh: string; p_access_exp: string }> {
    return {
      p_access: await this.vault.seal(tokens.access, idHash),
      p_refresh: await this.vault.seal(tokens.refresh, idHash),
      p_access_exp: new Date(tokens.expiresAt * 1000).toISOString(),
    };
  }

  /** Token CSRF: dimostra che il modulo l'abbiamo generato noi, per questo browser e questa sessione. */
  csrf(): Promise<string> { return this.vault.tag("csrf", `${this.device}|${this.sessionId ?? ""}`); }
  async checkCsrf(token: string | null | undefined): Promise<void> {
    if (!await this.vault.checkTag("csrf", `${this.device}|${this.sessionId ?? ""}`, token ?? "")) {
      throw new HttpError(403, "Il modulo è scaduto. Ricarica la pagina e riprova.");
    }
  }

  async limit(name: string, who: string, max: number, seconds: number): Promise<void> {
    const key = `${name}:${await this.vault.tag("rate", who)}`;
    if (!await this.db.rpc<boolean>("gw_rate_hit", { p_key: key, p_max: max, p_window: seconds })) {
      throw new HttpError(429, "Troppe richieste. Aspetta qualche minuto e riprova.");
    }
  }
}

function expandV6(ip: string): string[] {
  const [head = "", tail] = ip.split("::");
  const left = head ? head.split(":") : [], right = tail ? tail.split(":") : [];
  return tail === undefined ? left : [...left, ...Array<string>(Math.max(0, 8 - left.length - right.length)).fill("0"), ...right];
}

export { UpstreamError };
