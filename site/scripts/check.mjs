// Run against the generated files, including cross-page links that a single-page build cannot validate.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { languages, loadCopy } from "../src/copy.mjs";
import { preferredLanguage } from "../src/language.mjs";

const codes = languages.map(({ code }) => code);
const catalog = JSON.parse(readFileSync("../ios/Snuffle/Localizable.xcstrings", "utf8"));
const app = new Set(Object.values(catalog.strings).flatMap(entry => Object.keys(entry.localizations ?? {})));
assert.deepEqual(new Set(codes), app);
for (const [tags, expected] of [
  [["nl", "ja-JP"], "ja"], [["en-US", "de"], "en"], [["zh-HK"], "zh-Hant"],
  [["zh-Hans-TW"], "zh-Hans"], [["zh-Hant-CN"], "zh-Hant"], [["zh-MO"], "zh-Hant"],
  [["zh"], "zh-Hans"], [["pt"], "pt-BR"], [["pt-AO"], "pt-PT"], [["es-MX"], "es-419"],
  [["es-ES"], "es"], [["es-419"], "es-419"], [["bad tag", "fr_CA"], "fr"], [[], "en"],
]) assert.equal(preferredLanguage(tags, codes), expected, tags.join(","));

const origin = "https://snuffle.ai";
const sitemap = readFileSync("dist/sitemap.xml", "utf8");
assert.equal(sitemap.match(/<loc>/g).length, 3 * languages.length);
const english = loadCopy("en");
function checkCopy(source, value, key) {
  if (typeof source === "string") {
    assert.equal(typeof value, "string", key);
    if (source) assert.ok(value.trim(), key);
  } else {
    if (key.endsWith(".title") && Array.isArray(source)) {
      assert.ok(Array.isArray(value) && value.length > 0 && value.every(line => line.trim()), key);
      return;
    }
    assert.deepEqual(Object.keys(value), Object.keys(source), key);
    for (const name of Object.keys(source)) checkCopy(source[name], value[name], key + "." + name);
  }
}

for (const language of languages) {
  const { code, path, rtl } = language;
  const copy = loadCopy(code);
  checkCopy(english, copy, code);
  for (const suffix of ["", "privacy/", "terms/"]) {
    const url = origin + path + suffix;
    const page = readFileSync("dist" + path + suffix + "index.html", "utf8");
    const entry = sitemap.split("<loc>" + url + "</loc>")[1]?.split("</url>")[0];
    assert.ok(entry && page.includes(`<link rel="canonical" href="${url}">`), url);
    assert.ok(page.includes(`<html lang="${code}" dir="${rtl ? "rtl" : "ltr"}"`), url);
    assert.ok(!page.includes("undefined") && !page.includes("�") && !page.includes("NaN") && !page.includes("noindex"), url);
    assert.ok(page.includes(`property="og:url" content="${url}"`), url);
    for (const other of languages) {
      assert.ok(page.includes(`href="${other.path}${suffix}" lang="${other.code}"`), url);
      for (const tag of other.hreflang) {
        const link = `rel="alternate" hreflang="${tag}" href="${origin}${other.path}${suffix}"`;
        assert.ok(page.includes(link) && entry.includes(link), url + " " + tag);
      }
    }
    if (!suffix) {
      const graph = JSON.parse(page.match(/<script type="application\/ld\+json">(.+?)<\/script>/)[1])["@graph"];
      const faq = graph.find(item => item["@type"] === "FAQPage");
      assert.equal(faq.inLanguage, code);
      assert.deepEqual(faq.mainEntity.map(item => item.name), copy.faq.items.map(item => item.q));
    }
  }
}
console.log("Checked all app languages, browser matching, page links, metadata and sitemap.");
