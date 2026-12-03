// The overview: today against the ceiling, the last 14 UTC days, and what people bought.
import { utcDay } from "../src/store.ts";
import { count, type Html, html, money, page, percent, seconds, table } from "./html.ts";

const DAYS = 14;

interface Day {
  day: string;
  questions: number;
  answered: number;
  failed: number;
  stopped: number;
  trial: number;
  allowance: number;
  pack: number;
  accounts: number;
}

export async function overview(db: D1Database, now: Date) {
  const today = utcDay(now);
  const start = utcDay(new Date(now.getTime() - (DAYS - 1) * 86_400_000));
  const week = utcDay(new Date(now.getTime() - 6 * 86_400_000));
  const [days, spend, searches, feedback, latency, config, purchases, packs] = await db.batch([
    db.prepare(
      `SELECT day, count(*) AS questions, sum(status = 'answered') AS answered, sum(status = 'failed') AS failed,
              sum(status = 'stopped') AS stopped, sum(source = 'trial') AS trial, sum(source = 'allowance') AS allowance,
              sum(source = 'pack') AS pack, count(DISTINCT account_id) AS accounts
         FROM questions WHERE day >= ?1 GROUP BY day`,
    ).bind(start),
    db.prepare("SELECT day, cost_usd FROM daily_spend WHERE day >= ?1").bind(start),
    db.prepare(
      `SELECT day, sum(byok = 0) AS official, sum(byok = 1) AS own, sum(fallback) AS fallbacks, sum(outcome = 'failed') AS failed
         FROM searches WHERE created_at >= ?1 GROUP BY day`,
    ).bind(`${start}T00:00:00.000Z`),
    db.prepare("SELECT substr(created_at, 1, 10) AS day, count(*) AS n FROM feedback WHERE created_at >= ?1 GROUP BY day")
      .bind(`${start}T00:00:00.000Z`),
    db.prepare(
      `WITH a AS (SELECT latency_ms AS ms FROM questions WHERE day >= ?1 AND status = 'answered' AND latency_ms IS NOT NULL),
            n AS (SELECT count(*) AS c FROM a)
       SELECT (SELECT ms FROM a ORDER BY ms LIMIT 1 OFFSET (SELECT c / 2 FROM n)) AS p50,
              (SELECT ms FROM a ORDER BY ms LIMIT 1 OFFSET (SELECT c * 9 / 10 FROM n)) AS p90,
              (SELECT c FROM n) AS answered`,
    ).bind(week),
    db.prepare("SELECT key, value FROM app_config WHERE key IN ('official_model', 'official_effort', 'search_provider', 'daily_usd_ceiling')"),
    db.prepare(
      `SELECT product_id, count(*) AS n,
              sum(revoked_at IS NULL AND (expires_at IS NULL OR expires_at > ?1)) AS active
         FROM purchases GROUP BY product_id ORDER BY product_id`,
    ).bind(now.toISOString()),
    db.prepare(
      `SELECT environment = 'test' AS test, count(*) AS n, sum(questions) AS questions,
              sum(redeemed_at >= ?1) AS recent
         FROM packs WHERE revoked_at IS NULL GROUP BY test`,
    ).bind(`${week}T00:00:00.000Z`),
  ]);

  const byDay = new Map((days.results as unknown as Day[]).map((row) => [row.day, row]));
  const spent = new Map((spend.results as { day: string; cost_usd: number }[]).map((row) => [row.day, row.cost_usd]));
  const searched = new Map((searches.results as { day: string; official: number; own: number; fallbacks: number; failed: number }[])
    .map((row) => [row.day, row]));
  const reported = new Map((feedback.results as { day: string; n: number }[]).map((row) => [row.day, row.n]));
  const settings = Object.fromEntries((config.results as { key: string; value: string | number }[]).map((row) => [row.key, row.value]));
  const speed = latency.results[0] as { p50: number | null; p90: number | null; answered: number };

  const now0 = byDay.get(today);
  const ceiling = Number(settings.daily_usd_ceiling ?? 0);
  const todaySpent = spent.get(today) ?? 0;
  const cards = html`<div class="cards">
    <div class="card">今天提问<b>${count(now0?.questions)}</b><span class="muted">答完 ${count(now0?.answered)} · 失败 ${count(now0?.failed)}</span></div>
    <div class="card">今天提问的人<b>${count(now0?.accounts)}</b><span class="muted">试问 ${count(now0?.trial)} · 加油包 ${count(now0?.pack)}</span></div>
    <div class="card">今天花费<b class="${todaySpent >= ceiling * 0.8 ? "bad" : ""}">${money(todaySpent, 2)}</b><span class="muted">上限 ${money(ceiling, 0)} · ${percent(todaySpent, ceiling)}</span></div>
    <div class="card">7 天回答耗时<b>${seconds(speed.p50)}</b><span class="muted">p90 ${seconds(speed.p90)} · ${count(speed.answered)} 次</span></div>
    <div class="card">官方模型<b style="font-size:16px">${settings.official_model ?? "–"}</b><span class="muted">${settings.official_effort ?? ""} · 搜索 ${settings.search_provider ?? ""}</span></div>
  </div>`;

  const rows: Html[][] = [];
  for (let i = 0; i < DAYS; i++) {
    const day = utcDay(new Date(now.getTime() - i * 86_400_000));
    const q = byDay.get(day);
    const s = searched.get(day);
    rows.push([
      html`<a href="/questions?day=${day}">${day.slice(5)}</a>`,
      html`${count(q?.questions)}`,
      html`${count(q?.answered)}`,
      html`<span class="${q?.failed ? "bad" : ""}">${count(q?.failed)}</span>`,
      html`${count(q?.stopped)}`,
      html`${count(q?.accounts)}`,
      html`${count(q?.trial)} / ${count(q?.allowance)} / ${count(q?.pack)}`,
      html`${money(spent.get(day), 3)}`,
      html`${count(s?.official)} / ${count(s?.own)}`,
      html`<span class="${s?.failed ? "bad" : ""}">${count(s?.fallbacks)} / ${count(s?.failed)}</span>`,
      html`${count(reported.get(day))}`,
    ]);
  }

  const bought = (purchases.results as { product_id: string; n: number; active: number }[])
    .map((row) => [html`${row.product_id}`, html`${count(row.n)}`, html`${count(row.active)}`]);
  const packRows = (packs.results as { test: number; n: number; questions: number; recent: number }[])
    .map((row) => [html`${row.test ? "测试包（免费）" : "ai.snuffle.ask.pack"}`, html`${count(row.n)}`, html`${count(row.recent)}`, html`${count(row.questions)}`]);

  return page("概览", html`${cards}
    <h2>最近 ${DAYS} 天（UTC）</h2>
    ${table(["日期", "提问", "答完", "失败", "中止", "人数", "试问/月额/加油包", "花费", "搜索 官方/自带", "换 Brave/失败", "反馈"], rows)}
    <h2>Pro 购买</h2>
    ${table(["产品", "见过", "有效"], bought, "还没有人买")}
    <h2>加油包</h2>
    ${table(["种类", "兑换", "近 7 天", "次数"], packRows, "还没有兑换")}
    <p class="muted">花费含官方模型调用和所有网页搜索；自带模型的提问不经过服务器，只有它们的搜索会记在这里。</p>`, "/");
}
