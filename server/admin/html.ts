// Server-rendered pages: every interpolated value is escaped unless it is already `Html`, and no page runs script.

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

const NAV: [path: string, label: string][] = [
  ["/", "概览"],
  ["/rules", "规则"],
  ["/runs", "运行"],
  ["/accounts", "账户"],
  ["/feedback", "反馈"],
  ["/config", "设置"],
];

/** A page; `nav` is the current section, or null for the signed-out pages. */
export function page(title: string, body: Html, nav: string | null, status = 200, headers: Record<string, string> = {}) {
  const links = nav === null
    ? ""
    : html`<nav>${NAV.map(([path, label]) => html`<a href="${path}"${path === nav ? new Html(' class="on"') : ""}>${label}</a>`)}
        <form method="post" action="/logout"><button class="link">退出</button></form></nav>`;
  const document = html`<!doctype html>
<html lang="zh-Hans"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex"><title>${title} · Snuffle 后台</title><style>${new Html(CSS)}</style></head>
<body>${links}<main><h1>${title}</h1>${body}</main></body></html>`;
  return new Response(document.value, { status, headers: { ...HEADERS, ...headers } });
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
  if (rows.length === 0) return html`<p class="muted">${empty}</p>`;
  return html`<div class="scroll"><table><thead><tr>${head.map((h) => html`<th>${h}</th>`)}</tr></thead>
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

const CSS = `
:root{color-scheme:light dark;--ink:#141414;--muted:#77736c;--line:#e4e1da;--card:#fff;--bg:#f5f4f0;--accent:#ffdc2e;--bad:#b3261e;--good:#18794e}
@media (prefers-color-scheme:dark){:root{--ink:#f1efe9;--muted:#a19d95;--line:#34322e;--card:#1d1c1a;--bg:#121110;--bad:#ff8a80;--good:#6fdc9c}}
*{box-sizing:border-box}body{margin:0;font:14px/1.5 -apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif;color:var(--ink);background:var(--bg)}
nav{display:flex;gap:4px;align-items:center;padding:10px 16px;border-bottom:1px solid var(--line);background:var(--card);position:sticky;top:0}
nav a{color:var(--ink);text-decoration:none;padding:6px 12px;border-radius:99px;font-weight:600}nav a.on{background:var(--ink);color:var(--bg)}
nav form{margin-left:auto}main{max-width:1180px;margin:0 auto;padding:20px 16px 60px}h1{font-size:26px;margin:4px 0 18px}
h2{font-size:17px;margin:28px 0 10px}a{color:inherit}.muted{color:var(--muted)}.bad{color:var(--bad)}.good{color:var(--good)}
.cards{display:grid;grid-template-columns:repeat(auto-fill,minmax(170px,1fr));gap:10px}
.card{background:var(--card);border:1px solid var(--line);border-radius:14px;padding:12px 14px}.card b{display:block;font-size:22px}
.scroll{overflow-x:auto;background:var(--card);border:1px solid var(--line);border-radius:14px}
table{border-collapse:collapse;width:100%;font-variant-numeric:tabular-nums}th,td{padding:7px 10px;border-bottom:1px solid var(--line);text-align:left;white-space:nowrap;vertical-align:top}
th{font-weight:600;color:var(--muted);font-size:12px}tr:last-child td{border-bottom:0}.wrap{white-space:normal;min-width:240px;max-width:520px}
pre{background:var(--card);border:1px solid var(--line);border-radius:12px;padding:12px;overflow-x:auto;white-space:pre-wrap;word-break:break-word;font-size:12.5px}
details{margin:6px 0}summary{cursor:pointer;font-weight:600}
form.inline{display:flex;gap:6px;align-items:center;margin:0}input,select{font:inherit;padding:5px 8px;border:1px solid var(--line);border-radius:8px;background:var(--card);color:var(--ink)}
input[type=number]{width:110px}button{font:inherit;font-weight:600;padding:6px 14px;border-radius:99px;border:0;background:var(--ink);color:var(--bg);cursor:pointer}
button.link{background:none;color:var(--muted);padding:6px 8px}button.danger{background:var(--bad)}.filters{display:flex;gap:8px;flex-wrap:wrap;margin-bottom:12px}
textarea{width:100%;min-height:460px;font:12.5px/1.45 ui-monospace,Menlo,monospace;padding:12px;border:1px solid var(--line);border-radius:12px;background:var(--card);color:var(--ink)}
ul{margin:6px 0;padding-left:20px}.note ul{margin:6px 0 0}
.note{background:var(--accent);color:#141414;border-radius:12px;padding:10px 14px;margin-bottom:14px}.step{border-left:3px solid var(--line);padding-left:12px;margin:12px 0}
`;
