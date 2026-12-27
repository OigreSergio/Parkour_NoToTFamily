/** Posta. Testo semplice e basta: nessun contenuto può diventare marcatura nella casella di chi riceve. */
import type { Config } from "./config.ts";

export async function sendMail(config: Config, to: string, subject: string, lines: string[]): Promise<void> {
  const text = [...lines, "", "— PkFAMILY"].join("\n");
  if (config.mailProvider === "log") { console.log(`[posta di prova] a: ${to}\n${subject}\n${text}`); return; }
  const brevo = config.mailProvider === "brevo";
  const res = await fetch(config.mailUrl, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      ...(brevo ? { "api-key": config.mailKey } : { Authorization: `Bearer ${config.mailKey}` }),
    },
    body: JSON.stringify(brevo
      ? { sender: { name: "PkFAMILY", email: config.mailFrom }, to: [{ email: to }], subject, textContent: text }
      : { from: `PkFAMILY <${config.mailFrom}>`, to: [to], subject, text }),
  });
  if (!res.ok) throw new Error(`posta non spedita: ${res.status}`);
}

const link = (config: Config, path: string, token: string, extra = ""): string => `${config.origin}${path}?t=${token}${extra}`;

export const mails = {
  alert: (config: Config, kind: "failed_logins" | "new_device", alert: string, reset: string, where: string): [string, string[]] => [
    kind === "failed_logins" ? "Stai provando ad accedere a PkFAMILY?" : "Nuovo accesso al tuo account PkFAMILY",
    [
      kind === "failed_logins"
        ? "Qualcuno ha sbagliato la password del tuo account 5 volte. Stai provando ad accedere tu?"
        : "Qualcuno è entrato nel tuo account con la password giusta, da un dispositivo mai usato prima. Sei tu?",
      where, "",
      "SÌ, sono io:", link(config, "/sicurezza/accesso", alert, "&r=si"), "",
      "NO, non sono io (chiude tutte le sessioni e blocca quel dispositivo):",
      link(config, "/sicurezza/accesso", alert, "&r=no"), "",
      "Vuoi cambiare la password? Questo link vale 30 minuti e una volta sola:",
      link(config, "/reimposta", reset), "",
      "I link SÌ e NO valgono 24 ore. Non ti chiederemo mai la password per email.",
    ],
  ],
  reset: (config: Config, token: string): [string, string[]] => ["Reimposta la password di PkFAMILY", [
    "Per scegliere una nuova password apri questo link. Vale 30 minuti e una volta sola:",
    link(config, "/reimposta", token), "", "Se non l'hai chiesto tu, ignora questa email: la password resta quella di prima.",
  ]],
  confirm: (config: Config, token: string): [string, string[]] => ["Conferma la tua email per PkFAMILY", [
    "Per attivare l'account apri questo link. Vale 24 ore:", link(config, "/conferma", token), "",
    "Se non ti sei registrato tu, ignora questa email.",
  ]],
  exists: (config: Config): [string, string[]] => ["Hai già un account PkFAMILY", [
    "Qualcuno ha provato a registrarsi con questo indirizzo, che ha già un account.", "",
    `Per entrare: ${config.origin}/accedi`, `Password dimenticata: ${config.origin}/password-dimenticata`, "",
    "Se non sei stato tu, non devi fare niente.",
  ]],
  changed: (config: Config): [string, string[]] => ["La password di PkFAMILY è cambiata", [
    "La password del tuo account è stata appena cambiata e tutte le sessioni sono state chiuse.", "",
    `Se non sei stato tu, reimpostala subito: ${config.origin}/password-dimenticata`,
  ]],
};
