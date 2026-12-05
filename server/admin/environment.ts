import { html } from "./html.ts";

const labels = { Production: "正式", Sandbox: "沙盒", Xcode: "本地测试", Unknown: "未知", all: "全部环境" };
export type Scope = keyof typeof labels;

export function scope(url: URL): Scope {
  const value = url.searchParams.get("env");
  return value && Object.hasOwn(labels, value) ? value as Scope : "Production";
}

export function environmentLabel(value: string) {
  return Object.hasOwn(labels, value) && value !== "all" ? labels[value as Scope] : labels.Unknown;
}

// Only fixed SQL fragments. StoreKit may introduce new environment names.
export function inScope(env: Scope, column: "environment" | "a.environment" = "environment") {
  return env === "all" ? "1" : `${column} = '${env}'`;
}

// Purchases and packs retain the raw value from Apple. Free grants have no StoreKit environment.
export function transactionsInScope(env: Scope) {
  return env === "Unknown" ? "environment NOT IN ('Production', 'Sandbox', 'Xcode', 'test')" : inScope(env);
}

export function environmentTabs(url: URL) {
  const current = scope(url);
  return html`<nav class="section-links" aria-label="数据环境">${Object.entries(labels).map(([key, label]) => {
    const params = new URLSearchParams(url.search);
    params.delete("before");
    params.set("env", key);
    return html`<a href="?${params}"${key === current ? html` aria-current="page"` : ""}>${label}</a>`;
  })}</nav>`;
}
