/**
 * Trasforma i testi legali dell'app in pagine del sito: `/legale/termini` e simili.
 *
 * Devono potersi leggere prima di iscriversi e senza account. La fonte è una
 * sola, `mobile/assets/legal/`: app e sito non possono dire cose diverse.
 */
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { type Markup, html, page } from "../src/html.ts";

const SOURCE = new URL("../../mobile/assets/legal/", import.meta.url), OUT = new URL("../public/legale/", import.meta.url);
const DOCS: Record<string, string> = { termini: "termini", privacy: "privacy", cookie: "cookie", "note-legali": "note-legali", "sub-responsabili": "sub-responsabili", sicurezza: "safety_notice_v2" };

/** Solo il grassetto: è l'unica marcatura in riga che questi testi usano. */
const inline = (text: string): Markup => html`${text.split("**").map((part, i) => i % 2 ? html`<strong>${part}</strong>` : html`${part}`)}`;

export function render(markdown: string): { title: string; body: Markup } {
  let title = "";
  const blocks = markdown.trim().split(/\n\s*\n/).map((block): Markup => {
    const flat = (s: string) => s.replace(/\s*\n\s*/g, " ").trim();
    if (block.startsWith("# ")) { title = flat(block.slice(2)); return html``; }
    if (block.startsWith("### ")) return html`<h3>${flat(block.slice(4))}</h3>`;
    if (block.startsWith("## ")) return html`<h2>${flat(block.slice(3))}</h2>`;
    if (block.startsWith("- ")) return html`<ul>${block.slice(2).split(/\n- /).map((item) => html`<li>${inline(flat(item))}</li>`)}</ul>`;
    return html`<p>${inline(flat(block))}</p>`;
  });
  return { title, body: html`${blocks}` };
}

if (import.meta.main) {
  mkdirSync(OUT, { recursive: true });
  for (const [name, file] of Object.entries(DOCS)) {
    const { title, body } = render(readFileSync(new URL(`${file}.md`, SOURCE), "utf8"));
    writeFileSync(new URL(`${name}.html`, OUT), await page(title, body, 200, true).text());
  }
  console.log(`Testi legali: ${Object.keys(DOCS).length} pagine in /legale/`);
}
