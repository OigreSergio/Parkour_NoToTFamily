/**
 * Unico punto in cui si parla con Supabase.
 *
 * La chiave segreta serve solo per le funzioni `gw_*`, per l'amministrazione
 * di Auth e per i file. Le letture e scritture degli utenti passano con il
 * loro token, così le regole RLS del database restano in vigore.
 *
 * Nessuna query è composta con testo dell'utente: le funzioni ricevono i
 * valori come parametri JSON, che PostgREST lega a una query parametrizzata.
 */
import type { Config } from "./config.ts";

export interface Tokens { userId: string; access: string; refresh: string; expiresAt: number }
export interface SessionRow {
  user_id: string; access_enc: string; refresh_enc: string; access_exp: number;
  role: string; name: string; email: string;
}
export class UpstreamError extends Error {}

export class Supabase {
  private readonly config: Config;
  constructor(config: Config) { this.config = config; }

  async rpc<T>(name: `gw_${string}`, args: Record<string, unknown>): Promise<T> {
    const res = await fetch(`${this.config.supabaseUrl}/rest/v1/rpc/${name}`, {
      method: "POST",
      headers: { apikey: this.config.secretKey, "Content-Type": "application/json" },
      body: JSON.stringify(args),
    });
    if (!res.ok) throw new UpstreamError(`rpc ${name}: ${res.status}`);
    const body = await res.text();
    return (body ? JSON.parse(body) : null) as T;
  }

  private auth(path: string, method: string, body: unknown, ip?: string): Promise<Response> {
    return fetch(`${this.config.supabaseUrl}/auth/v1${path}`, {
      method,
      headers: {
        apikey: this.config.secretKey, "Content-Type": "application/json",
        // Senza, i limiti di Supabase conterebbero tutti gli utenti come uno solo.
        ...(ip ? { "Sb-Forwarded-For": ip } : {}),
      },
      body: JSON.stringify(body),
    });
  }

  private static async tokens(res: Response): Promise<Tokens> {
    const data = await res.json() as { access_token: string; refresh_token: string; expires_in: number; user: { id: string } };
    return { userId: data.user.id, access: data.access_token, refresh: data.refresh_token, expiresAt: Math.floor(Date.now() / 1000) + data.expires_in };
  }

  async signIn(address: string, password: string, ip: string): Promise<Tokens | "wrong" | "unconfirmed"> {
    const res = await this.auth("/token?grant_type=password", "POST", { email: address, password }, ip);
    if (res.ok) return Supabase.tokens(res);
    const { error_code: code } = await res.json().catch(() => ({})) as { error_code?: string };
    if (code === "email_not_confirmed") return "unconfirmed";
    if (code === "invalid_credentials" || code === "user_banned") return "wrong";
    throw new UpstreamError(`auth token: ${res.status} ${code ?? ""}`);
  }

  /**
   * Sessione per chi ha appena dimostrato di leggere quella casella. Il link
   * di Supabase nasce e si consuma qui, sul server: non viaggia mai.
   */
  async signInConfirmed(address: string): Promise<Tokens> {
    const made = await this.auth("/admin/generate_link", "POST", { type: "magiclink", email: address });
    if (!made.ok) throw new UpstreamError(`auth link: ${made.status}`);
    const { hashed_token, verification_type } = await made.json() as { hashed_token: string; verification_type: string };
    const res = await this.auth("/verify", "POST", { type: verification_type, token_hash: hashed_token });
    if (!res.ok) throw new UpstreamError(`auth verify: ${res.status}`);
    return Supabase.tokens(res);
  }

  async refresh(refreshToken: string): Promise<Tokens | null> {
    const res = await this.auth("/token?grant_type=refresh_token", "POST", { refresh_token: refreshToken });
    if (res.ok) return Supabase.tokens(res);
    if (res.status >= 500 || res.status === 429) throw new UpstreamError(`auth refresh: ${res.status}`);
    return null;
  }

  async createUser(address: string, password: string, name: string): Promise<string | "exists" | "weak"> {
    const res = await this.auth("/admin/users", "POST", {
      email: address, password, email_confirm: false, user_metadata: { username: name, display_name: name },
    });
    if (res.ok) return ((await res.json()) as { id: string }).id;
    const { error_code: code } = await res.json().catch(() => ({})) as { error_code?: string };
    if (code === "email_exists") return "exists";
    if (code === "weak_password") return "weak";
    throw new UpstreamError(`auth create: ${res.status} ${code ?? ""}`);
  }

  async updateUser(userId: string, change: { password?: string; email_confirm?: true }): Promise<boolean> {
    const res = await this.auth(`/admin/users/${encodeURIComponent(userId)}`, "PUT", change);
    if (!res.ok && res.status !== 422) throw new UpstreamError(`auth update: ${res.status}`);
    return res.ok;
  }

  /** Lettura o scrittura come l'utente (o come anonimo): decidono le RLS. */
  rest(path: string, init: RequestInit, access: string | null): Promise<Response> {
    const headers = new Headers(init.headers);
    headers.set("apikey", this.config.publishableKey);
    if (access) headers.set("Authorization", `Bearer ${access}`);
    return fetch(`${this.config.supabaseUrl}/rest/v1/${path}`, { ...init, headers });
  }

  file(path: string, init: RequestInit = {}): Promise<Response> {
    const headers = new Headers(init.headers);
    headers.set("apikey", this.config.secretKey);
    return fetch(`${this.config.supabaseUrl}/storage/v1/object/pk-uploads/${path}`, { ...init, headers });
  }
}
