/** Posta: ogni messaggio ha una versione di solo testo e una con i pulsanti. Nei due casi i valori sono codificati. */
import type { Config } from "./config.ts";
import { html } from "./html.ts";
import { sendSmtp } from "./smtp.ts";

/** Una riga di testo, oppure un pulsante. */
export type Line = string | { label: string; url: string };

export function render(lines: Line[]): { text: string; html: string } {
  const text = [...lines.map((l) => typeof l === "string" ? l : `${l.label}:\n${l.url}\n`), "— PkFAMILY"].join("\n");
  const body = html`<!doctype html><html lang="it"><body style="margin:0;padding:24px;font:16px/1.5 Arial,sans-serif;color:#16181d;background:#fff"><div style="max-width:480px">
<p style="font-weight:bold;color:#2740e6">PkFAMILY</p>
${lines.filter((l) => l !== "").map((l) => typeof l === "string"
    ? html`<p>${l.split("\n").map((row, i) => i ? html`<br>${row}` : html`${row}`)}</p>`
    : html`<p><a href="${l.url}" style="display:inline-block;padding:12px 20px;border-radius:8px;background:#2740e6;color:#fff;text-decoration:none;font-weight:bold">${l.label}</a></p>`)}
</div></body></html>`;
  return { text, html: body.value };
}

export async function sendMail(config: Config, to: string, subject: string, lines: Line[]): Promise<void> {
  const { text, html: htmlBody } = render(lines);
  if (config.mailProvider === "log") { console.log(`[posta di prova] a: ${to}\n${subject}\n${text}`); return; }
  if (config.gmailPassword) {
    try {
      await sendSmtp(config.gmailServer, config.gmailPassword, { from: config.mailFrom, to, subject, text, html: htmlBody });
      console.log(`posta: «${subject}» consegnata a Gmail`);
      return;
    } catch (error) {
      // Password revocata o limite giornaliero: meglio un'email nello spam che nessuna email.
      console.error("gmail:", String(error), "- provo con l'altro servizio");
    }
  }
  const brevo = config.mailProvider === "brevo";
  const res = await fetch(config.mailUrl, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      ...(brevo ? { "api-key": config.mailKey } : { Authorization: `Bearer ${config.mailKey}` }),
    },
    body: JSON.stringify(brevo
      ? { sender: { name: "PkFAMILY", email: config.mailFrom }, to: [{ email: to }], subject, textContent: text, htmlContent: htmlBody }
      : { from: `PkFAMILY <${config.mailFrom}>`, to: [to], subject, text, html: htmlBody }),
  });
  if (!res.ok) throw new Error(`posta non spedita: ${config.mailProvider} ${res.status}`);
  console.log(`posta: «${subject}» consegnata a ${config.mailProvider}${config.gmailPassword ? " (riserva)" : "; manca GMAIL_APP_PASSWORD"}`);
}

const link = (config: Config, path: string, token: string, extra = ""): string => `${config.origin}${path}?t=${token}${extra}`;

export const mails = {
  alert: (config: Config, kind: "failed_logins" | "new_device", alert: string, reset: string, where: string): [string, Line[]] => [
    kind === "failed_logins" ? "Stai provando ad accedere a PkFAMILY?" : "Nuovo accesso al tuo account PkFAMILY",
    [
      kind === "failed_logins"
        ? "Qualcuno ha sbagliato la password del tuo account 5 volte. Stai provando ad accedere tu?"
        : "Qualcuno è entrato nel tuo account con la password giusta, da un dispositivo mai usato prima. Sei tu?",
      where, "",
      { label: "Sì, sono io", url: link(config, "/sicurezza/accesso", alert, "&r=si") },
      "Se non sei tu, il prossimo pulsante chiude tutte le sessioni e blocca quel dispositivo.",
      { label: "No, non sono io", url: link(config, "/sicurezza/accesso", alert, "&r=no") },
      "Vuoi cambiare la password? Questo link vale 30 minuti e una volta sola.",
      { label: "Cambia la password", url: link(config, "/reimposta", reset) },
      "I link Sì e No valgono 24 ore. Non ti chiederemo mai la password per email.",
    ],
  ],
  reset: (config: Config, token: string): [string, Line[]] => ["Scegli una nuova password per PkFAMILY", [
    "Hai chiesto di cambiare la password. Scegline una nuova ed entri subito nell'app.",
    { label: "Scegli la nuova password", url: link(config, "/reimposta", token) },
    "Il link vale 30 minuti e una volta sola. Se ne chiedi un altro, questo smette di funzionare.",
    "Se non l'hai chiesto tu, ignora questa email: la password resta quella di prima.",
  ]],
  confirm: (config: Config, token: string): [string, Line[]] => ["Conferma la tua email per PkFAMILY", [
    "Ciao! Manca un passo: conferma il tuo indirizzo ed entri subito nell'app.",
    { label: "Conferma ed entra", url: link(config, "/conferma", token) },
    "Il link vale 24 ore e una volta sola. Se ne ricevi più di uno, funziona solo l'ultimo.",
    "Se non ti sei registrato tu, ignora questa email.",
  ]],
  exists: (config: Config): [string, Line[]] => ["Hai già un account PkFAMILY", [
    "Qualcuno ha provato a registrarsi con questo indirizzo, che ha già un account.",
    { label: "Entra nell'app", url: `${config.origin}/accedi` },
    { label: "Password dimenticata", url: `${config.origin}/password-dimenticata` },
    "Se non sei stato tu, non devi fare niente.",
  ]],
  changed: (config: Config): [string, Line[]] => ["La password di PkFAMILY è cambiata", [
    "La password del tuo account è stata appena cambiata e le altre sessioni sono state chiuse.",
    "Se non sei stato tu, reimpostala subito.",
    { label: "Reimposta la password", url: `${config.origin}/password-dimenticata` },
  ]],
};
