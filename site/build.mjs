// Builds snuffle.ai into dist/: everything in public/, a home page per language from src/i18n/<code>.json, the legal
// pages from src/pages/, the 404 page, sitemap.xml and llms.txt. No dependencies.
//   node build.mjs        the site
//   node build.mjs --og   only the social preview cards, into .og/<code>.html, for scripts/media.sh to photograph
import { createHash } from "node:crypto";
import { cpSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { displayLines, languages, loadCopy } from "./src/copy.mjs";

const origin = "https://snuffle.ai";
const repo = "https://github.com/p697/snuffle";
const email = "support@snuffle.ai";
// Store pages, once the app is live there; until then the badges say "coming soon", and iPhones join the public
// TestFlight beta instead of the App Store. Computers show both as QR codes, from scripts/qr.sh (README "Launch").
const stores = { appStore: null, googlePlay: null };
const beta = { invite: "https://testflight.apple.com/join/hsM92JCh", testFlight: "https://apps.apple.com/app/testflight/id899247664" };

const site = new URL("./", import.meta.url);
const out = new URL("dist/", site);
const fonts = JSON.parse(readFileSync(new URL("src/fonts.json", site), "utf8"));
const copies = Object.fromEntries(languages.map((language) => [language.code, loadCopy(language.code)]));
const en = copies.en;
const english = languages[0];
const chinese = languages.find((language) => language.code === "zh-Hans");

const esc = (text) => String(text).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
// "[words]" in a title are drawn with the highlighter.
const marked = (text) => esc(text).replace(/\[([^\]]+)\]/g, "<mark>$1</mark>");

// ---------------------------------------------------------------------------------------------------------------
// Assets: URLs carry a hash of the file, so _headers can let browsers keep them for a year.

const assets = new Map();
function asset(path) {
  if (!assets.has(path)) {
    const data = readFileSync(new URL(`public/${path}`, site));
    assets.set(path, { url: `/${path}?v=${createHash("sha256").update(data).digest("hex").slice(0, 8)}`, data });
  }
  return assets.get(path);
}

// Width and height of a WebP or PNG.
function size(path) {
  const { data } = asset(path);
  if (data.toString("ascii", 1, 4) === "PNG") return [data.readUInt32BE(16), data.readUInt32BE(20)];
  const chunk = data.toString("ascii", 12, 16);
  if (chunk === "VP8X") return [data.readUIntLE(24, 3) + 1, data.readUIntLE(27, 3) + 1];
  if (chunk === "VP8L") {
    const bits = data.readUInt32LE(21);
    return [(bits & 0x3fff) + 1, ((bits >> 14) & 0x3fff) + 1];
  }
  return [data.readUInt16LE(26) & 0x3fff, data.readUInt16LE(28) & 0x3fff];
}

// `eager` is for the first screen; `lazy: false` for an image that waits clipped away (lazy loading skips those).
function img(path, alt, { eager = false, lazy = !eager, className = "" } = {}) {
  const [width, height] = size(path);
  const loading = eager ? 'fetchpriority="high"' : lazy ? 'loading="lazy"' : "";
  return `<img${className ? ` class="${className}"` : ""} src="${asset(path).url}" width="${width}" height="${height}" alt="${esc(alt)}" ${loading} decoding="async">`;
}

// ---------------------------------------------------------------------------------------------------------------
// Headlines: each line is a block, sized so the longest line fills its container (container query units), from its
// width in em: the font's advance widths (src/fonts.json) plus letter spacing and highlighter padding (site.css).
// Latin kerning leaves a little slack; CJK fonts have none, so their lines get a wider margin. Arabic letters join
// into forms 8–33% narrower than the isolated ones the table holds; taking the smallest saving keeps every line on
// one row. Lines that still run over (at the minimum font size) wrap instead of overflowing.

function scriptOf(language) {
  if (!language.font) return "sofia";
  return language.code === "vi" ? "saira" : "native";
}

const spacing = { sofia: -0.003, saira: -0.003, native: -0.02 };
function emOf(lines, language) {
  const script = scriptOf(language);
  const widths = fonts.advances[language.font ? language.code : "sofia"];
  const tracking = language.tall ? 0 : spacing[script];
  const marks = script === "native" ? 0.08 : 0.12;
  const scale = (script === "native" ? 1.04 : 1.02) * (language.code === "ar" ? 0.92 : 1);
  return scale * Math.max(...[lines].flat().map((line) => {
    const chars = [...line.replace(/[[\]]/g, "")];
    const highlights = (line.match(/\[/g) ?? []).length;
    return chars.reduce((sum, char) => sum + widths[char] + tracking, 0) + highlights * marks;
  }));
}

// `em` overrides the width to fit, so a set of headlines can share one size.
function title(tag, lines, language, className, em = emOf(lines, language)) {
  const list = [lines].flat();
  return `<${tag} class="display ${className}" style="--em:${em.toFixed(3)}">${list.map((line) => `<span>${marked(line)}</span>`).join(" ")}</${tag}>`;
}

// ---------------------------------------------------------------------------------------------------------------
// Pieces drawn from the app: the phone, the cat (CatGeometry.swift's 120 × 99 grid), the refresh arrow, platform logos.

const phone = (screen, extra = "") => `<div class="phone"><div class="screen">${screen}<span class="island"></span></div>${extra}</div>`;

// The cat's head on CatGeometry.swift's 120 × 99 grid. `eyes`: "open", "happy", "sleep", or "all" (each in its own group,
// for site.js to switch between). `look` moves the pupils and `squint` shortens them. `sniff` and `jump` add scent and
// motion lines.
function catHead({ eyes = "open", look = [0, 0], squint = false, sniff = false, jump = false } = {}) {
  const pupils = `<g class="pupils">${[40, 80].map((x) => `<ellipse cx="${x + look[0]}" cy="${61 + look[1]}" rx="2.5" ry="${squint ? 4.8 : 6.6}" fill="#121210"/>`).join("")}</g>`;
  const open = `${[40, 80].map((x) => `<rect x="${x - 7.5}" y="50.5" width="15" height="21" rx="7.5" fill="var(--yellow)"/>`).join("")}${pupils}`;
  const arcs = (d) => `<path d="${d}" fill="none" stroke="var(--yellow)" stroke-width="4.5" stroke-linecap="round"/>`;
  const happy = arcs("M33.5 64Q40 53 46.5 64M73.5 64Q80 53 86.5 64");
  const sleep = arcs("M33.5 62Q40 67 46.5 62M73.5 62Q80 67 86.5 62");
  const face = { open, happy, sleep, all: `<g class="eyes-open">${open}</g><g class="eyes-happy">${happy}</g><g class="eyes-sleep">${sleep}</g>` }[eyes];
  const lines = (className, d, width) => `<path class="${className}" d="${d}" fill="none" stroke="var(--cat)" stroke-width="${width}" stroke-linecap="round"/>`;
  const ear = "M17 54C15.5 40 17.5 25 22 15C24.2 10 29.2 9.2 32.6 12.4C40.5 19.8 48 27.5 54 35Z";
  return `<svg class="cat-head" viewBox="0 0 120 99" aria-hidden="true">
    <g fill="var(--cat)" stroke="var(--cat-line, var(--cat))" stroke-linejoin="round"><g stroke-width="5"><path d="${ear}"/><path d="${ear}" transform="matrix(-1 0 0 1 120 0)"/></g><path stroke-width="4" d="M50 30H70A40 28 0 0 1 110 58V64C110 85.78 93 97 60 97C27 97 10 85.78 10 64V58A40 28 0 0 1 50 30Z"/></g>
    ${face}${sniff ? lines("scent", "M2 53Q-2 58 2 63M-5 49Q-11 58-5 67M118 53Q122 58 118 63M125 49Q131 58 125 67", 3) : ""}${jump ? lines("spring", "M-6 6L2 12M8-6L10 4M126 6L118 12M112-6L110 4", 3.5) : ""}<path class="nose" d="M55.5 75H64.5L60 80.5Z" fill="var(--yellow)" stroke="var(--yellow)" stroke-width="1.6" stroke-linejoin="round"/></svg>`;
}

const paws = `<span class="paws" aria-hidden="true"><span class="paw"></span><span class="paw"></span></span>`;
// A cat looking over the top edge of whatever it is placed on; style sets its size, place and paw outline.
const peek = (className, options) => `<div class="peek ${className}">${catHead(options)}${paws}</div>`;

// The page's one cat, for site.js to clone: the head with every face and what it shows with them, and the paws as a
// layer of their own, so they can hold the front of an edge the head sits behind (the refresh button).
const catTemplate = () => `<template id="cat">
  <div class="peek actor" aria-hidden="true">${catHead({ eyes: "all", sniff: true, jump: true })}<span class="dots"><i></i><i></i><i></i></span><span class="zz">z<small>z</small></span><span class="heart">${icons.heart}</span></div>
  <div class="peek actor actor-paws" aria-hidden="true">${paws}</div>
</template>`;

// RefreshButton.swift: the 24pt arrow (its arc trimmed for progress while spinning) and the tick it morphs into.
const refreshArrow = `<svg class="push-arrow" viewBox="0 0 24 24" aria-hidden="true"><path class="push-arc" pathLength="100" d="M20 12A8 8 0 1 1 17.66 6.34"/><path d="M20 4V8H16"/></svg><svg class="push-tick" viewBox="0 0 24 24" aria-hidden="true"><path d="M7 12.5L10.5 16L17.5 8.5"/></svg>`;
const platforms = {
  posthog: { name: "PostHog", logo: "media/logos/posthog.svg" },
  revenuecat: { name: "RevenueCat", logo: "media/logos/revenuecat.svg" },
  stripe: { name: "Stripe", logo: "media/logos/stripe.svg" },
  appstore: { name: "App Store", logo: "media/logos/appstore.webp" },
  googleplay: { name: "Google Play", logo: "media/logos/googleplay.webp" },
  github: { name: "GitHub", logo: "media/logos/github.svg" },
  linear: { name: "Linear", logo: "media/logos/linear.svg" },
};
const logo = (key) => platforms[key].logo;

// Line icons, drawn in the yellow of the dark sections (site.css).
const line = (paths) => `<svg viewBox="0 0 24 24" aria-hidden="true">${paths}</svg>`;
const icons = {
  apple: `<svg viewBox="-1 -0.5 26 26" aria-hidden="true"><path fill="currentColor" d="M12.152 6.896c-.948 0-2.415-1.078-3.96-1.04-2.04.027-3.91 1.183-4.961 3.014-2.117 3.675-.546 9.103 1.519 12.09 1.013 1.454 2.208 3.09 3.792 3.039 1.52-.065 2.09-.987 3.935-.987 1.831 0 2.35.987 3.96.948 1.637-.026 2.676-1.48 3.676-2.948 1.156-1.688 1.636-3.325 1.662-3.415-.039-.013-3.182-1.221-3.22-4.857-.026-3.04 2.48-4.494 2.597-4.559-1.429-2.09-3.623-2.324-4.39-2.376-2-.156-3.675 1.09-4.61 1.09zM15.53 3.83c.843-1.012 1.4-2.427 1.245-3.83-1.207.052-2.662.805-3.532 1.818-.78.896-1.454 2.338-1.273 3.714 1.338.104 2.715-.688 3.559-1.701"/></svg>`,
  github: `<svg viewBox="0 0 16 16" aria-hidden="true"><path fill="currentColor" d="M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27.68 0 1.36.09 2 .27 1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.01 8.01 0 0 0 16 8c0-4.42-3.58-8-8-8Z"/></svg>`,
  globe: line(`<circle cx="12" cy="12" r="9"/><path d="M3 12H21M12 3C14.5 5.6 15.7 8.6 15.7 12S14.5 18.4 12 21C9.5 18.4 8.3 15.4 8.3 12S9.5 5.6 12 3Z"/>`),
  arrow: line(`<path d="M7 17L17 7M8 7H17V16"/>`),
  down: line(`<path d="M12 4V19M6 13L12 19L18 13"/>`),
  next: line(`<path d="M4 12H19M13 6L19 12L13 18"/>`),
  dashboards: line(`<rect x="3.5" y="3.5" width="7" height="9" rx="1.5"/><rect x="13.5" y="3.5" width="7" height="5" rx="1.5"/><rect x="13.5" y="11.5" width="7" height="9" rx="1.5"/><rect x="3.5" y="15.5" width="7" height="5" rx="1.5"/>`),
  // Open source, direct to each platform, keys on device: code brackets, an arrow, a phone.
  trust: [
    `<path d="M8 7L3 12L8 17M16 7L21 12L16 17M13.5 4.5L10.5 19.5"/>`,
    `<path d="M3.5 12H20.5M14 5.5L20.5 12L14 18.5"/>`,
    `<path d="M6.5 5.3A2.8 2.8 0 0 1 9.3 2.5H14.7A2.8 2.8 0 0 1 17.5 5.3V18.7A2.8 2.8 0 0 1 14.7 21.5H9.3A2.8 2.8 0 0 1 6.5 18.7Z"/><path d="M10.5 5.5H13.5"/>`,
  ].map(line),
  // What 问问 does, in copy.ask.skills order: a chart, a reply, code, an edit, a bulb, a clock.
  skills: [
    `<path d="M4 20V10M9 20V5M14 20V13M19 20V8"/>`,
    `<path d="M4 5H20V16H9L4 20Z"/><path d="M8 9.5H16M8 12.5H13"/>`,
    `<path d="M8 7L3 12L8 17M16 7L21 12L16 17M14 4L10 20"/>`,
    `<path d="M4 7H14M4 12H10M4 17H8"/><path d="M13 19L14 15L19.5 9.5A1.4 1.4 0 0 1 21.5 11.5L16 17Z"/>`,
    `<path d="M12 3.5C8 3.5 5.5 6.3 5.5 9.6C5.5 12 6.8 13.4 8 14.6V18H16V14.6C17.2 13.4 18.5 12 18.5 9.6C18.5 6.3 16 3.5 12 3.5Z"/><path d="M9.5 21H14.5"/>`,
    `<circle cx="12" cy="13" r="7.5"/><path d="M12 9V13L14.5 15M9.5 2.5H14.5"/>`,
  ].map(line),
  heart: `<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 20.5C7 16.6 3.5 13.6 3.5 9.6C3.5 7 5.4 5 7.9 5C9.6 5 11.1 6 12 7.4C12.9 6 14.4 5 16.1 5C18.6 5 20.5 7 20.5 9.6C20.5 13.6 17 16.6 12 20.5Z"/></svg>`,
  // The cat's moods, in copy.cat.moods order: scent, a jump, looking around, reading, a nap, a heart.
  moods: [
    `<path d="M8.5 8Q6 12 8.5 16M4.5 5Q-0.5 12 4.5 19M15.5 8Q18 12 15.5 16M19.5 5Q24.5 12 19.5 19"/>`,
    `<path d="M12 19V5M6.5 10.5L12 5L17.5 10.5M5 21H19"/>`,
    `<rect x="2.5" y="6.5" width="19" height="11" rx="5.5"/><path d="M8 12H8.01M12 12H12.01M16 12H16.01" stroke-width="3"/>`,
    `<path d="M4 6.5H20M4 11.5H20M4 16.5H13"/>`,
    `<path d="M4 6H11L4 14H11M14 12H20L14 19H20"/>`,
    `<path d="M12 20.5C7 16.6 3.5 13.6 3.5 9.6C3.5 7 5.4 5 7.9 5C9.6 5 11.1 6 12 7.4C12.9 6 14.4 5 16.1 5C18.6 5 20.5 7 20.5 9.6C20.5 13.6 17 16.6 12 20.5Z"/>`,
  ].map(line),
};

// ---------------------------------------------------------------------------------------------------------------
// Fonts: Sofia Sans Extra Condensed for Latin and Cyrillic headlines, a cut-down font for other scripts. Fail the
// build when a headline needs a character its font lacks.

for (const language of languages) {
  const chars = [...new Set(displayLines(copies[language.code]).join(""))];
  const widths = fonts.advances[language.font ? language.code : "sofia"] ?? {};
  const missing = chars.filter((char) => !(char in widths));
  const native = fonts.native[language.code];
  if (native && native.family !== language.font) missing.push(`(fonts.json has ${native.family})`);
  if (missing.length) throw new Error(`${language.code}: headline font lacks ${missing.join(" ")}; run pnpm run fonts`);
}

function fontFaces(language) {
  const sofia = fonts.sofia.map(({ file, range }) =>
    `@font-face{font-family:Display;src:url(${asset(file).url}) format("woff2");font-weight:900;font-display:swap;unicode-range:${range}}`);
  const native = fonts.native[language.code];
  const own = native ? [`@font-face{font-family:"Display ${esc(language.code)}";src:url(${asset(native.file).url}) format("woff2");font-weight:900;font-display:swap}`] : [];
  const family = native ? `"Display ${esc(language.code)}", Display` : "Display";
  return [...sofia, ...own, `:root{--display:${family},var(--text)}`].join("\n");
}

function preloads(language) {
  const native = fonts.native[language.code];
  const cyrillic = ["ru", "uk"].includes(language.code);
  const files = native ? [native.file] : [fonts.sofia[cyrillic ? 2 : 0].file];
  if (native && language.code !== "vi") files.push(fonts.sofia[0].file);
  return files.map((file) => `<link rel="preload" href="${asset(file).url}" as="font" type="font/woff2" crossorigin>`).join("\n");
}

// ---------------------------------------------------------------------------------------------------------------
// Shared page parts.

const url = (language) => origin + language.path;
const media = (language, name) => `media/${language.code.toLowerCase()}/${name}.webp`;

// Until the App Store page is up, the iPhone badge is the TestFlight invite, paired with the Apple mark.
function badges(copy) {
  const badge = (mark, note, name, href) => {
    const inner = `${mark}<span><small>${esc(note)}</small><b>${name}</b></span>`;
    return href ? `<a class="store" href="${esc(href)}">${inner}</a>` : `<span class="store soon">${inner}</span>`;
  };
  const image = (icon) => `<img src="${asset(icon).url}" width="28" height="28" alt="">`;
  const iPhone = stores.appStore ? badge(image(logo("appstore")), "", "App Store", stores.appStore)
    : badge(icons.apple, copy.download.beta, "TestFlight", beta.invite);
  return `<div class="stores">${iPhone}${badge(image(logo("googleplay")), stores.googlePlay ? "" : copy.download.soon, "Google Play", stores.googlePlay)}</div>`;
}

// A QR code for visitors on a computer to scan with their iPhone: the invite, marked with the app's icon, or TestFlight
// on the App Store, marked with the App Store's (codes are encoded at level H, which survives the icon).
const qr = (name, icon) => `<span class="qr on-desk"><img src="${asset(`media/qr-${name}.svg`).url}" width="148" height="148" alt=""><img class="qr-icon" src="${asset(icon).url}" width="40" height="40" alt=""></span>`;
const inviteCode = () => qr("invite", "apple-touch-icon.png");

// Under the hero's badges: the code to scan on a computer, and a way to the steps below.
const scan = (copy) => stores.appStore ? "" : `<div class="scan">${inviteCode()}<p><b class="on-desk">${esc(copy.download.scan)}</b><a href="#join">${esc(copy.download.how)}${icons.down}</a></p></div>`;

// The three steps into the TestFlight beta; the first two are QR codes on a computer and links on a phone.
function join(copy) {
  if (stores.appStore) return "";
  const { get, open, install, note } = copy.join;
  const link = (href, label) => `<a class="step-link" href="${esc(href)}">${esc(label)}${icons.arrow}</a>`;
  const step = (index, [name, what], extra = "") => `<li class="step"><span class="step-n">${index}</span><b>${esc(name)}</b>${what}${extra}</li>`;
  return `<div class="join-wrap" id="join">
    <h3 class="join-title">${esc(copy.join.title)}</h3>
    <ol class="join">
      ${step(1, [get[0], `<span class="step-note on-desk">${esc(get[3])}</span><span class="step-note on-phone">${esc(get[1])}</span>`],
        `${qr("testflight", logo("appstore"))}<span class="on-phone">${link(beta.testFlight, get[2])}</span>`)}
      ${step(2, [open[0], `<span class="step-note on-desk">${esc(open[1])}</span><span class="step-note on-phone">${esc(open[2])}</span>`],
        `${inviteCode()}<span class="on-phone">${link(beta.invite, open[3])}</span>`)}
      ${step(3, [install[0], `<span class="step-note">${esc(install[1])}</span>`],
        `<span class="taps" aria-hidden="true"><span>${esc(install[2])}</span>${icons.next}<span>${esc(install[3])}</span></span>`)}
    </ol>
    <p class="join-note">${esc(note)}</p>
    </div>`;
}

const brand = (href, label = "Snuffle") =>
  `<a class="brand" href="${href}"><img src="${asset("apple-touch-icon.png").url}" width="40" height="40" alt=""><span>${esc(label)}</span></a>`;

// The site's other language: each page links its version there.
const otherOf = (language) => (language === english ? chinese : english);
const switcher = (language, href) =>
  `<a class="switch" href="${href}" hreflang="${language.code}" lang="${language.code}" data-lang="${language.code}">${icons.globe}<span>${esc(copies[language.code].name)}</span></a>`;

function footer(copy, language) {
  const home = language.path;
  return `<footer class="foot">
  <div class="wrap foot-row">
    ${brand(home)}
    <nav class="foot-links">
      <a href="${language.path}privacy/">${esc(copy.footer.privacy)}</a>
      <a href="${language.path}terms/">${esc(copy.footer.terms)}</a>
      <a href="${repo}">GitHub</a>
      <a href="mailto:${email}">${esc(copy.footer.contact)}</a>
    </nav>
    <p class="copyright">© 2026 Snuffle</p>
  </div>
</footer>`;
}

// English pages at the root: send a first visit to the visitor's language, and from then on to the one they picked.
// `to` is a JavaScript function from that language's code to the page to open, or to false to stay.
const redirect = (to) => `<script>(function(){try{var s=localStorage.getItem("lang"),c=${JSON.stringify(languages.map((l) => l.code))},p=s;if(!p)for(var t of navigator.languages||[navigator.language]){t=t.toLowerCase();var b=t.split("-")[0];p=b==="zh"?"zh-Hans":c.indexOf(b)>=0?b:null;if(p)break}var u=p&&c.indexOf(p)>=0&&(${to})(p);if(u)location.replace(u)}catch(e){}})()</script>`;


// [hreflang, URL] pairs: a page's versions in other languages.
const homeAlternates = languages.flatMap((language) => language.hreflang.map((code) => [code, url(language)]));
const legalAlternates = (name) => languages.filter((language) => language === english || language.code.startsWith("zh"))
  .flatMap((language) => language.hreflang.map((code) => [code, `${origin}${language.path}${name}/`]));

function head(language, copy, { title, description, path = language.path, noindex = false, alternates = homeAlternates, script = "", og = true }) {
  const canonical = origin + path;
  const links = alternates.map(([code, href]) => `<link rel="alternate" hreflang="${code}" href="${href}">`).join("\n");
  const image = `${origin}${asset(`media/og/${language.code.toLowerCase()}.jpg`).url}`;
  const social = og ? `<meta property="og:type" content="website">
<meta property="og:site_name" content="Snuffle">
<meta property="og:title" content="${esc(title)}">
<meta property="og:description" content="${esc(description)}">
<meta property="og:url" content="${canonical}">
<meta property="og:image" content="${image}">
<meta property="og:image:width" content="1200">
<meta property="og:image:height" content="630">
<meta property="og:image:alt" content="${esc(copy.alt.overview)}">
<meta property="og:locale" content="${language.og}">
${languages.filter((other) => other !== language).map((other) => `<meta property="og:locale:alternate" content="${other.og}">`).join("\n")}
<meta name="twitter:card" content="summary_large_image">` : "";
  return `<!doctype html>
<html lang="${language.code}" dir="${language.rtl ? "rtl" : "ltr"}" data-script="${scriptOf(language)}"${language.tall ? " data-tall" : ""}>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
${script}
<title>${esc(title)}</title>
<meta name="description" content="${esc(description)}">
${noindex ? '<meta name="robots" content="noindex">' : `<link rel="canonical" href="${canonical}">`}
${links}
${social}
<meta name="theme-color" content="#FFDD33">
<link rel="icon" href="${asset("favicon.png").url}" type="image/png">
<link rel="icon" href="${asset("icon-dark.png").url}" type="image/png" media="(prefers-color-scheme: dark)">
<link rel="apple-touch-icon" href="${asset("apple-touch-icon.png").url}">
${preloads(language)}
<style>${fontFaces(language)}</style>
<link rel="stylesheet" href="${asset("site.css").url}">`;
}

// ---------------------------------------------------------------------------------------------------------------
// The home page.

function structuredData(language, copy) {
  const page = url(language);
  const shots = ["ask", "overview", "after", "reviews", "change", "project", "revenue", "regions", "work"].map((name) => origin + asset(media(language, name)).url);
  return {
    "@context": "https://schema.org",
    "@graph": [
      { "@type": "Organization", "@id": `${origin}/#org`, name: "Snuffle", url: `${origin}/`, email, logo: `${origin}/apple-touch-icon.png`, sameAs: [repo] },
      { "@type": "WebSite", "@id": `${origin}/#site`, name: "Snuffle", url: `${origin}/`, publisher: { "@id": `${origin}/#org` }, inLanguage: languages.map((other) => other.code) },
      {
        "@type": "MobileApplication",
        "@id": `${origin}/#app`,
        name: "Snuffle",
        alternateName: "Snuffle: App Metrics & Reviews",
        description: copy.meta.description,
        url: page,
        inLanguage: language.code,
        operatingSystem: "iOS, Android",
        applicationCategory: "DeveloperApplication",
        applicationSubCategory: "Analytics",
        isAccessibleForFree: true,
        offers: { "@type": "Offer", price: 0, priceCurrency: "USD" },
        installUrl: stores.appStore ?? beta.invite,
        image: `${origin}/apple-touch-icon.png`,
        screenshot: shots,
        featureList: [copy.hero.sub, copy.data.sub, copy.ask.sub, ...copy.ask.skills.map(([name, note]) => `${name}: ${note}`), copy.cat.sub, copy.privacy.sub],
        publisher: { "@id": `${origin}/#org` },
        sameAs: [repo, ...Object.values(stores).filter(Boolean)],
      },
      {
        "@type": "FAQPage",
        url: page,
        inLanguage: language.code,
        mainEntity: copy.faq.items.map(({ q, a }) => ({ "@type": "Question", name: q, acceptedAnswer: { "@type": "Answer", text: a } })),
      },
    ],
  };
}

// Interactive overview phone inside the refresh section: mirrors HomeView, ProjectCard, ToDoCard, Odometer,
// Highlighter, DeltaChip, DayBars, RefreshLift and TabBar from the iOS app.
function refreshDemo(copy) {
  const d = copy.cat.demo;
  const sub = (tpl, val) => esc(tpl.replace("{n}", val));
  const bars = (heights, hotKey = "") =>
    `<span class="d-bars"${hotKey ? ` data-bars="${hotKey}"` : ""}>${heights.map((h, i) => `<i style="--h:${h}%"${i === heights.length - 1 ? ' class="d-bar-last"' : ""}></i>`).join("")}</span>`;
  const odo = (key, val, cls = "") => `<span class="odo${cls ? ` ${cls}` : ""}" data-k="${key}" data-val="${esc(val)}">${esc(val)}</span>`;
  const trace = `<svg class="d-trace" aria-hidden="true"><rect class="d-trace-line" x="1.5" y="1.5" pathLength="100"/></svg>`;
  const sIcon = {
    globe: `<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="8.5"/><path d="M3.5 12H20.5M12 3.5C14.4 6 15.6 8.8 15.6 12S14.4 18 12 20.5C9.6 18 8.4 15.2 8.4 12S9.6 6 12 3.5Z"/></svg>`,
    puzzle: `<svg viewBox="0 0 24 24"><path d="M10 4.5A2 2 0 1 1 14 4.5H17.5A1.5 1.5 0 0 1 19 6V9.5A2 2 0 1 1 19 13.5V17.5A1.5 1.5 0 0 1 17.5 19H6.5A1.5 1.5 0 0 1 5 17.5V13.5A2 2 0 1 0 5 9.5V6A1.5 1.5 0 0 1 6.5 4.5Z"/></svg>`,
    phone: `<svg viewBox="0 0 24 24"><rect x="7" y="3" width="10" height="18" rx="2.2"/><path d="M10.5 6H13.5"/></svg>`,
    gear: `<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="3.2"/><path d="M19.4 15a1.65 1.65 0 0 0 .33 1.82l.06.06a2 2 0 1 1-2.83 2.83l-.06-.06a1.65 1.65 0 0 0-1.82-.33 1.65 1.65 0 0 0-1 1.51V21a2 2 0 1 1-4 0v-.09a1.65 1.65 0 0 0-1-1.51 1.65 1.65 0 0 0-1.82.33l-.06.06a2 2 0 1 1-2.83-2.83l.06-.06a1.65 1.65 0 0 0 .33-1.82 1.65 1.65 0 0 0-1.51-1H3a2 2 0 1 1 0-4h.09a1.65 1.65 0 0 0 1.51-1 1.65 1.65 0 0 0-.33-1.82l-.06-.06a2 2 0 1 1 2.83-2.83l.06.06a1.65 1.65 0 0 0 1.82.33h.08a1.65 1.65 0 0 0 1-1.51V3a2 2 0 1 1 4 0v.09a1.65 1.65 0 0 0 1 1.51 1.65 1.65 0 0 0 1.82-.33l.06-.06a2 2 0 1 1 2.83 2.83l-.06.06a1.65 1.65 0 0 0-.33 1.82v.08a1.65 1.65 0 0 0 1.51 1H21a2 2 0 1 1 0 4h-.09a1.65 1.65 0 0 0-1.51 1Z"/></svg>`,
    replay: `<svg viewBox="0 0 24 24"><path d="M4 12A8 8 0 1 0 6.34 6.34M4 4V8H8"/></svg>`,
    house: `<svg viewBox="0 0 24 24"><path fill="currentColor" stroke="none" d="M12 3.2L3.6 10.2A1 1 0 0 0 4.2 12H6V19.5A1.5 1.5 0 0 0 7.5 21H10.5V15.5H13.5V21H16.5A1.5 1.5 0 0 0 18 19.5V12H19.8A1 1 0 0 0 20.4 10.2Z"/></svg>`,
    coin: `<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V16.5M14.3 9.7C14.3 8.7 13.3 8.2 12 8.2S9.7 8.8 9.7 9.8C9.7 10.9 10.7 11.4 12 11.8C13.3 12.2 14.4 12.7 14.4 13.9C14.4 15 13.4 15.7 12 15.7S9.6 15.1 9.6 14.1"/></svg>`,
    star: `<svg viewBox="0 0 24 24"><path d="M12 3.5L14.6 8.8L20.4 9.6L16.2 13.7L17.2 19.5L12 16.7L6.8 19.5L7.8 13.7L3.6 9.6L9.4 8.8Z"/></svg>`,
    ask: `<svg viewBox="0 0 24 24"><path d="M4.5 6.5A2.5 2.5 0 0 1 7 4H17A2.5 2.5 0 0 1 19.5 6.5V14.5A2.5 2.5 0 0 1 17 17H10.5L6.5 20.5V17H7A2.5 2.5 0 0 1 4.5 14.5Z"/><path d="M8.5 12L11 9.5L13 11.5L16 8.5"/></svg>`,
  };
  const surfaces = [
    ["web", sIcon.globe, d.surfaces[0], "17,804", [70, 74, 80, 78, 84, 76, 82, 88, 86, 84, 88, 80, 82, 88]],
    ["ext", sIcon.puzzle, d.surfaces[1], "3,561", [64, 68, 74, 72, 78, 74, 80, 86, 82, 80, 84, 78, 80, 86]],
    ["ios", sIcon.phone, d.surfaces[2], "8,546", [60, 65, 72, 70, 76, 72, 78, 84, 80, 78, 82, 76, 78, 84]],
    ["android", sIcon.phone, d.surfaces[3], "5,697", [56, 62, 68, 66, 72, 68, 74, 80, 76, 74, 78, 72, 74, 80]],
  ];
  const surfaceRow = ([key, icon, name, val, heights]) =>
    `<div class="d-srow"><span class="d-sicon">${icon}</span><span class="d-sname">${esc(name)}</span>${bars(heights)}<span class="d-sval">${odo(key, val)}</span></div>`;
  const appStoreLogo = `<img src="${asset(logo("appstore")).url}" width="20" height="20" alt="">`;
  const googlePlayLogo = `<img src="${asset(logo("googleplay")).url}" width="20" height="20" alt="">`;
  const linearLogo = `<img src="${asset(logo("linear")).url}" width="20" height="20" alt="">`;

  return `<div class="demo-app" aria-hidden="true"
    data-tpl-status="${esc(d.statusRest)}"
    data-tpl-ago="${esc(d.statusAgo)}"
    data-tpl-online="${esc(d.online)}"
    data-tpl-today="${esc(d.totalToday)}"
    data-tpl-sales="${esc(d.sales)}">
    <div class="d-status">
      <span>09:41</span>
      <span class="d-status-r">
        <svg class="d-sig" viewBox="0 0 18 12"><rect x="0.5" y="7" width="3" height="4.5" rx="0.8"/><rect x="5" y="5" width="3" height="6.5" rx="0.8"/><rect x="9.5" y="2.8" width="3" height="8.7" rx="0.8"/><rect x="14" y="0.5" width="3" height="11" rx="0.8"/></svg>
        <svg class="d-wifi" viewBox="0 0 16 12"><path d="M1.2 4.2A10 10 0 0 1 14.8 4.2M3.8 7A6.2 6.2 0 0 1 12.2 7M6.5 9.8A2.4 2.4 0 0 1 9.5 9.8" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/></svg>
        <svg class="d-bat" viewBox="0 0 26 12"><rect x="0.8" y="1" width="21.5" height="10" rx="2.8" fill="#34c759"/><path d="M23.5 4.2V7.8" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" opacity="0.4"/><path d="M12.2 2.4L9 6.6H11.6L10.8 9.6L14 5.4H11.4Z" fill="#fff"/></svg>
      </span>
    </div>
    <div class="d-body">
      <div class="d-hdr">
        <div class="d-hdr-main">
          <div class="d-titles">
            <span class="d-title d-title-rest">${esc(d.overview)}</span>
            <span class="d-title d-title-run"><span>${esc(d.countPrefix)}</span>${odo("count", "1", "d-count-num")}<span>${esc(d.countSuffix)}</span></span>
          </div>
          <span class="d-sub">
            <span class="d-sub-rest" data-sub-rest>${sub(d.statusRest, "1")}</span><span class="d-sub-icon">${sIcon.replay}</span>
            <span class="d-sub-run">${esc(d.statusAgo)}</span>
          </span>
        </div>
        <span class="d-gear">${sIcon.gear}</span>
      </div>

      <div class="d-card d-todo">
        <div class="d-todo-head">${esc(d.todoTitle)}</div>
        <div class="d-todo-grid">
          <div class="d-tcell" style="--col:0">
            <div class="d-tfig"><span class="d-tlogos">${appStoreLogo}${googlePlayLogo}</span>${odo("todo0", "9", "d-tnum")}<i class="d-tdot"></i></div>
            <div class="d-tcap">${esc(d.todo[0])}</div>
          </div>
          <div class="d-tcell" style="--col:1">
            <div class="d-tfig"><span class="d-tlogos">${linearLogo}</span>${odo("todo1", "6", "d-tnum")}</div>
            <div class="d-tcap">${esc(d.todo[1])}</div>
          </div>
          <div class="d-tcell" style="--col:2">
            <div class="d-tfig"><span class="d-tlogos">${linearLogo}</span>${odo("todo2", "5", "d-tnum")}</div>
            <div class="d-tcap">${esc(d.todo[2])}</div>
          </div>
        </div>
      </div>

      <div class="d-card d-proj" data-card="lumen">
        ${trace}
        <div class="d-phead">
          <span class="d-pbadge d-pbadge-ink">L</span>
          <span class="d-pname">Lumen Notes</span>
          <span class="d-pstate">
            <span class="d-online"><i class="d-green"></i><span data-online="lumen">${sub(d.online, "56")}</span></span>
            <span class="d-reading">${esc(d.refreshing)}</span>
          </span>
        </div>
        <div class="d-hero">
          <div class="d-hero-l">
            <div class="d-cap" data-today="lumen">${sub(d.totalToday, "5,688")}</div>
            <div class="d-hero-row">
              <span class="d-num-wrap d-num-big"><span class="d-hl" data-hl="lumenTotal"></span>${odo("lumenTotal", "1,076,888", "d-big")}</span>
              <span class="d-chip d-chip-big" data-chip="lumenTotal">+52</span>
            </div>
          </div>
          <div class="d-hero-r">
            ${bars([62, 66, 76, 78, 84, 78, 86, 92, 90, 88, 90, 84, 86, 91], "lumen")}
            <span class="d-bcap">${esc(d.days14)}</span>
          </div>
        </div>
        <div class="d-div"></div>
        <div class="d-surfaces">
          ${surfaces.map(surfaceRow).join("")}
          <div class="d-sep"><span>${esc(d.separate)}</span><i></i></div>
          ${surfaceRow(["visitors", sIcon.globe, d.surfaces[4], "63,825", [68, 72, 78, 75, 82, 76, 84, 90, 86, 84, 88, 82, 84, 90]])}
        </div>
        <div class="d-div"></div>
        <div class="d-stats">
          <div class="d-stat">
            <div class="d-stat-h"><span>${esc(d.stats[0])}</span><span class="d-chip" data-chip="activeToday">+175</span></div>
            <span class="d-num-wrap"><span class="d-hl" data-hl="activeToday"></span>${odo("activeToday", "33,592", "d-mid")}</span>
            <div class="d-ref d-up">▲ 6.4%</div>
          </div>
          <div class="d-stat">
            <div class="d-stat-h"><span>${esc(d.stats[1])}</span><span class="d-chip" data-chip="active7d">+70</span></div>
            <span class="d-num-wrap"><span class="d-hl" data-hl="active7d"></span>${odo("active7d", "127,337", "d-mid")}</span>
            <div class="d-ref d-up">▲ 28.5%</div>
          </div>
          <div class="d-stat">
            <div class="d-stat-h"><span>${esc(d.stats[2])}</span><span class="d-chip" data-chip="revenue">+$192</span></div>
            <span class="d-num-wrap"><span class="d-hl" data-hl="revenue"></span>${odo("revenue", "$3,392", "d-mid")}</span>
            <div class="d-ref" data-sales="lumen">${sub(d.sales, "19")}</div>
          </div>
        </div>
      </div>

      <div class="d-card d-proj" data-card="pocket">
        ${trace}
        <div class="d-phead">
          <span class="d-pbadge d-pbadge-coral">P</span>
          <span class="d-pname">Pocket Ferry</span>
          <span class="d-pstate">
            <span class="d-online"><i class="d-green"></i><span data-online="pocket">${sub(d.online, "1")}</span></span>
            <span class="d-reading">${esc(d.refreshing)}</span>
          </span>
        </div>
        <div class="d-hero">
          <div class="d-hero-l">
            <div class="d-cap" data-today="pocket">${sub(d.totalToday, "25")}</div>
            <div class="d-hero-row">
              <span class="d-num-wrap d-num-big"><span class="d-hl" data-hl="pocketTotal"></span>${odo("pocketTotal", "2,365", "d-big")}</span>
              <span class="d-chip d-chip-big" data-chip="pocketTotal">+0</span>
            </div>
          </div>
          <div class="d-hero-r">
            ${bars([48, 52, 62, 58, 72, 66, 76, 84, 80, 78, 84, 74, 76, 86], "pocket")}
            <span class="d-bcap">${esc(d.days14)}</span>
          </div>
        </div>
      </div>
    </div>

    <div class="d-tabbar">
      <div class="d-tab d-tab-on"><span class="d-ticon">${sIcon.house}</span><span>${esc(d.tabs[0])}</span></div>
      <div class="d-tab"><span class="d-ticon">${sIcon.coin}</span><span>${esc(d.tabs[1])}</span></div>
      <div class="d-tab-gap"></div>
      <div class="d-tab"><span class="d-ticon">${sIcon.star}<i class="d-tab-dot"></i></span><span>${esc(d.tabs[2])}</span></div>
      <div class="d-tab"><span class="d-ticon">${sIcon.ask}</span><span>${esc(d.tabs[3])}</span></div>
      <span class="d-home-bar"></span>
    </div>
  </div>`;
}

function home(language) {
  const copy = copies[language.code];
  const m = (name) => media(language, name);
  const logoImg = (key, size) => `<img src="${asset(logo(key)).url}" width="${size}" height="${size}" alt="">`;

  // Seven services as stickers around the phone, with --x/--y (in phone widths) for each (site.css).
  const stickers = [["posthog", -0.68, 0.85], ["appstore", -0.62, 1.2], ["linear", -0.68, 1.55], ["revenuecat", 0.6, 0.3],
    ["stripe", 0.66, 0.65], ["googleplay", 0.6, 1.0], ["github", 0.66, 1.35]]
    .map(([key, x, y], index) => `<span class="sticker-logo" style="--x:${x};--y:${y};--r:${index % 2 ? 6 : -7}deg;--d:${0.35 + index * 0.07}s">${logoImg(key, 64)}</span>`).join("");

  // The four kinds of data, each with its two ways in, what it brings and a screen of it.
  const ways = copy.data.ways;
  const stripeWay = process.env.STRIPE_SIGN_IN === "1" ? ways.signIn : ways.key;
  const groups = [
    ["users", [["posthog", ways.signIn], ["dashboards", ways.included]], "project"],
    ["revenue", [["revenuecat", ways.key], ["stripe", stripeWay]], "revenue"],
    ["stores", [["appstore", ways.search], ["googleplay", ways.google]], "regions"],
    ["work", [["github", ways.signIn], ["linear", ways.signIn]], "work"],
  ].map(([key, sources, shot]) => {
    const group = copy.data.groups[key];
    const items = sources.map(([source, how]) => {
      const [mark, name] = source === "dashboards" ? [`<span class="glyph">${icons.dashboards}</span>`, copy.data.dashboards] : [logoImg(source, 38), platforms[source].name];
      return `<li class="source">${mark}<span><b>${esc(name)}</b><span class="how">${esc(how)}</span></span></li>`;
    }).join("");
    return `<article class="group">
      <div class="group-card">
        ${title("h3", group.title, language, "t-group")}
        <ul class="sources">${items}</ul>
        <ul class="tags">${group.tags.map((tag) => `<li>${esc(tag)}</li>`).join("")}</ul>
      </div>
      <div class="group-shot">${phone(img(m(shot), copy.alt[shot]))}</div>
    </article>`;
  }).join("");

  // 问问: three questions and their answers (tabs on phones), then what else it does.
  const answers = [["ask", "ask"], ["reviews", "reviews"], ["change", "change"]].map(([shot, alt], index) => `<figure class="answer" id="answer-${index}" role="tabpanel">
      <p class="bubble">${esc(copy.ask.questions[index])}</p>
      ${phone(img(m(shot), copy.alt[alt]))}
    </figure>`).join("");
  const tabs = copy.ask.tabs.map((tab, index) => `<button type="button" role="tab" aria-controls="answer-${index}" aria-selected="${index === 0}">${esc(tab)}</button>`).join("");
  const skills = copy.ask.skills.map(([name, note], index) => `<li>${icons.skills[index]}<b>${esc(name)}</b><span>${esc(note)}</span></li>`).join("");

  // The cat's moods: the cat hops onto the one picked and plays it (site.js).
  const moods = ["sniff", "jump", "around", "read", "nap", "purr"].map((key, index) => `<li><button class="mood" type="button" data-mood="${key}">
      ${icons.moods[index]}<b>${esc(copy.cat.moods[index][0])}</b><span class="when">${esc(copy.cat.moods[index][1])}</span></button></li>`).join("");

  const wordEm = emOf(copy.privacy.rows.map(([word]) => word), language);
  const facts = copy.privacy.rows.map(([word, note], index, rows) => `<div class="fact">
      ${title("dt", word, language, "t-word", wordEm)}
      <dd>${esc(note)}${index === rows.length - 1 ? ` <a class="code-link" href="${repo}">${esc(copy.privacy.code)}${icons.arrow}</a>` : ""}</dd>
    </div>`).join("");

  const script = language === english ? redirect(`function(p){return p!=="en"&&"/"+p.toLowerCase()+"/"}`) : "";
  return `${head(language, copy, { title: copy.meta.title, description: copy.meta.description, script })}
<script type="application/ld+json">${JSON.stringify(structuredData(language, copy)).replace(/</g, "\\u003c")}</script>
</head>
<body>
<div class="hero">
  <header class="bar wrap">
    ${brand(language.path)}
    <nav class="tools">
      <a class="icon-link" href="${repo}" aria-label="GitHub">${icons.github}</a>
      ${switcher(otherOf(language), otherOf(language).path)}
    </nav>
  </header>
  <main id="top">
  <section class="intro wrap">
    <div class="pitch">
      ${title("h1", copy.hero.title, language, "t-hero")}
      <p class="lead">${esc(copy.hero.sub)}</p>
      ${badges(copy)}
      ${scan(copy)}
    </div>
    <div class="stage">
      ${phone(img(m("ask"), copy.alt.ask, { eager: true }))}
      ${peek("hero-cat")}
      <p class="question" aria-hidden="true">${esc(copy.ask.questions[0])}</p>
      ${stickers}
    </div>
  </section>
  <ul class="trust">${copy.trust.map((label, index) => `<li>${icons.trust[index]}<b>${esc(label)}</b></li>`).join("")}</ul>
</div>

<section class="band paper data">
  <div class="wrap">
    <div class="pitch">
      ${title("h2", copy.data.title, language, "t-section")}
      <p class="lead">${esc(copy.data.sub)}</p>
    </div>
    <div class="groups">${groups}</div>
  </div>
</section>

<section class="band ink ask">
  <div class="wrap">
    <div class="pitch">
      ${title("h2", copy.ask.title, language, "t-section")}
      <p class="lead">${esc(copy.ask.sub)}</p>
    </div>
    <div class="tabs" role="tablist">${tabs}</div>
    <div class="answers" data-on="0">${answers}</div>
    <ul class="skills">${skills}</ul>
  </div>
</section>

<section class="band yellow cat">
  <div class="wrap">
    <div class="split">
      <div class="pitch">
        ${title("h2", copy.cat.title, language, "t-section")}
        <p class="lead">${esc(copy.cat.sub)}</p>
      </div>
      <div class="demo" data-state="rest">
        ${phone(refreshDemo(copy),
          `<button class="push" type="button" aria-label="${esc(copy.cat.button)}">${refreshArrow}</button>`)}
      </div>
    </div>
    <ul class="moods">${moods}</ul>
    <p class="tease">${esc(copy.cat.tease)}</p>
  </div>
</section>

<section class="band ink privacy">
  <div class="wrap">
    <div class="pitch">
      ${title("h2", copy.privacy.title, language, "t-section")}
      <p class="lead">${esc(copy.privacy.sub)}</p>
    </div>
    <dl class="facts">${facts}</dl>
  </div>
</section>

<section class="band paper faq" id="faq">
  <div class="wrap narrow">
    ${title("h2", copy.faq.title, language, "t-section")}
    <div class="qa">${copy.faq.items.map(({ q, a }, index) => `<details${index === 0 ? " open" : ""}><summary><h3>${esc(q)}</h3><span class="plus" aria-hidden="true"></span></summary><p>${esc(a)}</p></details>`).join("")}</div>
  </div>
</section>

<section class="band yellow final">
  <div class="wrap center">
    ${title("h2", copy.final.title, language, "t-final")}
    <div class="get">${badges(copy)}</div>
    ${join(copy)}
  </div>
</section>
</main>
${footer(copy, language)}
${catTemplate()}
<script src="${asset("site.js").url}" defer></script>
</body>
</html>
`;
}

// ---------------------------------------------------------------------------------------------------------------
// Other pages: the legal pages in English and Chinese, 404, and the PostHog sign-in fallback (Chinese, like the app's
// source language).

// `other` is the same page in another language, linked from the header.
function simple(language, { path, title: pageTitle, body, noindex = false, description = "", alternates = [], script = "", other }) {
  const copy = copies[language.code];
  return `${head(language, copy, { title: pageTitle, description, path, noindex, alternates, script, og: false })}
</head>
<body class="doc">
<header class="bar wrap">${brand(language.path)}${other ? switcher(other.language, other.path) : ""}</header>
<main class="wrap prose">
${body}
</main>
${footer(copy, language)}
<script>document.addEventListener("click",function(e){var l=e.target.closest("[data-lang]");if(l)try{localStorage.setItem("lang",l.dataset.lang)}catch(_){}})</script>
</body>
</html>
`;
}

const pageFile = (name) => readFileSync(new URL(`src/pages/${name}`, site), "utf8");

// Each legal page: its title and description per language; the text is in src/pages/<name>.<code>.html.
const legal = {
  privacy: {
    en: ["Snuffle Privacy Policy", "How Snuffle handles your accounts, keys and data."],
    "zh-Hans": ["Snuffle 隐私政策", "Snuffle 怎样处理你的账号、密钥和数据。"],
  },
  terms: {
    en: ["Snuffle Terms of Use", "The terms for using Snuffle and Snuffle Pro."],
    "zh-Hans": ["Snuffle 使用条款", "使用 Snuffle 和 Snuffle Pro 的条款。"],
  },
};
const legalPath = (language, name) => `${language.path}${name}/`;

// The English version also sends Chinese-speaking visitors (the app links it for every language) to the Chinese one.
const legalPage = (name, language) => {
  const [title, description] = legal[name][language.code];
  const other = language === english ? chinese : english;
  const script = language === english ? redirect(`function(p){return p.indexOf("zh")===0&&${JSON.stringify(legalPath(chinese, name))}}`) : "";
  return simple(language, {
    path: legalPath(language, name), title, description, script, alternates: legalAlternates(name),
    other: { language: other, path: legalPath(other, name) }, body: pageFile(`${name}.${language.code.toLowerCase()}.html`),
  });
};

// Where an OAuth sign-in's https redirect lands when it did not go straight back to the app.
const signInFallback = (service) => simple(chinese, {
  path: `/oauth/${service.toLowerCase()}`, title: `Snuffle · 连接 ${service}`, noindex: true, body: `<div class="lost">
  <h1>回到 Snuffle 继续</h1>
  <p>${service} 授权会直接回到 iPhone 上的 Snuffle。如果你停在了这一页，请回到 Snuffle 重新连接 ${service}。</p>
  <a class="button" href="/zh-hans/">回到首页</a>
</div>`,
});

const pages = () => ({
  ...Object.fromEntries(Object.keys(legal).flatMap((name) =>
    [english, chinese].map((language) => [`${legalPath(language, name).slice(1)}index.html`, legalPage(name, language)]))),
  "oauth/posthog.html": signInFallback("PostHog"),
  "oauth/stripe.html": signInFallback("Stripe"),
  "oauth/linear.html": signInFallback("Linear"),
  "404.html": simple(english, { path: "/404", title: "Snuffle · 404", noindex: true, body: pageFile("404.html") }),
});

// No lastmod: the build cannot tell which pages really changed.
function sitemap() {
  const links = (pairs) => pairs.map(([code, href]) => `<xhtml:link rel="alternate" hreflang="${code}" href="${href}"/>`).join("");
  const homes = languages.map((language) => `<url><loc>${url(language)}</loc>${links(homeAlternates)}</url>`);
  const legalPages = Object.keys(legal).flatMap((name) => [english, chinese].map((language) =>
    `<url><loc>${origin}${legalPath(language, name)}</loc>${links(legalAlternates(name))}</url>`));
  return `<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" xmlns:xhtml="http://www.w3.org/1999/xhtml">
${[...homes, ...legalPages].join("\n")}
</urlset>
`;
}

// The facts in plain text for AI assistants and search (llmstxt.org), from the English page's copy.
function llms() {
  return `# Snuffle

> ${en.meta.description}

${en.faq.items.find(({ q }) => q === "What is Snuffle?").a}

- Status: in public beta for iPhone (iOS 18 or later) on TestFlight: ${beta.invite}. Coming soon to the App Store; Android to follow.
- Also listed as "Snuffle: App Metrics & Reviews".
- Website in English and Simplified Chinese; contact ${email}.

## Questions

${en.faq.items.map(({ q, a }) => `### ${q}\n\n${a}`).join("\n\n")}

## Links

- [Snuffle (English)](${origin}/)
${languages.slice(1).map((language) => `- [Snuffle (${copies[language.code].name})](${url(language)})`).join("\n")}
- [Privacy policy](${origin}${legalPath(english, "privacy")})
- [Terms of use](${origin}${legalPath(english, "terms")})
- [Privacy policy (Chinese)](${origin}${legalPath(chinese, "privacy")})
- [Terms of use (Chinese)](${origin}${legalPath(chinese, "terms")})
- [Source code on GitHub](${repo})
`;
}

// Social preview cards, 1200 × 630, photographed by scripts/media.sh; they load the site's own files from public/.
function ogCard(language) {
  const copy = copies[language.code];
  const rel = (path) => `../public/${path}`;
  const native = fonts.native[language.code];
  const faces = [...fonts.sofia.map(({ file, range }) => `@font-face{font-family:Display;src:url(${rel(file)});font-weight:900;unicode-range:${range}}`),
    native ? `@font-face{font-family:"Display ${language.code}";src:url(${rel(native.file)});font-weight:900}` : ""].join("\n");
  return `<!doctype html><html lang="${language.code}" dir="${language.rtl ? "rtl" : "ltr"}" data-script="${scriptOf(language)}"${language.tall ? " data-tall" : ""}>
<head><meta charset="utf-8"><style>${faces}
:root{--display:${native ? `"Display ${language.code}", Display` : "Display"},var(--text)}</style>
<link rel="stylesheet" href="${rel("site.css")}"></head>
<body class="og">
<div class="og-text">
  ${title("div", copy.hero.title, language, "t-og")}
  <div class="og-brand"><img src="${rel("apple-touch-icon.png")}" alt=""><span>Snuffle</span></div>
</div>
<div class="og-stage">${phone(`<img src="${rel(media(language, "overview"))}" alt="">`)}${peek("hero-cat", {})}</div>
</body></html>`;
}

// ---------------------------------------------------------------------------------------------------------------

if (process.argv.includes("--og")) {
  const dir = new URL(".og/", site);
  rmSync(dir, { recursive: true, force: true });
  mkdirSync(dir);
  for (const language of languages) writeFileSync(new URL(`${language.code.toLowerCase()}.html`, dir), ogCard(language));
  console.log(`wrote ${languages.length} social cards into .og/`);
  process.exit(0);
}

rmSync(out, { recursive: true, force: true });
cpSync(new URL("public/", site), out, { recursive: true });
const write = (path, text) => {
  const target = new URL(path, out);
  mkdirSync(new URL("./", target), { recursive: true });
  writeFileSync(target, text);
};
for (const language of languages) write(`${language.path.slice(1)}index.html`, home(language));
for (const [path, html] of Object.entries(pages())) write(path, html);
write("sitemap.xml", sitemap());
write("llms.txt", llms());
console.log(`built ${languages.length} languages into dist/`);
