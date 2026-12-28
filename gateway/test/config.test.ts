import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, writeFileSync, readFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { type Env, loadConfig } from "../src/config.ts";
import { STATIC_HEADERS } from "../src/security.ts";

const good: Env = { ENVIRONMENT: "production", APP_ORIGIN: "https://pk.example", SUPABASE_URL: "https://x.supabase.co", SUPABASE_PUBLISHABLE_KEY: "sb_publishable_x",
  SUPABASE_SECRET_KEY: "sb_secret_molto-segreta", SESSION_KEY: Buffer.alloc(32, 7).toString("base64"), MAIL_PROVIDER: "brevo", MAIL_FROM: "a@pk.example", MAIL_API_KEY: "k-posta-123" };

test("configurazione di produzione valida", () => assert.equal(loadConfig(good).production, true));
test("senza ENVIRONMENT vale la produzione", () => assert.equal(loadConfig({ ...good, ENVIRONMENT: undefined }).production, true));
for (const [name, change] of Object.entries({
  "debug acceso": { DEBUG: "true" }, "http": { APP_ORIGIN: "http://pk.example" }, "barra finale": { APP_ORIGIN: "https://pk.example/" }, "asterisco": { APP_ORIGIN: "*" },
  "Supabase in http": { SUPABASE_URL: "http://x.supabase.co" }, "posta finta": { MAIL_PROVIDER: "log" }, "chiave di sessione corta": { SESSION_KEY: "YWJj" },
  "chiavi scambiate": { SUPABASE_PUBLISHABLE_KEY: "sb_secret_molto-segreta" }, "segreto mancante": { SUPABASE_SECRET_KEY: undefined },
  "segreto in variabile pubblica": { NEXT_PUBLIC_KEY: "sb_secret_molto-segreta" }, "segreto di posta in variabile pubblica": { VITE_MAIL: "k-posta-123" },
  "porta di prova": { GMAIL_TEST_PORT: "25" }, "password di Gmail in variabile pubblica": { GMAIL_APP_PASSWORD: "abcd", PUBLIC_X: "abcd" }, "segnaposto": { APP_ORIGIN: "https://DA-COMPILARE" }, "indirizzi di test": { MAIL_API_URL: "https://altrove.example" },
})) {
  test(`rifiuta di partire: ${name}`, () => assert.throws(() => loadConfig({ ...good, ...change } as Env), (e: Error) => !e.message.includes("molto-segreta") && !e.message.includes("k-posta")));
}

test("_headers è allineato alle costanti del Worker", () => {
  const file = readFileSync(new URL("../public/_headers", import.meta.url), "utf8");
  for (const [n, v] of Object.entries(STATIC_HEADERS)) assert.ok(file.includes(`  ${n}: ${v}\n`), n);
});

test("il controllo di pubblicazione ferma file privati e segreti", () => {
  const run = (files: Record<string, string>) => {
    const dir = mkdtempSync(join(tmpdir(), "pk-"));
    for (const [n, body] of Object.entries(files)) writeFileSync(join(dir, n), body);
    return spawnSync(process.execPath, [new URL("../scripts/check_public.ts", import.meta.url).pathname, dir]).status;
  };
  assert.equal(run({ "index.html": "<p>ciao" }), 0);
  for (const f of [".env", "backup-quotidiano.json", "admin-inviti.html", "main.js.map", "schema.sql", "a.sh"]) assert.equal(run({ [f]: "x" }), 1, f);
  assert.equal(run({ "a.js": `const k="sb_secret_${"a".repeat(24)}"` }), 1);
  assert.equal(run({ "a.html": `const PK_SECRET = "x"` }), 1);
});

test("chiavi mancanti: la pagina dice quali, mai un valore", async () => {
  const { default: worker } = await import("../src/index.ts");
  const env = { ENVIRONMENT: "production", APP_ORIGIN: "https://x.example", SUPABASE_URL: "https://y.example", MAIL_PROVIDER: "brevo", MAIL_FROM: "a@x.example", SUPABASE_SECRET_KEY: "riservato" };
  const res = await worker.fetch(new Request("https://x.example/accedi"), env, { waitUntil() {} });
  const text = await res.text();
  assert.equal(res.status, 503);
  for (const name of ["SUPABASE_PUBLISHABLE_KEY", "SESSION_KEY", "MAIL_API_KEY"]) assert.ok(text.includes(name), name);
  assert.ok(!text.includes("SUPABASE_SECRET_KEY") && !text.includes("riservato"));
});
