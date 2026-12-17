// Inlined by the builder so negotiation runs before the first paint and never needs a network request.
export function preferredLanguage(tags, supported) {
  for (const tag of tags) {
    let locale;
    try { locale = new Intl.Locale(tag.replaceAll("_", "-")); } catch { continue; }
    const { language, region, script } = locale;
    if (language === "zh" || language === "yue") {
      const traditional = script ? script === "Hant" : language === "yue" || ["TW", "HK", "MO"].includes(region);
      return traditional ? "zh-Hant" : "zh-Hans";
    }
    if (language === "pt") return !region || region === "BR" ? "pt-BR" : "pt-PT";
    if (language === "es") return region === "ES" || region === "GQ" ? "es" : "es-419";
    if (supported.includes(language)) return language;
  }
  return "en";
}

export function route(preferredLanguage, paths, current, fallback) {
  const codes = Object.keys(paths);
  const browser = preferredLanguage(navigator.languages?.length ? navigator.languages : [navigator.language], codes);
  let saved;
  try { saved = localStorage.getItem("lang"); } catch {}
  const preferred = codes.includes(saved) ? saved : browser;
  const url = new URL(location.href);
  // Explicit URLs win. The English override also works when storage is disabled.
  if (current === "en" && !fallback && preferred !== "en" && url.searchParams.get("lang") !== "en") {
    location.replace(paths[preferred] + url.search + url.hash);
    return;
  }
  document.addEventListener("DOMContentLoaded", () => {
    if (fallback) {
      // OAuth callbacks and missing pages must never forward their query string or fragment.
      const code = codes.find(code => code !== "en" && url.pathname.startsWith(paths[code])) || preferred;
      const { title, note, rtl, footer } = fallback[code];
      document.documentElement.lang = code;
      document.documentElement.dir = rtl ? "rtl" : "ltr";
      document.title = "Snuffle · " + title;
      document.querySelector("h1").textContent = title;
      document.querySelector(".lost p").textContent = note;
      for (const link of document.querySelectorAll('a[href^="/"]')) {
        link.href = paths[code] + link.getAttribute("href").slice(1);
      }
      for (const key of Object.keys(footer)) document.querySelector("[data-footer=" + key + "]").textContent = footer[key];
      return;
    }
    if (current === "en" && url.searchParams.get("lang") === "en") {
      for (const link of document.querySelectorAll(".brand, .foot-links a[href^='/']")) {
        link.search = "?lang=en";
      }
    }
    const picker = document.querySelector(".languages");
    const summary = picker.querySelector("summary");
    const auto = picker.querySelector("button");
    auto.hidden = false;
    function close() { picker.open = false; }
    document.addEventListener("click", event => { if (!picker.contains(event.target)) close(); });
    picker.addEventListener("keydown", event => {
      if (event.key === "Escape") { close(); summary.focus(); }
    });
    picker.addEventListener("focusout", event => { if (event.relatedTarget && !picker.contains(event.relatedTarget)) close(); });
    picker.addEventListener("click", event => {
      const link = event.target.closest("[data-lang]");
      if (!link || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
      event.preventDefault();
      const code = link.dataset.lang || browser;
      const target = new URL(location.href);
      target.pathname = paths[code];
      target.searchParams.delete("lang");
      try {
        if (link === auto) localStorage.removeItem("lang");
        else localStorage.setItem("lang", code);
      } catch {
        if (code === "en") target.searchParams.set("lang", "en");
      }
      close();
      if (location.href !== target.href) location.assign(target.href);
    });
  });
}
