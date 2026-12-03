// Official questions (own-model questions never reach the server), one question's calls and searches, and one account.
import { count, type Html, html, money, page, seconds, short, table, time } from "./html.ts";

const PAGE = 100;

interface Question {
  question_id: string;
  account_id: string;
  source: string;
  status: string;
  day: string;
  build: number;
  model: string;
  effort: string;
  calls: number;
  tool_calls: number;
  tools: string | null;
  web_searches: number;
  input_tokens: number;
  cached_tokens: number;
  written_tokens: number;
  output_tokens: number;
  reasoning_tokens: number;
  cost_usd: number;
  latency_ms: number | null;
  error: string | null;
  created_at: string;
  finished_at: string | null;
  purchase_id: string | null;
  install_id: string;
}

const STATUS: Record<string, string> = { running: "进行中", answered: "答完", failed: "失败", stopped: "中止" };
const SOURCE: Record<string, string> = { trial: "试问", allowance: "月额", pack: "加油包" };

const status = (row: { status: string }) =>
  html`<span class="${row.status === "failed" ? "bad" : row.status === "answered" ? "good" : ""}">${STATUS[row.status] ?? row.status}</span>`;

const tokens = (row: Question) => `${count(row.input_tokens)} / ${count(row.cached_tokens)} / ${count(row.output_tokens)}`;

function questionRow(row: Question, withAccount = true): Html[] {
  return [
    html`<a href="/questions/${row.question_id}">${time(row.created_at)}</a>`,
    ...(withAccount ? [html`<a href="/accounts/${encodeURIComponent(row.account_id)}">${short(row.account_id)}</a>`] : []),
    html`${SOURCE[row.source] ?? row.source}`,
    status(row),
    html`${row.model} · ${row.effort}`,
    html`${row.calls}`,
    html`${row.tools ?? ""}`,
    html`${row.web_searches}`,
    html`${tokens(row)}`,
    html`${money(row.cost_usd)}`,
    html`${seconds(row.latency_ms)}`,
    html`<span class="bad">${row.error ?? ""}</span>`,
  ];
}

const HEAD = ["时间", "账户", "来源", "状态", "模型", "调用", "工具", "搜索", "输入/缓存/输出", "花费", "耗时", "错误"];

export async function questions(db: D1Database, url: URL) {
  const filters = {
    status: url.searchParams.get("status") ?? "",
    source: url.searchParams.get("source") ?? "",
    day: url.searchParams.get("day") ?? "",
    before: url.searchParams.get("before") ?? "",
  };
  const where: string[] = [];
  const params: string[] = [];
  if (filters.status in STATUS) where.push(`status = ?${params.push(filters.status)}`);
  if (filters.source in SOURCE) where.push(`source = ?${params.push(filters.source)}`);
  if (/^\d{4}-\d{2}-\d{2}$/.test(filters.day)) where.push(`day = ?${params.push(filters.day)}`);
  if (/^\d{4}-\d{2}-\d{2}T[\d:.]+Z$/.test(filters.before)) where.push(`created_at < ?${params.push(filters.before)}`);
  const { results } = await db.prepare(
    `SELECT * FROM questions ${where.length ? `WHERE ${where.join(" AND ")}` : ""} ORDER BY created_at DESC LIMIT ${PAGE}`,
  ).bind(...params).all<Question>();

  const select = (name: string, options: Record<string, string>, current: string) =>
    html`<select name="${name}"><option value="">全部</option>${Object.entries(options).map(([value, label]) =>
      html`<option value="${value}"${value === current ? html` selected` : ""}>${label}</option>`)}</select>`;
  const more = results.length === PAGE
    ? html`<p><a href="?${new URLSearchParams({ ...filters, before: results.at(-1)!.created_at }).toString()}">更早 →</a></p>`
    : "";

  return page("提问", html`
    <form class="filters" method="get">${select("status", STATUS, filters.status)}${select("source", SOURCE, filters.source)}
      <input name="day" placeholder="UTC 日期 2026-12-03" value="${filters.day}"><button>筛选</button></form>
    ${table(HEAD, results.map((row) => questionRow(row)))}
    ${more}
    <p class="muted">只有官方模型的提问；时间是 UTC。</p>`, "/questions");
}

export async function question(db: D1Database, id: string) {
  const [found, calls, searches, feedback] = await db.batch([
    db.prepare("SELECT * FROM questions WHERE question_id = ?1").bind(id),
    db.prepare("SELECT * FROM model_calls WHERE question_id = ?1 ORDER BY call").bind(id),
    db.prepare("SELECT * FROM searches WHERE question_id = ?1 ORDER BY id").bind(id),
    db.prepare("SELECT id, created_at FROM feedback WHERE question_id = ?1 ORDER BY id").bind(id),
  ]);
  const row = found.results[0] as Question | undefined;
  if (!row) return null;
  const facts: [string, unknown][] = [
    ["账户", html`<a href="/accounts/${encodeURIComponent(row.account_id)}">${row.account_id}</a>`],
    ["来源", `${SOURCE[row.source] ?? row.source}${row.purchase_id ? `（购买 ${row.purchase_id}）` : ""}`],
    ["状态", status(row)],
    ["模型", `${row.model} · ${row.effort}`],
    ["App 构建", row.build],
    ["开始 / 结束", `${row.created_at} → ${row.finished_at ?? "–"}`],
    ["耗时", seconds(row.latency_ms)],
    ["调用 / 工具调用", `${row.calls} / ${row.tool_calls}`],
    ["工具", row.tools ?? "–"],
    ["Token 输入/缓存读/缓存写/输出（推理）", `${count(row.input_tokens)} / ${count(row.cached_tokens)} / ${count(row.written_tokens)} / ${count(row.output_tokens)}（${count(row.reasoning_tokens)}）`],
    ["花费", money(row.cost_usd)],
    ["错误", row.error ?? "–"],
  ];
  const callRows = (calls.results as any[]).map((call) => [
    html`${call.call}`, html`${time(call.started_at)}`, html`${seconds(call.ms)}`, html`${seconds(call.first_byte_ms)}`,
    html`${call.outcome}`, html`${call.tools ?? ""}`,
    html`${count(call.input_tokens)} / ${count(call.cached_tokens)} / ${count(call.written_tokens)} / ${count(call.output_tokens)}${call.estimated ? html` <span class="muted">估</span>` : ""}`,
    html`${money(call.cost_usd)}`, html`<span class="bad">${call.error ?? ""}</span>`,
  ]);
  const searchRows = (searches.results as any[]).map((search) => [
    html`${time(search.created_at)}`, html`${search.provider ?? "–"}${search.fallback ? "（替补）" : ""}`, html`${search.outcome}`,
    html`${search.results}`, html`${seconds(search.ms)}`, html`${money(search.cost_usd)}`, html`<span class="bad">${search.error ?? ""}</span>`,
  ]);
  const reports = (feedback.results as { id: number; created_at: string }[])
    .map((report) => html`<a href="/feedback/${report.id}">反馈 #${report.id}（${time(report.created_at)}）</a> `);
  return page(`提问 ${short(id)}`, html`
    ${table(["", ""], facts.map(([label, value]) => [html`${label}`, html`${value}`]))}
    ${reports.length ? html`<p>${reports}</p>` : ""}
    <h2>模型调用</h2>
    ${table(["#", "开始", "用时", "首字节", "结果", "工具", "输入/缓存读/缓存写/输出", "花费", "错误"], callRows, "明细已过 90 天")}
    <h2>网页搜索</h2>
    ${table(["时间", "服务", "结果", "条数", "用时", "花费", "失败原因"], searchRows, "没有搜索")}`, "/questions");
}

export async function account(db: D1Database, id: string, now: Date) {
  const [summary, recent, purchases, packs, feedback, searches] = await db.batch([
    db.prepare(
      `SELECT count(*) AS n, sum(source = 'trial') AS trial, sum(source = 'allowance') AS allowance, sum(source = 'pack') AS pack,
              sum(status = 'answered') AS answered, sum(cost_usd) AS cost, min(created_at) AS first, max(created_at) AS last
         FROM questions WHERE account_id = ?1`,
    ).bind(id),
    db.prepare(`SELECT * FROM questions WHERE account_id = ?1 ORDER BY created_at DESC LIMIT ${PAGE}`).bind(id),
    db.prepare("SELECT * FROM purchases WHERE account_id = ?1 ORDER BY purchase_date DESC").bind(id),
    db.prepare("SELECT * FROM packs WHERE account_id = ?1 ORDER BY redeemed_at DESC").bind(id),
    db.prepare("SELECT id, note, created_at FROM feedback WHERE account_id = ?1 ORDER BY id DESC").bind(id),
    db.prepare("SELECT count(*) AS n FROM searches WHERE account_id = ?1 AND byok = 1 AND day = ?2").bind(id, now.toISOString().slice(0, 10)),
  ]);
  const s = summary.results[0] as any;
  if (!s.n && !purchases.results.length && !packs.results.length && !feedback.results.length) return null;
  const purchaseRows = (purchases.results as any[]).map((p) => [
    html`${p.product_id}`, html`${p.environment}`, html`${time(p.purchase_date)}`, html`${time(p.expires_at)}`,
    html`<span class="bad">${p.revoked_at ? `退款 ${time(p.revoked_at)}` : ""}</span>`, html`${p.original_transaction_id}`,
  ]);
  const packRows = (packs.results as any[]).map((p) => [
    html`${time(p.redeemed_at)}`, html`${p.environment === "test" ? "测试包" : p.environment}`, html`${p.questions}`,
    html`<span class="bad">${p.revoked_at ? `退款 ${time(p.revoked_at)}` : ""}</span>`, html`${p.transaction_id}`,
  ]);
  const reports = (feedback.results as any[]).map((f) => [html`<a href="/feedback/${f.id}">${time(f.created_at)}</a>`, html`${f.note ?? ""}`]);
  return page(`账户 ${short(id)}`, html`
    <p class="muted">${id}</p>
    <div class="cards">
      <div class="card">官方提问<b>${count(s.n)}</b><span class="muted">答完 ${count(s.answered)}</span></div>
      <div class="card">试问 / 月额 / 加油包<b>${count(s.trial)} / ${count(s.allowance)} / ${count(s.pack)}</b><span class="muted">含失败和中止</span></div>
      <div class="card">花费<b>${money(s.cost, 3)}</b><span class="muted">${time(s.first)} → ${time(s.last)}</span></div>
      <div class="card">今天自带模型搜索<b>${count((searches.results[0] as any).n)}</b></div>
    </div>
    <h2>Pro 购买</h2>${table(["产品", "环境", "购买", "到期", "", "原始交易"], purchaseRows, "没有")}
    <h2>加油包</h2>${table(["兑换", "种类", "次数", "", "交易"], packRows, "没有")}
    <h2>反馈</h2>${table(["时间", "备注"], reports, "没有")}
    <h2>最近的提问</h2>${table(HEAD.filter((h) => h !== "账户"), (recent.results as unknown as Question[]).map((row) => questionRow(row, false)))}`, "/questions");
}
