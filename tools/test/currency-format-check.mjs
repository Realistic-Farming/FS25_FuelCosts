// currency-format-check.mjs - money texts in modDesc.xml carry no fixed currency sign.
//
// The game prints money in the currency the player chose (g_i18n:formatMoney, engine
// I18N.lua:403-413), so a translation must take the money as a "%s" and never write "$",
// "€" or "£" itself. The Lua tests cannot read files (no io.open in the runner), so this
// script holds modDesc.xml to what FC-currency-format_test.lua assumes:
//   1. every <text> value in every language: no currency sign next to a format specifier;
//   2. the money keys: the English specifiers are exactly the ones the code passes, and
//      every language has the same specifiers in the same order (string.format would
//      throw, or print a wrong value, on a mismatch).
//
// Usage: node currency-format-check.mjs   Exit: 0 = clean, 1 = a problem.
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { REPO_ROOT } from "./lib.mjs";

const MONEY_KEYS = {
  fc_notification_fill: ["%.0f", "%s"],
  fc_notification_month: ["%s", "%+.0f", "%%"],
};

const xml = readFileSync(join(REPO_ROOT, "modDesc.xml"), "utf8");
const specifiers = (s) => s.match(/%[-+0# ]*\d*(?:\.\d+)?[sdifgxXc%]/g) || [];
const SIGN_NEXT_TO_SPEC = /[$€£]\s*%[-+0# ]*\d*(?:\.\d+)?[dfgis]|%[-+0# ]*\d*(?:\.\d+)?[dfgis]\s*[$€£]/;

let problems = 0;
const fail = (msg) => { problems++; console.log("  FAIL " + msg); };

const texts = {};
for (const m of xml.matchAll(/<text name="([^"]+)">([\s\S]*?)<\/text>/g)) {
  const langs = {};
  for (const l of m[2].matchAll(/<([a-z]{2})>([\s\S]*?)<\/\1>/g)) langs[l[1]] = l[2];
  texts[m[1]] = langs;
}

let checked = 0;
for (const [key, langs] of Object.entries(texts)) {
  for (const [lang, value] of Object.entries(langs)) {
    checked++;
    if (SIGN_NEXT_TO_SPEC.test(value)) fail(`${key} <${lang}>: a fixed currency sign next to a number: ${value}`);
  }
}

for (const [key, want] of Object.entries(MONEY_KEYS)) {
  const langs = texts[key];
  if (!langs || !langs.en) { fail(`${key}: not in modDesc.xml`); continue; }
  const en = specifiers(langs.en);
  if (en.join(" ") !== want.join(" ")) fail(`${key} <en>: specifiers ${en.join(" ")} want ${want.join(" ")}`);
  const n = Object.keys(langs).length;
  if (n < 26) fail(`${key}: ${n} languages, want 26`);
  for (const [lang, value] of Object.entries(langs)) {
    const got = specifiers(value);
    if (got.join(" ") !== want.join(" ")) fail(`${key} <${lang}>: specifiers ${got.join(" ")} want ${want.join(" ")}`);
    if (/[$€£]/.test(value)) fail(`${key} <${lang}>: a currency sign in a money text: ${value}`);
  }
}

if (problems === 0) {
  console.log(`currency-format-check: PASS - ${checked} values, ${Object.keys(MONEY_KEYS).length} money keys, no fixed currency sign.`);
  process.exit(0);
}
console.log(`currency-format-check: FAIL - ${problems} problem(s).`);
process.exit(1);
