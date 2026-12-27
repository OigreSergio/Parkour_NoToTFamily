/**
 * Crittografia: solo WebCrypto, nessuna libreria.
 *
 * Il cookie contiene un numero casuale; il database ne conserva l'impronta
 * SHA-256. Chi leggesse il database non otterrebbe cookie utilizzabili, e i
 * token di Supabase che ci trova sono cifrati con una chiave che sta altrove.
 */
const text = new TextEncoder();

const b64url = (bytes: Uint8Array): string =>
  btoa(String.fromCharCode(...bytes)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
const unb64url = (value: string): Uint8Array<ArrayBuffer> =>
  Uint8Array.from(atob(value.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0));

/** 256 bit casuali. */
export const randomToken = (): string => b64url(crypto.getRandomValues(new Uint8Array(32)));
export const isToken = (value: unknown): value is string =>
  typeof value === "string" && /^[A-Za-z0-9_-]{43}$/.test(value);

export async function sha256(value: string): Promise<string> {
  return b64url(new Uint8Array(await crypto.subtle.digest("SHA-256", text.encode(value))));
}

/** Chiavi distinte per usi distinti, derivate da SESSION_KEY. */
export class Vault {
  private readonly mac: CryptoKey;
  private readonly aes: CryptoKey;
  private constructor(mac: CryptoKey, aes: CryptoKey) { this.mac = mac; this.aes = aes; }

  static async open(master: Uint8Array<ArrayBuffer>): Promise<Vault> {
    const base = await crypto.subtle.importKey("raw", master, "HKDF", false, ["deriveKey"]);
    const hkdf = (info: string) =>
      ({ name: "HKDF", hash: "SHA-256", salt: new Uint8Array(32), info: text.encode(info) });
    return new Vault(
      await crypto.subtle.deriveKey(hkdf("pk-mac-v1"), base, { name: "HMAC", hash: "SHA-256", length: 256 }, false, ["sign", "verify"]),
      await crypto.subtle.deriveKey(hkdf("pk-aes-v1"), base, { name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"]),
    );
  }

  /** Impronta con chiave: per IP ed email, che da un hash semplice si ricaverebbero per tentativi. */
  async tag(purpose: string, value: string): Promise<string> {
    return b64url(new Uint8Array(await crypto.subtle.sign("HMAC", this.mac, text.encode(`${purpose}\0${value}`))));
  }

  /** Confronto a tempo costante. */
  async checkTag(purpose: string, value: string, tag: string): Promise<boolean> {
    if (!isToken(tag)) return false;
    return crypto.subtle.verify("HMAC", this.mac, unb64url(tag), text.encode(`${purpose}\0${value}`));
  }

  /** `bound` lega il testo cifrato alla sua sessione: spostarlo su un'altra riga lo rende illeggibile. */
  async seal(value: string, bound: string): Promise<string> {
    const iv = crypto.getRandomValues(new Uint8Array(12));
    const data = await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData: text.encode(bound) }, this.aes, text.encode(value));
    return `${b64url(iv)}.${b64url(new Uint8Array(data))}`;
  }

  async unseal(sealed: string, bound: string): Promise<string> {
    const [iv = "", data = ""] = sealed.split(".");
    return new TextDecoder().decode(await crypto.subtle.decrypt(
      { name: "AES-GCM", iv: unb64url(iv), additionalData: text.encode(bound) }, this.aes, unb64url(data)));
  }
}
