/**
 * Pagine generate sul server.
 *
 * Il modello `html` codifica ogni valore inserito: l'unico modo di aggiungere
 * marcatura è un altro frammento `html`. Un commento, un nome o il browser
 * dichiarato da chi attacca restano testo.
 */
class Markup {
  readonly value: string;
  constructor(value: string) { this.value = value; }
}
export type { Markup };
type Value = string | number | Markup | readonly Markup[] | null | undefined | false;

export const escapeHtml = (value: string): string =>
  value.replace(/[&<>"'`]/g, (c) => `&#${c.charCodeAt(0)};`);

const render = (value: Value): string => {
  if (value instanceof Markup) return value.value;
  if (Array.isArray(value)) return value.map((item: Markup) => render(item)).join("");
  return value === null || value === undefined || value === false ? "" : escapeHtml(String(value));
};

export const html = (parts: TemplateStringsArray, ...values: Value[]): Markup =>
  new Markup(parts.reduce((out, part, i) => out + render(values[i - 1]) + part));

export function page(title: string, body: Markup, status = 200, wide = false): Response {
  const doc = html`<!doctype html>
<html lang="it"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex"><title>${title} · PkFAMILY</title><link rel="icon" type="image/png" href="/favicon.png"><link rel="stylesheet" href="/pk.css"></head>
<body><main class="${wide ? "wide" : ""}"><a class="brand" href="/">PkFAMILY</a><h1>${title}</h1>${body}</main>
<footer><a href="/legale/note-legali">Note legali</a> · <a href="/legale/termini">Termini</a> · <a href="/legale/privacy">Privacy</a> · <a href="/legale/cookie">Cookie</a></footer></body></html>`;
  return new Response(doc.value, { status, headers: { "Content-Type": "text/html; charset=utf-8" } });
}

export const formatDate = (iso: string): string =>
  new Intl.DateTimeFormat("it-IT", { dateStyle: "medium", timeStyle: "short", timeZone: "Europe/Rome" }).format(new Date(iso));

export const formatMoney = (cents: number, currency: string): string =>
  new Intl.NumberFormat("it-IT", { style: "currency", currency }).format(cents / 100);
