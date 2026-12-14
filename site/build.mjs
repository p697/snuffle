// Builds snuffle.ai into dist/: everything in public/, a home page per language from src/i18n/<code>.json, the legal
// pages from src/pages/, the 404 page, sitemap.xml and llms.txt. No dependencies.
//   node build.mjs        the site
//   node build.mjs --og   only the social preview cards, into .og/<code>.html, for scripts/media.sh to photograph
import { cat, coats, accessories, acts } from "./src/cat.mjs";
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
// Pieces drawn from the app: the phone, the platform logos. The cat lives in src/cat.mjs.

const phone = (screen, extra = "") => `<div class="phone"><div class="screen">${screen}<span class="island"></span></div>${extra}</div>`;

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

// Line icons, styled by site.css.
const line = (paths) => `<svg viewBox="0 0 24 24" aria-hidden="true">${paths}</svg>`;
const icons = {
  apple: `<svg viewBox="-1 -0.5 26 26" aria-hidden="true"><path fill="currentColor" d="M12.152 6.896c-.948 0-2.415-1.078-3.96-1.04-2.04.027-3.91 1.183-4.961 3.014-2.117 3.675-.546 9.103 1.519 12.09 1.013 1.454 2.208 3.09 3.792 3.039 1.52-.065 2.09-.987 3.935-.987 1.831 0 2.35.987 3.96.948 1.637-.026 2.676-1.48 3.676-2.948 1.156-1.688 1.636-3.325 1.662-3.415-.039-.013-3.182-1.221-3.22-4.857-.026-3.04 2.48-4.494 2.597-4.559-1.429-2.09-3.623-2.324-4.39-2.376-2-.156-3.675 1.09-4.61 1.09zM15.53 3.83c.843-1.012 1.4-2.427 1.245-3.83-1.207.052-2.662.805-3.532 1.818-.78.896-1.454 2.338-1.273 3.714 1.338.104 2.715-.688 3.559-1.701"/></svg>`,
  github: `<svg viewBox="0 0 16 16" aria-hidden="true"><path fill="currentColor" d="M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27.68 0 1.36.09 2 .27 1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.01 8.01 0 0 0 16 8c0-4.42-3.58-8-8-8Z"/></svg>`,
  globe: line(`<circle cx="12" cy="12" r="9"/><path d="M3 12H21M12 3C14.5 5.6 15.7 8.6 15.7 12S14.5 18.4 12 21C9.5 18.4 8.3 15.4 8.3 12S9.5 5.6 12 3Z"/>`),
  arrow: line(`<path d="M7 17L17 7M8 7H17V16"/>`),
  down: line(`<path d="M12 4V19M6 13L12 19L18 13"/>`),
  next: line(`<path d="M4 12H19M13 6L19 12L13 18"/>`),
  acts: [
    line('<path d="M3 20Q7 3 18 5V14M14 16a2 2 0 0 0 4 0V13M2 22h20"/>'),
    line('<circle cx="5" cy="12" r="3"/><circle cx="12" cy="5" r="3"/><circle cx="19" cy="12" r="3"/><path d="M3 19q9 6 18 0"/>'),
    line('<circle cx="12" cy="12" r="9"/><circle cx="12" cy="12" r="2"/><path d="M6 12a6 6 0 0 1 6-6m6 6a6 6 0 0 1-6 6"/>'),
    line('<rect x="8" y="2" width="8" height="8" rx="2"/><rect x="8" y="10" width="8" height="8" rx="2"/><path d="M4 20l16 2"/>'),
  ],
  // What 问问 does, in copy.ask.skills order: a chart, a reply, code, an edit, a bulb, a clock.
  skills: [
    `<path d="M4 20V10M9 20V5M14 20V13M19 20V8"/>`,
    `<path d="M4 5H20V16H9L4 20Z"/><path d="M8 9.5H16M8 12.5H13"/>`,
    `<path d="M8 7L3 12L8 17M16 7L21 12L16 17M14 4L10 20"/>`,
    `<path d="M4 7H14M4 12H10M4 17H8"/><path d="M13 19L14 15L19.5 9.5A1.4 1.4 0 0 1 21.5 11.5L16 17Z"/>`,
    `<path d="M12 3.5C8 3.5 5.5 6.3 5.5 9.6C5.5 12 6.8 13.4 8 14.6V18H16V14.6C17.2 13.4 18.5 12 18.5 9.6C18.5 6.3 16 3.5 12 3.5Z"/><path d="M9.5 21H14.5"/>`,
    `<circle cx="12" cy="13" r="7.5"/><path d="M12 9V13L14.5 15M9.5 2.5H14.5"/>`,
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
  const shots = Object.keys(copy.alt).map((name) => origin + asset(media(language, name)).url);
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
        featureList: [copy.hero.sub, copy.charts.sub, copy.ask.sub, ...copy.ask.skills.map(([name, note]) => `${name}: ${note}`), copy.cat.sub, copy.privacy.sub],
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

// The current caption and phone share one index. The longest caption reserves
// its space in the grid, so changing slides doesn't shift the controls or cat.
function gallery(language, id) {
  const copy = copies[language.code];
  const section = copy[id];
  const ask = id === "ask";
  const slides = Object.entries(section.examples);
  const frames = slides.map(([key], i) =>
    img(media(language, key), copy.alt[key], { className: i ? "" : "active" })).join("");
  const captions = slides.map(([, [label, note]], i) =>
    `<div class="caption${i ? "" : " active"}"><h3>${esc(label)}</h3><p>${esc(note)}</p></div>`).join("");
  const steps = slides.map(([, [label]], i) =>
    `<button type="button" aria-label="${esc(label)}" aria-pressed="${!i}"><span></span></button>`).join("");
  const { previous, next, play, pause } = copy.carousel;
  const name = esc(copy.hero.nav[ask ? 1 : 0]);
  return `<section id="${id}" class="gallery band ${ask ? "ink" : "paper"}" aria-label="${name}">
  <div class="wrap feature">
    <div class="pitch">
      <p class="kicker">${name}</p>
      ${title("h2", section.title, language, "t-section")}
      <p class="lead">${esc(section.sub)}</p>
    </div>
    <div class="choices">
      <div class="captions">${captions}</div>
      <div class="player">
        <div class="track">${steps}</div>
        <div class="controls">
          <span class="count"><b>01</b> / ${String(slides.length).padStart(2, "0")}</span>
          <button type="button" class="previous" aria-label="${esc(previous)}">${icons.next}</button>
          <button type="button" class="playback" aria-label="${esc(pause)}" data-play="${esc(play)}" data-pause="${esc(pause)}">
            ${line('<path class="pause" d="M8 5V19M16 5V19"/><path class="play" d="M6 4L19 12L6 20Z"/>')}
          </button>
          <button type="button" class="next" aria-label="${esc(next)}">${icons.next}</button>
        </div>
      </div>
    </div>
    <div class="preview">
      ${phone(frames)}
      <small>${esc(copy.demo)}</small>
    </div>
  </div>
  ${ask ? `<ul class="wrap skills">${section.skills.map(([name, note], i) =>
    `<li>${icons.skills[i]}<b>${esc(name)}</b><span>${esc(note)}</span></li>`).join("")}</ul>` : ""}
</section>`;
}

function wardrobe(copy) {
  const { cat } = copy;
  const options = (kind, keys, labels, name) => `<fieldset>
    <legend>${esc(name)}</legend>
    ${keys.map((key, i) => `<button type="button" data-${kind}="${key}"${kind === "move" ? "" : ` aria-pressed="${kind === "fur" && !i}"`}>
      ${kind === "fur" ? `<i class="swatch ${key}"></i>` : ""}${esc(labels[i])}</button>`).join("")}
  </fieldset>`;
  return `<div class="dresser">
    <div class="acts" role="group" aria-label="${esc(cat.perform)}">
      ${acts.map((key, i) => `<button type="button" data-show="${key}">${icons.acts[i]}${esc(cat.acts[i])}</button>`).join("")}
    </div>
    ${options("fur", coats, cat.coats, cat.coat)}
    ${options("wear", accessories, cat.accessories, cat.wear)}
    ${options("move", ["sniff", "jump", "read", "nap", "purr"], cat.moods, cat.play)}
    <p>${esc(cat.hint)}</p>
  </div>`;
}

function home(language) {
  const copy = copies[language.code];
  const m = (name) => media(language, name);
  const logoImg = (key, size) => `<img data-logo="${key}" src="${asset(logo(key)).url}" width="${size}" height="${size}" alt="">`;
  const connections = Object.entries(copy.data.platforms).map(([key, caption]) =>
    `<li><i>${logoImg(key, 50)}</i><b>${esc(platforms[key].name)}</b><span>${esc(caption)}</span></li>`
  ).join("");

  const facts = copy.privacy.rows.map(([word, note], index, rows) => `<div class="fact">
      <dt>${esc(word)}</dt><dd>${esc(note)}${index === rows.length - 1 ? ` <a class="code-link" href="${repo}">${esc(copy.privacy.code)}${icons.arrow}</a>` : ""}</dd>
    </div>`).join("");
  const links = ["charts", "ask", "data", "cat"].map((key, i) => `<a href="#${key}">${esc(copy.hero.nav[i])}</a>`).join("");
  const script = language === english ? redirect(`function(p){return p!=="en"&&"/"+p.toLowerCase()+"/"}`) : "";
  return `${head(language, copy, { title: copy.meta.title, description: copy.meta.description, script })}
<script type="application/ld+json">${JSON.stringify(structuredData(language, copy)).replace(/</g, "\\u003c")}</script>
</head>
<body>
<header class="bar wrap">
  ${brand(language.path)}
  <nav class="jump-links">${links}</nav>
  <nav class="tools">
    <a class="icon-link" href="${repo}" aria-label="GitHub">${icons.github}</a>
    ${switcher(otherOf(language), otherOf(language).path)}
  </nav>
</header>
<main id="top">
<section class="hero">
  <div class="intro wrap">
    <div class="pitch">
      ${title("h1", copy.hero.title, language, "t-hero")}
      <p class="lead">${esc(copy.hero.sub)}</p>
      ${badges(copy)}
      ${scan(copy)}
    </div>
    <div class="stage">
      <svg class="trace" viewBox="0 0 600 480" aria-hidden="true">
        <path d="M5 362C50 353 70 273 102 282S145 340 192 292S285 180 340 187S430 244 475 160S543 121 586 44"/>
        <circle cx="102" cy="282" r="9"/><circle cx="475" cy="160" r="9"/><path d="m552 56 36-16 7 39"/>
      </svg>
      ${["posthog", "revenuecat", "stripe", "appstore"].map(key => `<span class="sticker ${key}">${logoImg(key, 56)}</span>`).join("")}
      ${phone(img(m("overview"), copy.alt.overview, { eager: true }) + img(m("after"), copy.alt.after, { className: "after" }),
        `<button class="refresh" aria-label="${esc(copy.hero.refresh)}" type="button"><span>${esc(copy.hero.hint)}</span></button>`)}
      ${cat(esc(copy.cat.pet), true)}
    </div>
  </div>
</section>
${gallery(language, "charts")}
${gallery(language, "ask")}
<section class="band paper integrations" id="data">
  <div class="wrap">
    <div class="pitch">${title("h2", copy.data.title, language, "t-section")}</div>
    <div class="showcase" aria-hidden="true"></div>
    <ul class="platforms">${connections}</ul>
  </div>
</section>
<section class="band yellow tailor" id="cat">
  <div class="wrap atelier">
    <div class="pitch">
      <p class="kicker">${esc(copy.hero.nav[3])}</p>
      ${title("h2", copy.cat.title, language, "t-section")}
      <p class="lead">${esc(copy.cat.sub)}</p>
      <div class="sample">${phone(img(m("wardrobe"), copy.alt.wardrobe))}</div>
    </div>
    ${wardrobe(copy)}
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
<script src="${asset("cat-acts.js").url}" defer></script>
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
<div class="og-stage">${phone(`<img src="${rel(media(language, "overview"))}" alt="">`)}${cat(esc(copy.cat.pet))}</div>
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
