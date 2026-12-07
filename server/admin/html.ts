// Server-rendered pages: every interpolated value is escaped unless it is already `Html`, and no page runs script.

import { styles } from "./styles.ts";

export class Html {
  constructor(readonly value: string) {}
}

export function html(strings: TemplateStringsArray, ...values: unknown[]): Html {
  let out = strings[0];
  values.forEach((value, index) => {
    out += render(value) + strings[index + 1];
  });
  return new Html(out);
}

function render(value: unknown): string {
  if (value instanceof Html) return value.value;
  if (Array.isArray(value)) return value.map(render).join("");
  if (value === null || value === undefined || value === false) return "";
  return escape(String(value));
}

export function escape(text: string): string {
  return text.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]!);
}

const HEADERS = {
  "content-type": "text/html; charset=utf-8",
  "cache-control": "no-store",
  "content-security-policy":
    "default-src 'none'; style-src 'unsafe-inline'; img-src 'self'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'",
  // Not no-referrer: browsers then send `Origin: null` with form posts, which sameOrigin() must refuse.
  "referrer-policy": "same-origin",
  "x-content-type-options": "nosniff",
};

const NAV = [
  { group: "工作台", items: [
    { path: "/", label: "概览", glyph: "M3 3h7v7H3z M14 3h7v7h-7z M3 14h7v7H3z M14 14h7v7h-7z" },
  ] },
  { group: "排查", items: [
    { path: "/runs", label: "运行", glyph: "M2 12h5l3-8 4 16 3-8h5" },
    { path: "/accounts", label: "账户", glyph: "M16 8a4 4 0 1 1-8 0 4 4 0 0 1 8 0 M4 21v-2a8 6 0 0 1 16 0v2" },
    { path: "/feedback", label: "反馈", glyph: "M4 4h16v13H10l-6 4z M8 9h8 M8 12h5" },
  ] },
  { group: "管理", items: [
    { path: "/models", label: "模型", glyph: "M12 3l9 5-9 5-9-5z M3 12l9 5 9-5 M3 16l9 5 9-5" },
    { path: "/rules", label: "规则", glyph: "M5 3h10l4 4v14H5z M14 3v5h5 M8 12h8 M8 16h6" },
    { path: "/config", label: "设置", glyph: "M3 7h7m5 0h6 M3 17h12m5 0h1 M14 7a2 2 0 1 1-4 0 2 2 0 0 1 4 0 M19 17a2 2 0 1 1-4 0 2 2 0 0 1 4 0" },
  ] },
];

function icon(path: string) {
  return html`<svg aria-hidden="true" width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor"
    stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><path d="${path}"/></svg>`;
}

// The cat from the app's model-official asset, in the default lemon accent.
const brand = html`<span class="mark" aria-hidden="true"><svg viewBox="4 2 112 102" width="32" height="32">
  <g fill="#121210"><path d="M17 54Q15 31 22 15Q25 6 33 12Q44 22 54 35Z M103 54Q105 31 98 15Q95 6 87 12Q76 22 66 35Z"/>
  <path d="M50 30H70C92 30 110 42 110 58V64C110 86 93 97 60 97S10 86 10 64V58C10 42 28 30 50 30Z"/></g>
  <g fill="#ffdd33"><rect x="32" y="50" width="16" height="22" rx="8"/><rect x="72" y="50" width="16" height="22" rx="8"/></g>
  <path stroke="#121210" stroke-width="4.8" stroke-linecap="round" d="M40 56v10m40-10v10"/></svg></span>
  <span class="wordmark">Snuffle<small>问问后台</small></span>`;

type Section = string | { path: string; env: string };

function workspace(title: string, body: Html, nav: Section) {
  const { path, env } = typeof nav === "string" ? { path: nav, env: "Production" } : nav;
  const link = (to: string) => env !== "Production" && ["/", "/accounts", "/runs"].includes(to)
    ? `${to}?${new URLSearchParams({ env })}` : to;
  const section = NAV.flatMap(group => group.items).find(item => item.path === path)!;
  return html`<a class="skip" href="#main">跳到内容</a><div class="shell"><aside>
    <a class="brand" href="${link("/")}">${brand}</a>
    <nav class="navigation" aria-label="主导航">${NAV.map(({ group, items }) => html`<div class="nav-group">
      <span class="nav-label">${group}</span>${items.map(item => html`<a href="${link(item.path)}"${path === item.path ? html` aria-current="page"` : ""}>
      ${icon(item.glyph)}${item.label}</a>`)}</div>`)}</nav>
    <form method="post" action="/logout"><button class="link">退出登录</button></form></aside>
    <main id="main"><header class="page-heading"><div>
    ${title !== section.label ? html`<a class="back" href="${link(path)}">← ${section.label}</a>` : ""}
    <h1>${title}</h1></div>
    ${path !== "/accounts" ? html`<form class="lookup" role="search" method="get" action="/accounts">
      ${icon("M16 10a6 6 0 1 1-12 0 6 6 0 0 1 12 0 M15 15l5 5")}
      <input type="hidden" name="env" value="all"><input type="search" name="q" aria-label="按账户 ID 开头查找" placeholder="跨环境查找账户 ID" required>
      <button aria-label="查找账户">→</button></form>` : ""}</header>${body}</main></div>`;
}

/** A page; nav is the current section, or null for a standalone message or sign-in page. */
export function page(title: string, body: Html, nav: Section | null, status = 200, headers: Record<string, string> = {}) {
  const content = nav === null
    ? html`<main class="standalone"><div class="auth-card"><div class="brand">${brand}</div><h1>${title}</h1>${body}</div></main>`
    : workspace(title, body, nav);
  const document = html`<!doctype html>
<html lang="zh-Hans"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex"><title>${title} · Snuffle 后台</title><style>${new Html(styles)}</style></head>
<body>${content}</body></html>`;
  return new Response(document.value, { status, headers: { ...HEADERS, ...headers } });
}

export function sectionLinks(items: [id: string, label: string][]) {
  return html`<nav class="section-links" aria-label="页内导航">${items.map(([id, label]) => html`<a href="#${id}">${label}</a>`)}</nav>`;
}

export function redirect(location: string, headers: Record<string, string> = {}) {
  return new Response(null, { status: 303, headers: { location, "cache-control": "no-store", ...headers } });
}

// Formatting ------------------------------------------------------------------------------------------------------

export const money = (usd: number | null | undefined, digits = 4) => `$${(usd ?? 0).toFixed(digits)}`;
export const count = (n: number | null | undefined) => (n ?? 0).toLocaleString("en-US");
export const seconds = (ms: number | null | undefined) => (ms === null || ms === undefined ? "–" : `${(ms / 1000).toFixed(1)} s`);
/** UTC, to the minute: "12-03 05:24". */
export const time = (iso: string | null | undefined) => (iso ? `${iso.slice(5, 10)} ${iso.slice(11, 16)}` : "–");
/** Account ids are long: the first characters tell them apart. */
export const short = (id: string) => (id.length > 14 ? `${id.slice(0, 12)}…` : id);
export const percent = (part: number, whole: number) => (whole > 0 ? `${Math.round((part / whole) * 100)}%` : "–");

export function table(head: string[], rows: Html[][], empty = "没有记录") {
  if (rows.length === 0) return html`<p class="empty">${empty}</p>`;
  return html`<div class="scroll"><table><thead><tr>${head.map((h) => html`<th scope="col">${h}</th>`)}</tr></thead>
    <tbody>${rows.map((row) => html`<tr>${row.map((cell) => html`<td>${cell}</td>`)}</tr>`)}</tbody></table></div>`;
}

export function pretty(json: string | null | undefined) {
  if (!json) return "";
  try {
    return JSON.stringify(JSON.parse(json), null, 2);
  } catch {
    return json;
  }
}
