/**
 * Ultimo controllo prima di pubblicare: in `public/` può stare solo ciò che è
 * nato per essere pubblico. Un file di tipo imprevisto o un segreto nel testo
 * fermano la pubblicazione. Senza argomenti guarda public/.
 */
import { readFileSync, readdirSync } from "node:fs";
import { join, relative } from "node:path";
import { fileURLToPath } from "node:url";

const root = process.argv[2] ?? fileURLToPath(new URL("../public", import.meta.url));
const ALLOWED = /\.(html|css|js|mjs|wasm|json|png|jpe?g|webp|svg|ico|ttf|otf|woff2?|txt|xml|webmanifest|frag|bin)$/;
const EXACT = new Set(["_headers", "_redirects", "assets/NOTICES"]);
/** I testi legali, che l'app e la pagina di iscrizione mostrano. */
const LEGAL = /^assets\/assets\/legal\/[a-z0-9_-]+\.md$/;
const FORBIDDEN_NAME = /(^|\/)(\.|node_modules\/)|backup|dump|admin-inviti|\.(map|symbols|sql|env|pem|key|log|bak|zip)$|package(-lock)?\.json$/i;
const SECRETS: [string, RegExp][] = [
  ["chiave segreta Supabase", /sb_secret_[A-Za-z0-9_-]{16,}/],
  ["chiave service_role", /eyJ[\w-]+\.[\w-]*c2VydmljZV9yb2xl[\w-]*\.[\w-]+/],
  ["chiave privata", /-----BEGIN [A-Z ]*PRIVATE KEY/],
  ["chiave Brevo", /xkeysib-[a-f0-9]{20,}/], ["chiave Resend", /\bre_[A-Za-z0-9]{8,}_[A-Za-z0-9]{12,}/],
  ["token GitHub", /\bgh[pousr]_[A-Za-z0-9]{30,}/], ["segreto degli inviti", /PK_SECRET\s*=|PkFAMILY::[^"'`\s]{12,}::/],
];

const problems: string[] = [];
const walk = (dir: string): void => {
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    const full = join(dir, entry.name), name = relative(root, full).replaceAll("\\", "/");
    if (entry.isDirectory()) { walk(full); continue; }
    if (!entry.isFile()) { problems.push(`${name}: collegamento o file speciale`); continue; }
    if (FORBIDDEN_NAME.test(name) || !(ALLOWED.test(name) || EXACT.has(name) || LEGAL.test(name))) problems.push(`${name}: file non ammesso nel sito`);
    const body = readFileSync(full, "latin1");
    for (const [what, pattern] of SECRETS) if (pattern.test(body)) problems.push(`${name}: contiene ${what}`);
  }
};
walk(root);
if (problems.length) { console.error(`Pubblicazione fermata:\n- ${problems.join("\n- ")}`); process.exit(1); }
console.log("public/: nessun file privato, nessun segreto");
