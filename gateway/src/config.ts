/**
 * Configurazione, letta solo dalle variabili d'ambiente.
 *
 * In produzione ogni errore pericoloso impedisce l'avvio: meglio un sito fermo
 * con un messaggio nei log che un sito online con il debug acceso, un segreto
 * al posto di una chiave pubblica o i cookie in chiaro. I messaggi nominano la
 * variabile, mai il valore.
 */
export interface Env {
  ENVIRONMENT?: string;
  APP_ORIGIN?: string;
  SUPABASE_URL?: string;
  SUPABASE_PUBLISHABLE_KEY?: string;
  SUPABASE_SECRET_KEY?: string;
  SESSION_KEY?: string;
  MAIL_PROVIDER?: string;
  MAIL_FROM?: string;
  MAIL_API_KEY?: string;
  MAIL_API_URL?: string;
  /** Facoltativa: "password per le app" della casella MAIL_FROM. Se c'è, spedisce Gmail e l'altro servizio resta di riserva. */
  GMAIL_APP_PASSWORD?: string;
  GMAIL_TEST_PORT?: string;
  BREACH_CHECK_URL?: string;
  DEBUG?: string;
  ASSETS?: { fetch(request: Request): Promise<Response> };
}

export interface Config {
  production: boolean;
  origin: string;
  supabaseUrl: string;
  publishableKey: string;
  secretKey: string;
  sessionKey: Uint8Array<ArrayBuffer>;
  mailProvider: "brevo" | "resend" | "log";
  mailFrom: string;
  mailKey: string;
  mailUrl: string;
  gmailPassword: string;
  gmailServer: { hostname: string; port: number; tls: boolean };
  breachUrl: string;
}

export class ConfigError extends Error {}

const SECRETS = ["SUPABASE_SECRET_KEY", "SESSION_KEY", "MAIL_API_KEY", "GMAIL_APP_PASSWORD"] as const;

export function loadConfig(env: Env): Config {
  const problems: string[] = [];
  const need = (name: keyof Env): string => {
    const value = env[name];
    if (typeof value !== "string" || !value || value.includes("DA-COMPILARE")) {
      problems.push(`${name} mancante`);
      return "";
    }
    return value;
  };

  // Tutto ciò che non è esplicitamente "development" è produzione: una
  // variabile dimenticata deve portare alla configurazione severa.
  const production = env.ENVIRONMENT !== "development";
  const origin = need("APP_ORIGIN");
  const supabaseUrl = need("SUPABASE_URL").replace(/\/+$/, "");
  const publishableKey = need("SUPABASE_PUBLISHABLE_KEY");
  const secretKey = need("SUPABASE_SECRET_KEY");
  const provider = need("MAIL_PROVIDER");
  const mailFrom = need("MAIL_FROM");

  let sessionKey = new Uint8Array(0);
  try {
    sessionKey = Uint8Array.from(atob(need("SESSION_KEY")), (c) => c.charCodeAt(0));
  } catch {
    problems.push("SESSION_KEY non è base64");
  }
  if (sessionKey.length < 32) problems.push("SESSION_KEY deve avere almeno 32 byte");
  if (!["brevo", "resend", "log"].includes(provider)) problems.push("MAIL_PROVIDER non valido");

  // Le due chiavi scambiate sono l'errore peggiore possibile.
  if (publishableKey.startsWith("sb_secret_")) problems.push("SUPABASE_PUBLISHABLE_KEY contiene una chiave segreta");
  if (secretKey && secretKey.startsWith("sb_publishable_")) problems.push("SUPABASE_SECRET_KEY contiene la chiave pubblicabile");

  // Nessun segreto in una variabile che per nome è destinata al browser.
  for (const [name, value] of Object.entries(env)) {
    if (!/PUBLIC_|^VITE_|^EXPO_/.test(name) || typeof value !== "string") continue;
    if (value.startsWith("sb_secret_") || SECRETS.some((s) => env[s] && env[s] === value)) {
      problems.push(`${name} è pubblica ma contiene un segreto`);
    }
  }

  if (origin) {
    let parsed = "";
    try { parsed = new URL(origin).origin; } catch { /* segnalato sotto */ }
    if (parsed !== origin) problems.push("APP_ORIGIN deve essere solo schema e dominio, senza barra finale");
  }

  if (production) {
    if (env.DEBUG && env.DEBUG !== "false" && env.DEBUG !== "0") problems.push("DEBUG acceso in produzione");
    if (!origin.startsWith("https://")) problems.push("APP_ORIGIN deve usare https");
    if (!supabaseUrl.startsWith("https://")) problems.push("SUPABASE_URL deve usare https");
    if (provider === "log") problems.push("MAIL_PROVIDER=log è solo per lo sviluppo");
    else need("MAIL_API_KEY");
    if (env.MAIL_API_URL || env.BREACH_CHECK_URL || env.GMAIL_TEST_PORT) problems.push("MAIL_API_URL, BREACH_CHECK_URL e GMAIL_TEST_PORT sono solo per i test");
  }

  if (problems.length) throw new ConfigError(problems.join("; "));
  return {
    production, origin, supabaseUrl, publishableKey, secretKey, sessionKey, mailFrom,
    mailProvider: provider as Config["mailProvider"],
    mailKey: env.MAIL_API_KEY ?? "",
    mailUrl: env.MAIL_API_URL ??
      (provider === "resend" ? "https://api.resend.com/emails" : "https://api.brevo.com/v3/smtp/email"),
    // Google la mostra a gruppi di quattro lettere: gli spazi non ne fanno parte.
    gmailPassword: (env.GMAIL_APP_PASSWORD ?? "").replace(/\s/g, ""),
    gmailServer: env.GMAIL_TEST_PORT
      ? { hostname: "127.0.0.1", port: Number(env.GMAIL_TEST_PORT), tls: false }
      : { hostname: "smtp.gmail.com", port: 465, tls: true },
    breachUrl: env.BREACH_CHECK_URL ?? (production ? "https://api.pwnedpasswords.com/range/" : ""),
  };
}
