/**
 * L'app compilata, in un browser vero, contro il gateway e un database veri.
 *
 * Serve `public/` già riempita da `scripts/build_app.sh`. Flutter disegna su una
 * tela: i testi si leggono dall'albero di accessibilità, quello che usa anche
 * chi naviga con un lettore di schermo.
 */
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { type Page, chromium } from "playwright-core";
import { Harness } from "./harness.ts";

const PW = "una frase lunga per provare";
const h = new Harness();
await h.start();
const browser = await chromium.launch(process.env.CHROME ? { executablePath: process.env.CHROME } : { channel: "chrome" });
let tiles = 0;
const problems: string[] = [], hosts = new Set<string>();

const texts = (page: Page): Promise<string> => page.evaluate(() => [...document.querySelectorAll("flt-semantics, flt-semantics *")]
  .map((e) => `${e.getAttribute("aria-label") ?? ""} ${e.childElementCount ? "" : e.textContent}`).join("\n"));
async function sees(page: Page, text: string): Promise<void> {
  for (let i = 0; i < 80; i++) {
    if ((await texts(page)).includes(text)) { console.log(`ok - si legge «${text}»`); return; }
    await page.waitForTimeout(250);
  }
  throw new Error(`non si legge «${text}». Sullo schermo:\n${await texts(page)}\n${problems.join("\n")}`);
}
const press = async (page: Page, name: string | RegExp) => { await page.getByRole("button", { name }).or(page.getByRole("tab", { name })).first().click({ timeout: 15_000 }); };

/** Tocca l'elemento che contiene quel testo, qualunque ruolo gli dia Flutter. */
const tap = async (page: Page, text: string) => {
  const target = page.locator(`flt-semantics[aria-label*="${text}"], flt-semantics:has(> span:text("${text}")), [role=checkbox]:has-text("${text}"), [role=button]:has-text("${text}"), [role=radio]:has-text("${text}")`).last();
  await target.click({ timeout: 15_000 });
};

try {
  const spots = execFileSync("python3", [fileURLToPath(new URL("../../scripts/spots_import_sql.py", import.meta.url))], { maxBuffer: 1e8 });
  const videos = execFileSync("python3", [fileURLToPath(new URL("../../scripts/videos_import_sql.py", import.meta.url))], { maxBuffer: 1e8 });
  await h.pool.query(spots.toString()); await h.pool.query(videos.toString());
  const id = await h.user("anna@example.test", PW, "Anna");

  const page = await browser.newPage({ viewport: { width: 420, height: 860 }, locale: "it-IT" });
  page.on("console", (m) => { if (m.type() === "error") problems.push(`console: ${m.text()} ${m.location().url}`); });
  page.on("pageerror", (e) => problems.push(`errore: ${e.stack?.split("\n").slice(0, 4).join("\n")}`));
  page.on("request", (r) => { const u = new URL(r.url()); if (u.protocol.startsWith("http")) hosts.add(u.host); });
  page.on("response", (r) => { if (r.ok() && r.url().includes(".pbf") && !r.url().includes("/fonts/")) tiles++; if (r.status() >= 400) problems.push(`${r.status()} ${r.url().replace(h.origin, "")}`); });

  // Gli errori di Dart arrivano con il messaggio vuoto: il testo sta in `dartException`.
  await page.addInitScript(() => addEventListener("error", (e) => {
    const inner = (e.error as { dartException?: unknown } | null)?.dartException;
    if (inner) console.error(`Dart: ${String(inner)}`);
  }));
  await page.goto(h.origin);
  await page.waitForURL(`${h.origin}/accedi`, { timeout: 60_000 });
  console.log("ok - senza account si finisce alla pagina di accesso");
  assert.ok(!h.seen.some((s) => s.path.includes("/rest/v1/spots")), "nessuno spot chiesto senza account");

  for (const [path, words] of [["termini", "strumento informativo"], ["note-legali", "Titolare"], ["privacy", "Brevo"], ["sicurezza", "allenatore qualificato"]] as const) {
    const res = await fetch(`${h.origin}/legale/${path}`);
    assert.ok(res.ok && (await res.text()).includes(words), `testo legale ${path}`);
  }
  console.log("ok - i testi legali si leggono senza account");

  await page.fill("#email", "anna@example.test"); await page.fill("#password", PW);
  await page.click("main form button, form button");
  await page.waitForURL(`${h.origin}/`);
  await page.waitForSelector("flt-semantics-placeholder", { state: "attached", timeout: 60_000 });
  await page.evaluate(() => (document.querySelector("flt-semantics-placeholder") as HTMLElement).click());

  await sees(page, "Continua senza spot");
  // Finché non si dichiara, il pulsante resta spento.
  await sees(page, "Leggi fino in fondo e completa");
  await page.mouse.move(210, 300);
  for (let i = 0; i < 12; i++) { await page.mouse.wheel(0, 800); await page.waitForTimeout(120); }
  assert.equal(await page.getByRole("button", { name: "Confermo e apro la mappa" }).count(), 0);
  await tap(page, "Avanzato o esperto");
  await sees(page, "mi assumo la responsabilità delle mie scelte");
  for (let i = 0; i < 4; i++) { await page.mouse.wheel(0, 800); await page.waitForTimeout(120); }
  await tap(page, "Sono un praticante avanzato");
  await tap(page, "accetto i Termini di servizio");
  await press(page, "Confermo e apro la mappa");
  await sees(page, "Lista");
  await page.waitForTimeout(8000);
  assert.deepEqual((await h.pool.query("select version, experience, terms_version from public.safety_acknowledgements where user_id = $1", [id])).rows,
    [{ version: "v2", experience: "experienced", terms_version: "3" }]);
  assert.ok(h.seen.some((s) => s.path.includes("offset=1000")), "chiede anche gli spot oltre i primi mille");
  // Lo sfondo della mappa: i dati arrivano e finiscono davvero sullo schermo.
  assert.ok(tiles > 0, "la mappa scarica le strade");
  const shot = (await page.screenshot({ clip: { x: 0, y: 120, width: 420, height: 500 } })).toString("base64");
  const colours = await page.evaluate(async (data) => {
    const image = new Image(); image.src = `data:image/png;base64,${data}`; await image.decode();
    const canvas = Object.assign(document.createElement("canvas"), { width: image.width, height: image.height });
    const context = canvas.getContext("2d")!; context.drawImage(image, 0, 0);
    const pixels = context.getImageData(0, 0, image.width, image.height).data, seen = new Map<number, number>();
    for (let i = 0; i < pixels.length; i += 4) { const c = (pixels[i]! >> 3) << 10 | (pixels[i + 1]! >> 3) << 5 | pixels[i + 2]! >> 3; seen.set(c, (seen.get(c) ?? 0) + 1); }
    return { quanti: seen.size, sfondo: Math.max(...seen.values()) / (image.width * image.height) };
  }, shot);
  console.log(`mappa: ${tiles} riquadri, ${colours.quanti} colori, il più diffuso copre il ${Math.round(colours.sfondo * 100)}%`);
  assert.ok(colours.quanti > 60 && colours.sfondo < 0.8, "la mappa non è vuota");
  await press(page, /Lista/); await sees(page, "Roma, Italia · Posizione verificata");
  await press(page, /Chat/); await sees(page, "Nessuna conversazione");
  await press(page, /Video/); await sees(page, "Inizia da qui");
  // Ogni categoria ha dei video, e si vedono anche quelli oltre il livello 1.
  await press(page, "Flip"); await sees(page, "Avanzato (3)"); await sees(page, "Difficoltà 8 su 10");
  await page.goBack(); await sees(page, "Inizia da qui");
  await press(page, "Vault"); await sees(page, "Intermedio (");
  await press(page, /Avanzato/); await sees(page, "DOUBLE KONG");
  await page.goBack(); await sees(page, "Inizia da qui");
  await press(page, /Profilo/); await sees(page, "Anna");

  const cookies = await page.context().cookies();
  assert.ok(cookies.length && cookies.every((c) => c.httpOnly && c.secure && c.sameSite !== "None"), "cookie protetti");
  assert.deepEqual(await page.evaluate(() => Object.entries(localStorage).filter(([, v]) => /eyJ|token|sb_/.test(v))), [], "nessun token nel browser");

  // Un account chiuso perde la mappa: è il difetto visto sul sito precedente.
  await h.pool.query("delete from auth.users where id = $1", [id]);
  const before = problems.length;
  await page.goto(h.origin); await page.waitForURL(`${h.origin}/accedi`, { timeout: 60_000 });
  problems.length = before;
  console.log("ok - account cancellato: fuori anche dal browser ancora aperto");

  console.log(`Siti contattati: ${[...hosts].join(", ")}`);
  assert.deepEqual([...hosts].filter((x) => x !== new URL(h.origin).host && x !== "tiles.openfreemap.org"), [], "nessun altro sito contattato");
  assert.deepEqual(problems, []);
  console.log("ok - nessun errore nel browser");
} finally {
  await browser.close();
  await h.stop();
}
