// The overview: today against the pools' ceilings, how weeks are being used, the last 14 UTC days, the last 7 by plan
// and feature, and what people bought.
import { utcDay } from "../src/store.ts";
import { count, type Html, html, money, page, percent, seconds, table } from "./html.ts";

const DAYS = 14;

interface Day {
  day: string;
  runs: number;
  answered: number;
  failed: number;
  stopped: number;
  free: number;
  accounts: number;
  points: number;
}

export async function overview(db: D1Database, now: Date) {
  const today = utcDay(now);
  const start = utcDay(new Date(now.getTime() - (DAYS - 1) * 86_400_000));
  const week = utcDay(new Date(now.getTime() - 6 * 86_400_000));
  const [days, spend, searches, feedback, latency, valves, version, weeks, features, purchases, packs] = await db.batch([
    db.prepare(
      `SELECT day, count(*) AS runs, sum(status = 'answered') AS answered, sum(status = 'failed') AS failed,
              sum(status = 'stopped') AS stopped, sum(pool = 'free') AS free, count(DISTINCT account_id) AS accounts,
              sum(points) AS points
         FROM runs WHERE day >= ?1 GROUP BY day`,
    ).bind(start),
    db.prepare("SELECT day, pool, cost_usd FROM spend WHERE day >= ?1").bind(start),
    db.prepare(
      `SELECT day, sum(run_id IS NOT NULL) AS official, sum(run_id IS NULL) AS own, sum(fallback) AS fallbacks,
              sum(outcome = 'failed') AS failed
         FROM calls WHERE started_at >= ?1 AND kind = 'search' GROUP BY day`,
    ).bind(`${start}T00:00:00.000Z`),
    db.prepare("SELECT substr(created_at, 1, 10) AS day, count(*) AS n FROM feedback WHERE created_at >= ?1 GROUP BY day")
      .bind(`${start}T00:00:00.000Z`),
    db.prepare(
      `WITH a AS (SELECT latency_ms AS ms FROM runs WHERE day >= ?1 AND status = 'answered' AND latency_ms IS NOT NULL),
            n AS (SELECT count(*) AS c FROM a)
       SELECT (SELECT ms FROM a ORDER BY ms LIMIT 1 OFFSET (SELECT c / 2 FROM n)) AS p50,
              (SELECT ms FROM a ORDER BY ms LIMIT 1 OFFSET (SELECT c * 9 / 10 FROM n)) AS p90,
              (SELECT c FROM n) AS answered`,
    ).bind(week),
    db.prepare("SELECT key, value FROM valves WHERE key IN ('pool_free_usd', 'pool_paid_usd', 'paused', 'search_provider')"),
    db.prepare("SELECT version, published_at FROM policies ORDER BY version DESC LIMIT 1"),
    db.prepare(
      `SELECT plan, count(*) AS n, sum(used_points >= limit_points) AS spent, avg(min(used_points * 1.0 / max(limit_points, 1), 1)) AS share
         FROM periods WHERE end_ms > ?1 AND start_ms <= ?1 AND used_points > 0 GROUP BY plan`,
    ).bind(now.getTime()),
    db.prepare(
      `SELECT plan, feature, count(*) AS runs, count(DISTINCT account_id) AS accounts, sum(status = 'answered') AS answered,
              sum(points) AS points, sum(cost_usd) AS cost
         FROM runs WHERE day >= ?1 AND status <> 'running' GROUP BY plan, feature ORDER BY plan, runs DESC`,
    ).bind(week),
    db.prepare(
      `SELECT product_id, count(*) AS n,
              sum(revoked_at IS NULL AND (expires_at IS NULL OR expires_at > ?1)) AS active
         FROM purchases GROUP BY product_id ORDER BY product_id`,
    ).bind(now.toISOString()),
    db.prepare(
      `SELECT environment = 'test' AS test, count(*) AS n, sum(points) AS points, sum(redeemed_at >= ?1) AS recent
         FROM packs WHERE revoked_at IS NULL GROUP BY test`,
    ).bind(`${week}T00:00:00.000Z`),
  ]);

  const byDay = new Map((days.results as unknown as Day[]).map((row) => [row.day, row]));
  const spent = new Map<string, { free: number; paid: number }>();
  for (const row of spend.results as { day: string; pool: "free" | "paid"; cost_usd: number }[]) {
    spent.set(row.day, { ...(spent.get(row.day) ?? { free: 0, paid: 0 }), [row.pool]: row.cost_usd });
  }
  const searched = new Map((searches.results as { day: string; official: number; own: number; fallbacks: number; failed: number }[])
    .map((row) => [row.day, row]));
  const reported = new Map((feedback.results as { day: string; n: number }[]).map((row) => [row.day, row.n]));
  const settings = Object.fromEntries((valves.results as { key: string; value: string | number }[]).map((row) => [row.key, row.value]));
  const speed = latency.results[0] as { p50: number | null; p90: number | null; answered: number };
  const current = version.results[0] as { version: number; published_at: string };

  const now0 = byDay.get(today);
  const pool = (name: "free" | "paid", label: string) => {
    const cap = Number(settings[`pool_${name}_usd`] ?? 0);
    const used = spent.get(today)?.[name] ?? 0;
    return html`<div class="card">${label}今天<b class="${used >= cap * 0.8 ? "bad" : ""}">${money(used, 2)}</b>
      <span class="muted">上限 ${money(cap, 0)} · ${percent(used, cap)}</span></div>`;
  };
  const cards = html`<div class="cards">
    <div class="card">今天运行<b>${count(now0?.runs)}</b><span class="muted">答完 ${count(now0?.answered)} · 失败 ${count(now0?.failed)}</span></div>
    <div class="card">今天用的人<b>${count(now0?.accounts)}</b><span class="muted">免费版的运行 ${count(now0?.free)}</span></div>
    ${pool("free", "免费池")}${pool("paid", "付费池")}
    <div class="card">7 天回答耗时<b>${seconds(speed.p50)}</b><span class="muted">p90 ${seconds(speed.p90)} · ${count(speed.answered)} 次</span></div>
    <div class="card">规则<b><a href="/rules">v${current.version}</a></b><span class="muted">${settings.paused ? html`<span class="bad">暂停 ${settings.paused}</span>` : `联网 ${settings.search_provider ?? ""}`}</span></div>
  </div>`;

  const weekRows = (weeks.results as { plan: string; n: number; spent: number; share: number }[]).map((row) => [
    html`${row.plan}`, html`${count(row.n)}`, html`${percent(row.share, 1)}`, html`<span class="${row.spent ? "bad" : ""}">${count(row.spent)}（${percent(row.spent, row.n)}）</span>`,
  ]);
  const featureRows = (features.results as { plan: string; feature: string; runs: number; accounts: number; answered: number; points: number; cost: number }[])
    .map((row) => [
      html`${row.plan}`, html`<a href="/runs?${new URLSearchParams({ plan: row.plan, feature: row.feature })}">${row.feature}</a>`,
      html`${count(row.runs)}`, html`${count(row.accounts)}`, html`${percent(row.answered, row.runs)}`,
      html`${(row.points / row.runs).toFixed(1)}`, html`${money(row.cost / row.runs)}`,
    ]);

  const rows: Html[][] = [];
  for (let i = 0; i < DAYS; i++) {
    const day = utcDay(new Date(now.getTime() - i * 86_400_000));
    const r = byDay.get(day);
    const s = searched.get(day);
    const money2 = spent.get(day);
    rows.push([
      html`<a href="/runs?day=${day}">${day.slice(5)}</a>`,
      html`${count(r?.runs)}`,
      html`${count(r?.answered)}`,
      html`<span class="${r?.failed ? "bad" : ""}">${count(r?.failed)}</span>`,
      html`${count(r?.stopped)}`,
      html`${count(r?.accounts)}`,
      html`${count(Math.round(r?.points ?? 0))}`,
      html`${money(money2?.free, 3)} / ${money(money2?.paid, 3)}`,
      html`${count(s?.official)} / ${count(s?.own)}`,
      html`<span class="${s?.failed ? "bad" : ""}">${count(s?.fallbacks)} / ${count(s?.failed)}</span>`,
      html`${count(reported.get(day))}`,
    ]);
  }

  const bought = (purchases.results as { product_id: string; n: number; active: number }[])
    .map((row) => [html`${row.product_id}`, html`${count(row.n)}`, html`${count(row.active)}`]);
  const packRows = (packs.results as { test: number; n: number; points: number; recent: number }[])
    .map((row) => [html`${row.test ? "测试包（免费）" : "ai.snuffle.ask.pack"}`, html`${count(row.n)}`, html`${count(row.recent)}`, html`${count(row.points)}`]);

  return page("概览", html`${cards}
    <h2>这一周</h2>
    ${table(["套餐", "用过的账户", "平均用掉", "用完的"], weekRows, "这一周还没人用")}
    <h2>近 7 天按功能</h2>
    ${table(["套餐", "功能", "运行", "人数", "答完", "每次点数", "每次成本"], featureRows, "近 7 天没有运行")}
    <h2>最近 ${DAYS} 天（UTC）</h2>
    ${table(["日期", "运行", "答完", "失败", "中止", "人数", "点数", "花费 免费池/付费池", "联网 官方/自带", "换 Brave/失败", "反馈"], rows)}
    <h2>Pro 购买</h2>
    ${table(["产品", "见过", "有效"], bought, "还没有人买")}
    <h2>加油包</h2>
    ${table(["种类", "兑换", "近 7 天", "点数"], packRows, "还没有兑换")}
    <p class="muted">花费含官方模型调用和所有网页搜索；自带模型的提问不经过服务器，只有它们的联网记在这里。</p>`, "/");
}
