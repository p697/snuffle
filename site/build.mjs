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
// Store pages, once the app is live there; until then the badges say "coming soon".
const stores = { appStore: null, googlePlay: null };

const site = new URL("./", import.meta.url);
const out = new URL("dist/", site);
const fonts = JSON.parse(readFileSync(new URL("src/fonts.json", site), "utf8"));
const copies = Object.fromEntries(languages.map((language) => [language.code, loadCopy(language.code)]));
const en = copies.en;
const english = languages[0];
const chinese = languages.find((language) => language.code === "zh-Hans");
// The privacy policy and terms come in English and Chinese; both Chinese languages get the Chinese ones.
const legalOf = (language) => (language.code.startsWith("zh") ? chinese : english);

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

function img(path, alt, { eager = false, className = "" } = {}) {
  const [width, height] = size(path);
  const loading = eager ? 'fetchpriority="high"' : 'loading="lazy"';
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

function catHead({ happy = false, sniff = false, both = false } = {}) {
  const open = [40, 80].map((x) => `<rect x="${x - 7.5}" y="50.5" width="15" height="21" rx="7.5" fill="var(--yellow)"/><ellipse cx="${x}" cy="61" rx="2.5" ry="6.6" fill="#121210"/>`).join("");
  const closed = `<path d="M33.5 64Q40 53 46.5 64M73.5 64Q80 53 86.5 64" fill="none" stroke="var(--yellow)" stroke-width="4.5" stroke-linecap="round"/>`;
  const eyes = both ? `<g class="eyes-open">${open}</g><g class="eyes-happy">${closed}</g>` : happy ? closed : open;
  const scent = `<path${both ? ' class="scent"' : ""} d="M2 53Q-2 58 2 63M-5 49Q-11 58-5 67M118 53Q122 58 118 63M125 49Q131 58 125 67" fill="none" stroke="var(--cat)" stroke-width="3" stroke-linecap="round"/>`;
  const ear = "M17 54C15.5 40 17.5 25 22 15C24.2 10 29.2 9.2 32.6 12.4C40.5 19.8 48 27.5 54 35Z";
  return `<svg class="cat-head" viewBox="0 0 120 99" aria-hidden="true">
    <g fill="var(--cat)" stroke="var(--cat)" stroke-linejoin="round"><g stroke-width="5"><path d="${ear}"/><path d="${ear}" transform="matrix(-1 0 0 1 120 0)"/></g><path stroke-width="4" d="M50 30H70A40 28 0 0 1 110 58V64C110 85.78 93 97 60 97C27 97 10 85.78 10 64V58A40 28 0 0 1 50 30Z"/></g>
    ${eyes}${sniff || both ? scent : ""}<path d="M55.5 75H64.5L60 80.5Z" fill="var(--yellow)" stroke="var(--yellow)" stroke-width="1.6" stroke-linejoin="round"/></svg>`;
}

const paws = `<span class="paws" aria-hidden="true"><span class="paw"></span><span class="paw"></span></span>`;
// A cat looking over the top edge of whatever it is placed on; style sets its size, place and paw outline.
const peek = (className, options) => `<div class="peek ${className}">${catHead(options)}${paws}</div>`;

const refreshArrow = `<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M20 12A8 8 0 1 1 17.66 6.34M20 4V8H16"/></svg>`;
const platforms = [
  { key: "posthog", name: "PostHog", logo: "media/logos/posthog.svg" },
  { key: "googleplay", name: "Google Play", logo: "media/logos/googleplay.webp" },
  { key: "appstore", name: "App Store", logo: "media/logos/appstore.webp" },
  { key: "revenuecat", name: "RevenueCat", logo: "media/logos/revenuecat.svg" },
  { key: "stripe", name: "Stripe", logo: "media/logos/stripe.svg" },
];
const logo = (key) => platforms.find((platform) => platform.key === key).logo;

const icons = {
  github: `<svg viewBox="0 0 16 16" aria-hidden="true"><path fill="currentColor" d="M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27.68 0 1.36.09 2 .27 1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.01 8.01 0 0 0 16 8c0-4.42-3.58-8-8-8Z"/></svg>`,
  globe: `<svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="12" r="9"/><path d="M3 12H21M12 3C14.5 5.6 15.7 8.6 15.7 12S14.5 18.4 12 21C9.5 18.4 8.3 15.4 8.3 12S9.5 5.6 12 3Z"/></svg>`,
  arrow: `<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M7 17L17 7M8 7H17V16"/></svg>`,
  // Open source, direct to each platform, keys on device: code brackets, an arrow, a phone.
  trust: [
    `<path d="M8 7L3 12L8 17M16 7L21 12L16 17M13.5 4.5L10.5 19.5"/>`,
    `<path d="M3.5 12H20.5M14 5.5L20.5 12L14 18.5"/>`,
    `<path d="M6.5 5.3A2.8 2.8 0 0 1 9.3 2.5H14.7A2.8 2.8 0 0 1 17.5 5.3V18.7A2.8 2.8 0 0 1 14.7 21.5H9.3A2.8 2.8 0 0 1 6.5 18.7Z"/><path d="M10.5 5.5H13.5"/>`,
  ].map((paths) => `<svg viewBox="0 0 24 24" aria-hidden="true">${paths}</svg>`),
  star: `<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 2.6L14.9 8.6L21.4 9.4L16.6 13.9L17.8 20.4L12 17.2L6.2 20.4L7.4 13.9L2.6 9.4L9.1 8.6Z"/></svg>`,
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

function badges(copy) {
  const badge = (key, name, href) => {
    const inner = `<img src="${asset(logo(key)).url}" width="28" height="28" alt=""><span><small>${href ? "" : esc(copy.download.soon)}</small><b>${name}</b></span>`;
    return href ? `<a class="store" href="${esc(href)}">${inner}</a>` : `<span class="store soon">${inner}</span>`;
  };
  return `<div class="stores">${badge("appstore", "App Store", stores.appStore)}${badge("googleplay", "Google Play", stores.googlePlay)}</div>`;
}

const brand = (href, label = "Snuffle") =>
  `<a class="brand" href="${href}"><img src="${asset("apple-touch-icon.png").url}" width="40" height="40" alt=""><span>${esc(label)}</span></a>`;

function languageMenu(current, copy) {
  const items = languages.map((language) => {
    const here = language.code === current.code;
    return `<li><a href="${language.path}" hreflang="${language.code}" lang="${language.code}" data-lang="${language.code}"${here ? ' aria-current="page"' : ""}>${esc(copies[language.code].name)}</a></li>`;
  }).join("");
  return `<details class="lang"><summary aria-label="${esc(copy.nav.language)}">${icons.globe}<span>${esc(copy.name)}</span></summary><ul>${items}</ul></details>`;
}

function footer(copy, language) {
  const home = language.path;
  return `<footer class="foot">
  ${peek("foot-cat", {})}
  <div class="wrap foot-row">
    ${brand(home)}
    <nav class="foot-links">
      <a href="${legalOf(language).path}privacy/">${esc(copy.footer.privacy)}</a>
      <a href="${legalOf(language).path}terms/">${esc(copy.footer.terms)}</a>
      <a href="${repo}">GitHub</a>
      <a href="mailto:${email}">${esc(copy.footer.contact)}</a>
    </nav>
    <p class="copyright">© 2026 Snuffle</p>
  </div>
</footer>`;
}

// English pages at the root: send a first visit to the visitor's language, and from then on to the one they picked.
// `to` is a JavaScript function from that language's code to the page to open, or to false to stay.
const redirect = (to) => `<script>(function(){try{var s=localStorage.getItem("lang"),c=${JSON.stringify(languages.map((l) => l.code))},p=s;if(!p)for(var t of navigator.languages||[navigator.language]){t=t.toLowerCase();var b=t.split("-")[0];p=b==="zh"?(/hant|tw|hk|mo/.test(t)?"zh-Hant":"zh-Hans"):b==="es"?(t==="es"||t.indexOf("es-es")===0?"es":"es-419"):b==="pt"?(t.indexOf("pt-pt")===0?"pt-PT":"pt-BR"):c.indexOf(b)>=0?b:null;if(p)break}var u=p&&c.indexOf(p)>=0&&(${to})(p);if(u)location.replace(u)}catch(e){}})()</script>`;

const pageScript = `<script>
document.addEventListener("click",function(e){
  var link=e.target.closest("[data-lang]");if(link)try{localStorage.setItem("lang",link.dataset.lang)}catch(_){}
  document.querySelectorAll("details.lang[open]").forEach(function(d){if(!d.contains(e.target))d.open=false});
});
(function(){
  var demo=document.querySelector(".demo");if(!demo)return;
  var button=demo.querySelector(".push"),timer,still=matchMedia("(prefers-reduced-motion: reduce)").matches;
  function run(){
    clearTimeout(timer);demo.dataset.state="rest";void demo.offsetWidth;
    timer=setTimeout(function(){demo.dataset.state="sniff";timer=setTimeout(function(){demo.dataset.state="found"},still?0:1100)},demo.dataset.ran?160:0);
    demo.dataset.ran=1;
  }
  button.addEventListener("click",run);
  new IntersectionObserver(function(entries,observer){if(entries[0].isIntersecting){observer.disconnect();setTimeout(run,500)}},{threshold:.4}).observe(demo);
})();
</script>`;

// [hreflang, URL] pairs: a page's versions in other languages.
const homeAlternates = languages.flatMap((language) => language.hreflang.map((code) => [code, url(language)]));
const legalAlternates = (name) => languages.filter((language) => language === english || language.code.startsWith("zh"))
  .flatMap((language) => language.hreflang.map((code) => [code, `${origin}${legalOf(language).path}${name}/`]));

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
  const shots = ["overview", "after", "revenue", "stores", "widget"].map((name) => origin + asset(media(language, name)).url);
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
        image: `${origin}/apple-touch-icon.png`,
        screenshot: shots,
        featureList: [copy.hero.sub, copy.refresh.sub, copy.connect.sub, ...Object.values(copy.features).map((feature) => feature.sub), copy.privacy.sub],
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

function home(language) {
  const copy = copies[language.code];
  const m = (name) => media(language, name);
  const stickers = [["posthog", "s1"], ["revenuecat", "s2"], ["appstore", "s3"], ["googleplay", "s4"]]
    .map(([key, place]) => `<span class="sticker-logo ${place}"><img src="${asset(logo(key)).url}" width="64" height="64" alt=""></span>`).join("");
  const ways = platforms.map((platform, index) => {
    const signIn = platform.key === "stripe" && process.env.STRIPE_SIGN_IN === "1";
    const method = signIn ? copy.connect.ways[0] : copy.connect.ways[index];
    return `<li class="way"><img src="${asset(platform.logo).url}" width="56" height="56" alt=""><b>${platform.name}</b><span>${esc(method)}</span></li>`;
  }).join("");
  const feature = (key, shot, sticker) => {
    const f = copy.features[key];
    return `<article class="feature">
      ${title("h3", f.title, language, "t-feature")}
      <p>${esc(f.sub)}</p>
      <div class="shot">${phone(img(m(shot), copy.alt[key]))}${sticker}</div>
    </article>`;
  };
  const wordEm = emOf(copy.privacy.rows.map(([word]) => word), language);
  const facts = copy.privacy.rows.map(([word, note], index) => `<div class="fact">
      ${title("dt", word, language, "t-word", wordEm)}
      <dd>${esc(note)}${index === 2 ? ` <a class="code-link" href="${repo}">${esc(copy.privacy.code)}${icons.arrow}</a>` : ""}</dd>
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
      ${languageMenu(language, copy)}
    </nav>
  </header>
  <main id="top">
  <section class="intro wrap">
    <div class="pitch">
      ${title("h1", copy.hero.title, language, "t-hero")}
      <p class="lead">${esc(copy.hero.sub)}</p>
      ${badges(copy)}
    </div>
    <div class="stage">
      ${phone(img(m("overview"), copy.alt.overview, { eager: true }))}
      ${stickers}
      ${peek("hero-cat", {})}
    </div>
  </section>
  <ul class="trust">${copy.trust.map((label, index) => `<li>${icons.trust[index]}<b>${esc(label)}</b></li>`).join("")}</ul>
</div>

<section class="band ink refresh">
  <div class="wrap split">
    <div class="pitch">
      ${title("h2", copy.refresh.title, language, "t-section")}
      <p class="lead">${esc(copy.refresh.sub)}</p>
    </div>
    <div class="demo" data-state="rest">
      ${phone(`${img(m("overview"), copy.alt.refreshBefore, { className: "before" })}${img(m("after"), copy.alt.refreshAfter, { className: "after" })}`,
        `<div class="demo-cat">${catHead({ both: true })}</div>
        <button class="push" type="button" aria-label="${esc(copy.refresh.button)}">${refreshArrow}</button>
        <div class="demo-paws">${paws}</div>`)}
    </div>
  </div>
</section>

<section class="band paper connect">
  <div class="wrap">
    <div class="pitch">
      ${title("h2", copy.connect.title, language, "t-section")}
      <p class="lead">${esc(copy.connect.sub)}</p>
    </div>
    <div class="flow">
      <ul class="ways">${ways}</ul>
      <svg class="flow-arrow" viewBox="0 0 120 130" aria-hidden="true"><path d="M60 6V112M24 80L60 116L96 80"/></svg>
      <figure class="card-shot">${img(m("card"), copy.alt.card)}${peek("card-cat", { happy: true, sniff: true })}</figure>
    </div>
  </div>
</section>

<section class="band yellow features">
  <div class="wrap trio">
    ${feature("revenue", "revenue", "")}
    ${feature("stores", "stores", `<span class="sticker stars" aria-hidden="true">${icons.star.repeat(5)}</span>`)}
    ${feature("widgets", "widget", `<span class="sticker pro" aria-hidden="true">PRO</span>`)}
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
    <div class="qa">${copy.faq.items.map(({ q, a }) => `<details><summary><h3>${esc(q)}</h3><span class="plus" aria-hidden="true"></span></summary><p>${esc(a)}</p></details>`).join("")}</div>
  </div>
</section>

<section class="band yellow final">
  <div class="wrap center">
    ${title("h2", copy.final.title, language, "t-final")}
    ${badges(copy)}
  </div>
</section>
</main>
${footer(copy, language)}
${pageScript}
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
  const switcher = other
    ? `<a class="switch" href="${other.path}" hreflang="${other.language.code}" lang="${other.language.code}" data-lang="${other.language.code}">${icons.globe}<span>${esc(copies[other.language.code].name)}</span></a>`
    : "";
  return `${head(language, copy, { title: pageTitle, description, path, noindex, alternates, script, og: false })}
</head>
<body class="doc">
<header class="bar wrap">${brand(language.path)}${switcher}</header>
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

${en.faq.items[0].a}

- Status: coming soon to the App Store (iPhone); Android to follow.
- Also listed as "Snuffle: App Metrics & Reviews".
- Website in ${languages.length} languages; contact ${email}.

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
