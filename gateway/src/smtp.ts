/**
 * Spedizione con Gmail, dalla casella vera del progetto.
 *
 * Un servizio esterno non può firmare la posta per conto di `gmail.com`: chi la
 * riceve non può verificarla e finisce nello spam. Se invece la spedisce Gmail
 * stessa, la firma c'è. È il minimo di SMTP che serve: un messaggio alla volta,
 * sempre cifrato (porta 465).
 */
const encoder = new TextEncoder();
const b64 = (text: string): string => {
  let binary = "";
  for (const byte of encoder.encode(text)) binary += String.fromCharCode(byte);
  return btoa(binary);
};
const lines76 = (text: string): string => b64(text).replace(/.{76}/g, "$&\r\n");

/** Oggetto con lettere accentate: pezzi brevi, mai a metà di un carattere (RFC 2047). */
const encodeSubject = (subject: string): string => {
  const chars = [...subject.replace(/[\r\n]+/g, " ")], parts: string[] = [];
  for (let i = 0; i < chars.length; i += 11) parts.push(`=?UTF-8?B?${b64(chars.slice(i, i + 11).join(""))}?=`);
  return parts.join("\r\n ");
};

export interface Message { from: string; to: string; subject: string; text: string; html: string }

export function compose({ from, to, subject, text, html }: Message): string {
  const boundary = `pk${crypto.randomUUID().replace(/-/g, "")}`;
  const part = (type: string, content: string) =>
    `--${boundary}\r\nContent-Type: ${type}; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n${lines76(content)}\r\n`;
  return [
    `From: PkFAMILY <${from}>`, `To: <${to}>`, `Subject: ${encodeSubject(subject)}`,
    `Date: ${new Date().toUTCString().replace("GMT", "+0000")}`, `Message-ID: <${crypto.randomUUID()}@${from.split("@")[1]}>`,
    "Auto-Submitted: auto-generated", "MIME-Version: 1.0", `Content-Type: multipart/alternative; boundary="${boundary}"`, "",
    `${part("text/plain", text)}${part("text/html", html)}--${boundary}--`,
  ].join("\r\n");
}

export async function sendSmtp(server: { hostname: string; port: number; tls: boolean }, password: string, message: Message): Promise<void> {
  // Gli indirizzi finiscono dentro i comandi: niente a capo, spazi o parentesi angolari.
  for (const address of [message.from, message.to]) {
    if (!/^[^\s<>@]+@[^\s<>@]+$/.test(address) || /[^\x21-\x7e]/.test(address)) throw new Error("smtp: indirizzo non valido");
  }
  const { connect } = await import("cloudflare:sockets");
  const socket = connect({ hostname: server.hostname, port: server.port }, { secureTransport: server.tls ? "on" : "off", allowHalfOpen: false });
  const reader = socket.readable.getReader(), writer = socket.writable.getWriter(), decoder = new TextDecoder();
  let pending = "";
  const reply = async (step: string, expected: number): Promise<void> => {
    for (;;) {
      const end = /^(\d{3}) [^\n]*\n/m.exec(pending);
      if (end) {
        pending = pending.slice(end.index + end[0].length);
        // Nell'errore solo il passo e il codice: mai la risposta, mai la password.
        if (Number(end[1]) !== expected) throw new Error(`smtp ${step}: ${end[1]}`);
        return;
      }
      const { value, done } = await reader.read();
      if (done) throw new Error(`smtp ${step}: connessione chiusa`);
      pending += decoder.decode(value, { stream: true });
    }
  };
  const say = async (step: string, command: string, expected: number): Promise<void> => {
    await writer.write(encoder.encode(`${command}\r\n`));
    await reply(step, expected);
  };
  const talk = async (): Promise<void> => {
    await reply("saluto", 220);
    await say("ehlo", "EHLO pkfamily", 250);
    await say("accesso", `AUTH PLAIN ${b64(`\0${message.from}\0${password}`)}`, 235);
    await say("mittente", `MAIL FROM:<${message.from}>`, 250);
    await say("destinatario", `RCPT TO:<${message.to}>`, 250);
    await say("testo", "DATA", 354);
    await say("invio", `${compose(message)}\r\n.`, 250);
  };
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    await Promise.race([talk(), new Promise((_, no) => { timer = setTimeout(() => no(new Error("smtp: tempo scaduto")), 15_000); })]);
  } finally {
    clearTimeout(timer);
    await socket.close().catch(() => {});
  }
}
