/** Intestazioni, cookie, controllo dell'origine, lettura limitata del corpo, errori. */

/** Errore destinato all'utente: il messaggio è scritto da noi, mai preso da un altro servizio. */
export class HttpError extends Error {
  readonly status: number;
  constructor(status: number, message: string) { super(message); this.status = status; }
}

const COMMON: Record<string, string> = {
  "Strict-Transport-Security": "max-age=63072000; includeSubDomains",
  "X-Content-Type-Options": "nosniff",
  "X-Frame-Options": "DENY",
  "Cross-Origin-Opener-Policy": "same-origin",
  "Cross-Origin-Resource-Policy": "same-origin",
  "Permissions-Policy": "geolocation=(self), camera=(), microphone=(), payment=(), usb=(), serial=(), bluetooth=(), display-capture=()",
};

/**
 * Pagine e API del gateway. Nelle pagine non c'è JavaScript, quindi la
 * politica lo vieta del tutto: se un giorno un testo sfuggisse alla codifica,
 * il browser rifiuterebbe comunque di eseguirlo.
 *
 * `same-origin` e non `no-referrer`: con `no-referrer` il browser manda
 * `Origin: null` nei moduli, e il controllo CSRF li respingerebbe tutti.
 */
export const DYNAMIC_HEADERS: Record<string, string> = {
  ...COMMON,
  "Content-Security-Policy":
    "default-src 'none'; style-src 'self'; img-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'",
  "Referrer-Policy": "same-origin",
  "Cache-Control": "no-store",
};

/**
 * File statici dell'app Flutter. 'wasm-unsafe-eval' serve a CanvasKit e
 * permette solo WebAssembly; gli stili in linea servono a Flutter. L'app parla
 * con questo dominio e con il server delle mappe, non più con Supabase.
 */
export const STATIC_HEADERS: Record<string, string> = {
  ...COMMON,
  "Content-Security-Policy":
    "default-src 'self'; base-uri 'self'; object-src 'none'; frame-ancestors 'none'; frame-src 'none'; form-action 'self'; " +
    "script-src 'self' 'wasm-unsafe-eval'; style-src 'self' 'unsafe-inline'; font-src 'self'; " +
    "img-src 'self' data: blob: https://tiles.openfreemap.org https://upload.wikimedia.org https://images.mapillary.com https://*.fbcdn.net; " +
    "worker-src 'self' blob:; connect-src 'self' https://tiles.openfreemap.org https://upload.wikimedia.org https://images.mapillary.com https://*.fbcdn.net",
  "Referrer-Policy": "strict-origin-when-cross-origin",
  "Cache-Control": "no-cache",
};

export function cookie(name: string, value: string, maxAge: number): string {
  // Il prefisso __Host- obbliga il browser a pretendere Secure, Path=/ e
  // nessun Domain: un sottodominio non può impostare né leggere questi cookie.
  return `__Host-${name}=${value}; Path=/; Max-Age=${maxAge}; Secure; HttpOnly; SameSite=Lax`;
}

export function readCookie(request: Request, name: string): string | undefined {
  for (const part of (request.headers.get("Cookie") ?? "").split(";")) {
    const at = part.indexOf("=");
    if (at > 0 && part.slice(0, at).trim() === `__Host-${name}`) return part.slice(at + 1).trim();
  }
  return undefined;
}

const SAFE = new Set(["GET", "HEAD", "OPTIONS"]);
export const isSafe = (request: Request): boolean => SAFE.has(request.method);

/** Prima barriera CSRF, senza cui la seconda (il token) non viene neanche guardata. */
export function assertSameOrigin(request: Request, origin: string): void {
  if (isSafe(request)) return;
  const site = request.headers.get("Sec-Fetch-Site");
  if (request.headers.get("Origin") !== origin || (site && site !== "same-origin")) {
    throw new HttpError(403, "Richiesta rifiutata: non arriva da questo sito.");
  }
}

/** Legge al massimo `limit` byte e interrompe lo scaricamento appena li supera. */
export async function readBody(request: Request, limit: number): Promise<Uint8Array<ArrayBuffer>> {
  if (Number(request.headers.get("Content-Length") ?? 0) > limit) throw new HttpError(413, "Contenuto troppo grande.");
  const chunks: Uint8Array[] = [];
  let size = 0;
  if (request.body) {
    const reader = request.body.getReader();
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.length;
      if (size > limit) { await reader.cancel(); throw new HttpError(413, "Contenuto troppo grande."); }
      chunks.push(value);
    }
  }
  const all = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) { all.set(chunk, offset); offset += chunk.length; }
  return all;
}

export async function readForm(request: Request): Promise<Map<string, string>> {
  if (!(request.headers.get("Content-Type") ?? "").startsWith("application/x-www-form-urlencoded")) {
    throw new HttpError(415, "Formato non accettato.");
  }
  const body = new TextDecoder().decode(await readBody(request, 8 * 1024));
  return new Map(new URLSearchParams(body));
}

/** Accetta solo i campi elencati: un campo in più (per esempio un prezzo) è un errore, non un dettaglio ignorato. */
export async function readJson(request: Request, fields: readonly string[]): Promise<Record<string, unknown>> {
  if (!(request.headers.get("Content-Type") ?? "").startsWith("application/json")) throw new HttpError(415, "Formato non accettato.");
  let data: unknown;
  try { data = JSON.parse(new TextDecoder().decode(await readBody(request, 16 * 1024))); }
  catch (error) { if (error instanceof HttpError) throw error; throw new HttpError(400, "JSON non valido."); }
  if (typeof data !== "object" || data === null || Array.isArray(data)) throw new HttpError(400, "JSON non valido.");
  const extra = Object.keys(data).find((key) => !fields.includes(key));
  if (extra !== undefined) throw new HttpError(400, "Campo non previsto nella richiesta.");
  return data as Record<string, unknown>;
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export function uuid(value: unknown): string {
  if (typeof value !== "string" || !UUID.test(value)) throw new HttpError(400, "Identificativo non valido.");
  return value;
}

export function email(value: unknown): string {
  const clean = typeof value === "string" ? value.trim().toLowerCase() : "";
  if (clean.length > 254 || !/^[^\s@<>"',;:()\\]+@[a-z0-9-]+(\.[a-z0-9-]+)+$/.test(clean)) {
    throw new HttpError(400, "Indirizzo email non valido.");
  }
  return clean;
}

export const json = (data: unknown, status = 200): Response =>
  new Response(JSON.stringify(data), { status, headers: { "Content-Type": "application/json; charset=utf-8" } });

export const redirect = (path: string): Response => new Response(null, { status: 303, headers: { Location: path } });
