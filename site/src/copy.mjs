// The site's languages and copy, shared by build.mjs and scripts/fonts.mjs.
import { readFileSync } from "node:fs";

// The app's 19 languages. English lives at the root; `hreflang` lists the codes search engines get for each page
// (Google takes no "419", so Latin American Spanish is plain "es" and Spain's is "es-ES"). `font` is the Google Fonts
// family for the headlines of scripts Sofia Sans Extra Condensed lacks, cut down to the characters they use; `tall`
// scripts need more line height.
export const languages = [
  { code: "en", path: "/", hreflang: ["en", "x-default"], og: "en_US" },
  { code: "zh-Hans", hreflang: ["zh-Hans", "zh-CN"], og: "zh_CN", font: "Noto Sans SC" },
  { code: "zh-Hant", hreflang: ["zh-Hant", "zh-TW", "zh-HK"], og: "zh_TW", font: "Noto Sans TC" },
  { code: "ja", og: "ja_JP", font: "Noto Sans JP" },
  { code: "ko", og: "ko_KR", font: "Noto Sans KR" },
  { code: "de", og: "de_DE" },
  { code: "es", hreflang: ["es-ES"], og: "es_ES" },
  { code: "es-419", hreflang: ["es"], og: "es_LA" },
  { code: "fr", og: "fr_FR" },
  { code: "it", og: "it_IT" },
  { code: "pt-BR", hreflang: ["pt-BR", "pt"], og: "pt_BR" },
  { code: "pt-PT", og: "pt_PT" },
  { code: "ru", og: "ru_RU" },
  { code: "uk", og: "uk_UA" },
  { code: "tr", og: "tr_TR" },
  { code: "vi", og: "vi_VN", font: "Saira Extra Condensed" },
  { code: "th", og: "th_TH", font: "Noto Sans Thai", tall: true },
  { code: "hi", og: "hi_IN", font: "Noto Sans Devanagari", tall: true },
  { code: "ar", og: "ar_AR", font: "Noto Sans Arabic", tall: true, rtl: true },
].map((language) => ({
  path: `/${language.code.toLowerCase()}/`,
  hreflang: [language.code],
  ...language,
}));

export const loadCopy = (code) => JSON.parse(readFileSync(new URL(`./i18n/${code}.json`, import.meta.url), "utf8"));

// Every line set in the headline font, without the [highlighter] brackets.
export function displayLines(copy) {
  const { features: f } = copy;
  return [
    copy.hero.title, copy.refresh.title, copy.connect.title, f.revenue.title, f.stores.title, f.widgets.title,
    copy.privacy.title, copy.privacy.rows.map(([word]) => word), copy.faq.title, copy.final.title,
  ].flat().map((line) => line.replace(/[[\]]/g, ""));
}
