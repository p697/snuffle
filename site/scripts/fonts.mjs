// Fetches the headline fonts from Google Fonts into public/fonts/ and records them in src/fonts.json, so the site
// serves them itself (no third-party request, and it loads where Google is blocked).
//   - Sofia Sans Extra Condensed Black, whole, one file per script subset: Latin and Cyrillic headlines.
//   - For the other scripts, the language's `font` (src/copy.mjs) cut down to the characters its headlines use.
// It also records each font's advance widths, from its TrueType tables, so build.mjs can size headlines to fit.
// Rerun after changing a headline in those languages: `pnpm run fonts`. build.mjs fails when a headline has a
// character its font lacks. Files are named by content hash, so they can be cached forever.
import { createHash } from "node:crypto";
import { mkdirSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { displayLines, languages, loadCopy } from "../src/copy.mjs";

const dir = new URL("../public/fonts/", import.meta.url);
// Google serves woff2 only to browsers it recognises.
const agent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
const subsets = ["latin", "latin-ext", "cyrillic", "cyrillic-ext"];

async function get(url, as = "text", tries = 4, userAgent = agent) {
  try {
    const response = await fetch(url, { headers: { "User-Agent": userAgent } });
    if (!response.ok) throw new Error(`${response.status} ${url}`);
    return as === "text" ? await response.text() : Buffer.from(await response.arrayBuffer());
  } catch (error) {
    if (tries <= 1) throw error;
    await new Promise((resolve) => setTimeout(resolve, 1500));
    return get(url, as, tries - 1, userAgent);
  }
}

// @font-face blocks of a Google Fonts stylesheet: [{ subset, url, range }].
const faces = (css) => [...css.matchAll(/(?:\/\* ([\w-]+) \*\/\s*)?@font-face\s*{([^}]*)}/g)].map(([, subset, body]) => ({
  subset,
  url: body.match(/url\((https:[^)]+)\)/)[1],
  range: body.match(/unicode-range:\s*([^;]+);/)?.[1].trim(),
}));

// Google serves TrueType to clients it does not recognise; the advance widths come from its tables.
const truetype = async (css) => get(faces(await get(css, "text", 4, ""))[0].url, "binary");

// Code point → glyph id, from the cmap's format 12 or format 4 subtable.
function glyphs(font, cmap) {
  const tables = Array.from({ length: font.readUInt16BE(cmap + 2) }, (_, i) => cmap + font.readUInt32BE(cmap + 8 + i * 8));
  const map = new Map();
  const long = tables.find((at) => font.readUInt16BE(at) === 12);
  if (long) {
    for (let group = 0; group < font.readUInt32BE(long + 12); group++) {
      const at = long + 16 + group * 12;
      for (let code = font.readUInt32BE(at); code <= font.readUInt32BE(at + 4); code++) map.set(code, font.readUInt32BE(at + 8) + code - font.readUInt32BE(at));
    }
    return map;
  }
  const short = tables.find((at) => font.readUInt16BE(at) === 4);
  const count = font.readUInt16BE(short + 6) / 2;
  const ends = short + 14, starts = ends + count * 2 + 2, deltas = starts + count * 2, offsets = deltas + count * 2;
  for (let segment = 0; segment < count; segment++) {
    const [start, end] = [font.readUInt16BE(starts + segment * 2), font.readUInt16BE(ends + segment * 2)];
    const [delta, offset] = [font.readUInt16BE(deltas + segment * 2), font.readUInt16BE(offsets + segment * 2)];
    for (let code = start; code <= end && code !== 0xffff; code++) {
      const glyph = offset ? font.readUInt16BE(offsets + segment * 2 + offset + (code - start) * 2) : code;
      if (glyph) map.set(code, (glyph + delta) & 0xffff);
    }
  }
  return map;
}

// Character → advance width in em, for every character the font maps.
function advances(font) {
  const table = Object.fromEntries(Array.from({ length: font.readUInt16BE(4) }, (_, i) =>
    [font.toString("latin1", 12 + i * 16, 16 + i * 16), font.readUInt32BE(20 + i * 16)]));
  const em = font.readUInt16BE(table.head + 18);
  const metrics = font.readUInt16BE(table.hhea + 34);
  const width = (glyph) => font.readUInt16BE(table.hmtx + 4 * Math.min(glyph, metrics - 1));
  return Object.fromEntries([...glyphs(font, table.cmap)].filter(([, glyph]) => glyph)
    .map(([code, glyph]) => [String.fromCodePoint(code), Math.round((width(glyph) / em) * 1000) / 1000]));
}

async function save(name, url) {
  const data = await get(url, "binary");
  const file = `${name}.${createHash("sha256").update(data).digest("hex").slice(0, 8)}.woff2`;
  writeFileSync(new URL(file, dir), data);
  return `fonts/${file}`;
}

mkdirSync(dir, { recursive: true });
for (const file of readdirSync(dir)) if (file.endsWith(".woff2")) rmSync(new URL(file, dir));

const fonts = { sofia: [], native: {}, advances: {} };
const sofiaCss = "https://fonts.googleapis.com/css2?family=Sofia+Sans+Extra+Condensed:wght@900";
const sofia = faces(await get(sofiaCss));
for (const subset of subsets) {
  const face = sofia.find((candidate) => candidate.subset === subset);
  fonts.sofia.push({ file: await save(`sofia-${subset}`, face.url), range: face.range });
}
fonts.advances.sofia = advances(await truetype(sofiaCss));

for (const language of languages.filter((candidate) => candidate.font)) {
  const chars = [...new Set(displayLines(loadCopy(language.code)).join("").replace(/\s/g, ""))].sort().join("");
  const family = language.font.replace(/ /g, "+");
  const css = `https://fonts.googleapis.com/css2?family=${family}:wght@900&text=${encodeURIComponent(chars + " ")}`;
  const [face] = faces(await get(css));
  fonts.native[language.code] = { family: language.font, file: await save(`display-${language.code.toLowerCase()}`, face.url) };
  fonts.advances[language.code] = advances(await truetype(css));
}

// One line per font's advance table keeps the file readable.
const { advances: widths, ...files } = fonts;
const table = Object.entries(widths).map(([key, value]) => `    ${JSON.stringify(key)}: ${JSON.stringify(value)}`).join(",\n");
writeFileSync(new URL("../src/fonts.json", import.meta.url), `${JSON.stringify(files, null, 2).slice(0, -2)},\n  "advances": {\n${table}\n  }\n}\n`);
console.log(`${fonts.sofia.length} Sofia subsets, ${Object.keys(fonts.native).length} cut-down fonts`);
