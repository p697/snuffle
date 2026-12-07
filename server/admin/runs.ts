// Runs of official models and of rules (questions asked with a person's own key never reach the server): how each
// route and arm does, the list, and one run with its calls, searches and point movements.
import { environmentLabel, environmentTabs, inScope, type Scope, scope } from "./environment.ts";
import { count, type Html, html, money, page, percent, seconds, short, table, time } from "./html.ts";
import { utcDay } from "../src/store.ts";

const PAGE = 100;

export interface Run {
  id: string;
  account_id: string;
  wallet_id: string;
  environment: string;
  plan: string;
  pool: string;
  feature: string;
  route: string;
  arm: string;
  model: string | null;
  effort: string | null;
  policy_version: number;
  conversation_id: string | null;
  status: string;
  day: string;
  build: number;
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
  points: number;
  allowance: number;
  bonus: number;
  first_byte_ms: number | null;
  latency_ms: number | null;
  rating: number | null;
  error: string | null;
  created_at: string;
  finished_at: string | null;
}

export const STATUS: Record<string, string> = { running: "进行中", answered: "答完", failed: "失败", stopped: "中止" };

export const status = (row: { status: string }) =>
  html`<span class="status ${row.status === "failed" ? "bad" : row.status === "answered" ? "good" : ""}">${STATUS[row.status] ?? row.status}</span>`;

export const points = (row: { points: number; bonus: number }) =>
  html`${row.points.toFixed(1)}${row.bonus ? html` <span class="muted">（包 ${row.bonus.toFixed(1)}）</span>` : ""}`;

const rating = (value: number | null) => (value === 1 ? "👍" : value === -1 ? "👎" : "");

export function runRow(row: Run, withAccount = true): Html[] {
  return [
    html`<a href="/runs/${row.id}">${time(row.created_at)}</a>`,
    status(row),
    ...(withAccount ? [html`<a href="/accounts/${encodeURIComponent(row.account_id)}">${short(row.account_id)}</a>`] : []),
    html`${environmentLabel(row.environment)}`,
    html`${row.plan}`,
    html`${row.feature}`,
    html`${row.arm}${row.model ? html` <span class="muted">${row.model} · ${row.effort}</span>` : ""}`,
    html`${row.calls}`,
    html`<div class="wrap">${row.tools ?? ""}</div>`,
    html`${row.web_searches}`,
    points(row),
    html`${money(row.cost_usd)}`,
    html`${seconds(row.latency_ms)}`,
    html`${rating(row.rating)}`,
    html`<span class="bad">${row.error ?? ""}</span>`,
  ];
}

export const RUN_HEAD = ["时间", "状态", "账户", "环境", "套餐", "功能", "分组", "调用", "工具", "联网", "积分", "成本", "耗时", "评价", "错误"];

interface Quality {
  route: string;
  arm: string;
  model: string | null;
  effort: string | null;
  runs: number;
  answered: number;
  failed: number;
  stopped: number;
  points: number;
  cost: number;
  rated: number;
  liked: number;
  followed: number;
  p50: number | null;
  p90: number | null;
}

/** How each route and arm did over the last 7 UTC days: what an experiment between arms is judged on. */
async function quality(db: D1Database, now: Date, env: Scope): Promise<Html> {
  const since = utcDay(new Date(now.getTime() - 6 * 86_400_000));
  const [groups, latency] = await db.batch([
    db.prepare(
      `SELECT route, arm, model, effort, count(*) AS runs, sum(status = 'answered') AS answered, sum(status = 'failed') AS failed,
              sum(status = 'stopped') AS stopped, sum(points) AS points, sum(cost_usd) AS cost,
              count(rating) AS rated, coalesce(sum(rating = 1), 0) AS liked,
              sum(conversation_id IS NOT NULL AND EXISTS (SELECT 1 FROM runs AS later
                    WHERE later.conversation_id = runs.conversation_id AND later.environment = runs.environment AND later.created_at > runs.created_at)) AS followed
         FROM runs WHERE day >= ?1 AND ${inScope(env)} AND status <> 'running'
        GROUP BY route, arm, model, effort ORDER BY route, runs DESC`,
    ).bind(since),
    db.prepare(
      `WITH ranked AS (
         SELECT route, arm, latency_ms AS ms, row_number() OVER (PARTITION BY route, arm ORDER BY latency_ms) AS i,
                count(*) OVER (PARTITION BY route, arm) AS n
           FROM runs WHERE day >= ?1 AND ${inScope(env)} AND status = 'answered' AND latency_ms IS NOT NULL)
       SELECT route, arm, min(CASE WHEN i > n / 2 THEN ms END) AS p50, min(CASE WHEN i > n * 9 / 10 THEN ms END) AS p90
         FROM ranked GROUP BY route, arm`,
    ).bind(since),
  ]);
  const speed = new Map((latency.results as { route: string; arm: string; p50: number; p90: number }[])
    .map((row) => [`${row.route}|${row.arm}`, row]));
  const rows = (groups.results as unknown as Quality[]).map((row) => {
    const timing = speed.get(`${row.route}|${row.arm}`);
    return [
      html`<a href="/runs?${new URLSearchParams({ env, route: row.route, arm: row.arm })}">${row.route}</a>`,
      html`${row.arm}${row.model ? html` <span class="muted">${row.model} · ${row.effort}</span>` : ""}`,
      html`${count(row.runs)}`,
      html`${percent(row.answered, row.runs)} / <span class="${row.failed ? "bad" : ""}">${percent(row.failed, row.runs)}</span> / ${percent(row.stopped, row.runs)}`,
      html`${seconds(timing?.p50)} / ${seconds(timing?.p90)}`,
      html`${(row.points / row.runs).toFixed(1)}`,
      html`${money(row.cost / row.runs)}`,
      html`${percent(row.liked, row.rated)} <span class="muted">（${count(row.rated)}）</span>`,
      html`${percent(row.followed, row.runs)}`,
    ];
  });
  return html`<h2>近 7 天各路由</h2>
    ${table(["路由", "分组", "次数", "答完 / 失败 / 中止", "耗时 p50 / p90", "每次积分", "每次成本", "👍 占评价", "有追问"], rows, "近 7 天没有运行")}`;
}

export async function runsPage(db: D1Database, url: URL, now: Date) {
  const filters = {
    status: url.searchParams.get("status") ?? "",
    plan: url.searchParams.get("plan") ?? "",
    feature: url.searchParams.get("feature") ?? "",
    route: url.searchParams.get("route") ?? "",
    arm: url.searchParams.get("arm") ?? "",
    day: url.searchParams.get("day") ?? "",
    before: url.searchParams.get("before") ?? "",
  };
  const env = scope(url);
  const where = [inScope(env)];
  const params: string[] = [];
  if (filters.status in STATUS) where.push(`status = ?${params.push(filters.status)}`);
  for (const key of ["plan", "feature", "route", "arm"] as const) {
    if (/^[\w*/-]{1,40}$/.test(filters[key])) where.push(`${key} = ?${params.push(filters[key])}`);
  }
  if (/^\d{4}-\d{2}-\d{2}$/.test(filters.day)) where.push(`day = ?${params.push(filters.day)}`);
  if (/^\d{4}-\d{2}-\d{2}T[\d:.]+Z$/.test(filters.before)) where.push(`created_at < ?${params.push(filters.before)}`);
  const { results } = await db.prepare(
    `SELECT * FROM runs WHERE ${where.join(" AND ")} ORDER BY day DESC, created_at DESC LIMIT ${PAGE}`,
  ).bind(...params).all<Run>();

  const field = (name: keyof typeof filters, placeholder: string) =>
    html`<label>${placeholder}<input name="${name}" type="${name === "day" ? "date" : "text"}" value="${filters[name]}" size="10"></label>`;
  const more = results.length === PAGE
    ? html`<p><a href="?${new URLSearchParams({ ...filters, env, before: results.at(-1)!.created_at })}">更早 →</a></p>`
    : "";
  return page("运行", html`
    ${environmentTabs(url)}
    <form class="filters controls" method="get">
      <input type="hidden" name="env" value="${env}">
      <label>状态<select name="status"><option value="">全部状态</option>${Object.entries(STATUS).map(([value, label]) =>
        html`<option value="${value}"${value === filters.status ? html` selected` : ""}>${label}</option>`)}</select></label>
      ${field("plan", "套餐")}${field("feature", "功能")}${field("route", "路由")}${field("arm", "分组")}${field("day", "UTC 日期")}
      <button>筛选</button>${Object.values(filters).some(Boolean) ? html`<a href="/runs?env=${env}">清除筛选</a>` : ""}</form>
    ${table(RUN_HEAD, results.map((row) => runRow(row)))}
    ${more}
    <p class="muted">官方模型和规则的运行；自带模型的提问不经过服务器。时间是 UTC。</p>
    ${await quality(db, now, env)}`, { path: "/runs", env });
}

export async function runPage(db: D1Database, id: string) {
  const [found, calls, moves, feedback] = await db.batch([
    db.prepare("SELECT * FROM runs WHERE id = ?1").bind(id),
    db.prepare("SELECT * FROM calls WHERE run_id = ?1 ORDER BY id").bind(id),
    db.prepare("SELECT * FROM adjust WHERE run_id = ?1 ORDER BY id").bind(id),
    db.prepare("SELECT id, created_at FROM feedback WHERE run_id = ?1 ORDER BY id").bind(id),
  ]);
  const row = found.results[0] as Run | undefined;
  if (!row) return null;
  const conversation = row.conversation_id
    ? (await db.prepare("SELECT * FROM runs WHERE conversation_id = ?1 ORDER BY created_at LIMIT 50").bind(row.conversation_id).all<Run>()).results
    : [];
  const facts: [string, unknown][] = [
    ["环境", environmentLabel(row.environment)],
    ["账户", html`<a href="/accounts/${encodeURIComponent(row.account_id)}">${row.account_id}</a> · ${row.plan}（${row.pool === "free" ? "免费池" : "付费池"}）`],
    ["功能", row.feature],
    ["路由", html`${row.route} → ${row.arm}${row.model ? ` · ${row.model} · ${row.effort}` : "（不调模型）"} · 规则 <a href="/rules">v${row.policy_version}</a>`],
    ["状态", html`${status(row)} ${rating(row.rating)}`],
    ["App 构建", row.build],
    ["开始 / 结束", `${row.created_at} → ${row.finished_at ?? "–"}`],
    ["首字节 / 耗时", `${seconds(row.first_byte_ms)} / ${seconds(row.latency_ms)}`],
    ["调用 / 工具调用 / 联网", `${row.calls} / ${row.tool_calls} / ${row.web_searches}`],
    ["工具", row.tools ?? "–"],
    ["Token 输入/缓存读/缓存写/输出（推理）",
      `${count(row.input_tokens)} / ${count(row.cached_tokens)} / ${count(row.written_tokens)} / ${count(row.output_tokens)}（${count(row.reasoning_tokens)}）`],
    ["积分", html`${row.points.toFixed(2)}（这一期 ${row.allowance.toFixed(2)} · 加油包 ${row.bonus.toFixed(2)}）`],
    ["成本", money(row.cost_usd)],
    ["错误", row.error ?? "–"],
  ];
  const callRows = (calls.results as any[]).map((call) => [
    html`${call.kind === "model" ? `#${call.n}` : "联网"}`, html`${time(call.started_at)}`, html`${seconds(call.ms)}`,
    html`${seconds(call.first_byte_ms)}`,
    html`${call.model ?? "–"}${call.fallback ? "（替补）" : ""}`, html`${call.outcome}`, html`${call.tools ?? ""}`,
    call.kind === "model"
      ? html`${count(call.input_tokens)} / ${count(call.cached_tokens)} / ${count(call.written_tokens)} / ${count(call.output_tokens)}${call.estimated ? html` <span class="muted">估</span>` : ""}`
      : html`${call.results} 条`,
    html`${call.points.toFixed(2)}`, html`${money(call.cost_usd)}`, html`<span class="bad">${call.error ?? ""}</span>`,
  ]);
  const moveRows = (moves.results as any[]).map((move) => [
    html`${time(move.at)}`, html`${KIND[move.kind] ?? move.kind}`, html`${(-move.allowance).toFixed(2)}`, html`${(-move.bonus).toFixed(2)}`,
  ]);
  const reports = (feedback.results as { id: number; created_at: string }[])
    .map((report) => html`<a href="/feedback/${report.id}">反馈 #${report.id}（${time(report.created_at)}）</a> `);
  return page(`运行 ${short(id)}`, html`
    <dl class="facts">${facts.map(([label, value]) => html`<div><dt>${label}</dt><dd>${value}</dd></div>`)}</dl>
    ${reports.length ? html`<p>${reports}</p>` : ""}
    <h2>调用和联网</h2>
    ${table(["#", "开始", "用时", "首字节", "模型或服务", "结果", "工具", "输入/缓存读/缓存写/输出", "积分", "成本", "错误"], callRows, "明细已过 30 天")}
    ${moveRows.length ? html`<h2>积分调整</h2>${table(["时间", "种类", "这一期", "加油包"], moveRows)}` : ""}
    ${conversation.length > 1 ? html`<h2>同一段对话</h2>${table(RUN_HEAD.filter((h) => h !== "账户"), conversation.map((run) => runRow(run, false)))}` : ""}`, { path: "/runs", env: row.environment });
}

/** Kinds of `adjust` rows; amounts are shown as points given (positive) or taken (negative). */
export const KIND: Record<string, string> = {
  run_fee: "运行费", refund: "失败退回", pack: "加油包", pack_revoked: "加油包退款", grant: "赠送", reset: "重置这一期",
};
