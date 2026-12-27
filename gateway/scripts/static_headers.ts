/** Scrive public/_headers dalle stesse costanti usate dal Worker: una fonte sola. */
import { writeFileSync } from "node:fs";
import { STATIC_HEADERS } from "../src/security.ts";

const lines = Object.entries(STATIC_HEADERS).map(([name, value]) => `  ${name}: ${value}`);
writeFileSync(new URL("../public/_headers", import.meta.url), `# Generato da scripts/static_headers.ts: non modificare a mano.\n/*\n${lines.join("\n")}\n`);
