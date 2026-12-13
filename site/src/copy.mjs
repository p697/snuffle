// The site's languages and copy, shared by build.mjs and scripts/fonts.mjs.
import { readFileSync } from "node:fs";

// The site's languages; the others the app speaks will follow. English lives at the root; `hreflang` lists the codes
// search engines get for each page. `font` is the Google Fonts family for the headlines of scripts Sofia Sans Extra
// Condensed lacks, cut down to the characters they use.
export const languages = [
  { code: "en", path: "/", hreflang: ["en", "x-default"], og: "en_US" },
  { code: "zh-Hans", hreflang: ["zh-Hans", "zh-CN", "zh"], og: "zh_CN", font: "Noto Sans SC" },
].map((language) => ({
  path: `/${language.code.toLowerCase()}/`,
  hreflang: [language.code],
  ...language,
}));

export const loadCopy = (code) => JSON.parse(readFileSync(new URL(`./i18n/${code}.json`, import.meta.url), "utf8"));

// Every line set in the headline font, without the [highlighter] brackets.
export function displayLines(copy) {
  return [
    copy.hero.title, copy.charts.title, copy.data.title, Object.values(copy.data.groups).map((group) => group.title), copy.ask.title,
    copy.cat.title, copy.privacy.title, copy.privacy.rows.map(([word]) => word), copy.faq.title, copy.final.title,
  ].flat().map((line) => line.replace(/[[\]]/g, ""));
}
