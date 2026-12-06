// The overview: today against the pools' ceilings, how weeks are being used, the last 14 UTC days, the last 7 by plan
// and feature, and what people bought.
import { utcDay } from "../src/store.ts";
import { environmentLabel, environmentTabs, inScope, scope, transactionsInScope } from "./environment.ts";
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

export async function overview(db: D1Database, url: URL, now: Date) {
  const env = scope(url);
  const today = utcDay(now);
  const start = utcDay(new Date(now.getTime() - (DAYS - 1) * 86_400_000));
  const week = utcDay(new Date(now.getTime() - 6 * 86_400_000));
  const [days, spend, searches, feedback, latency, valves, version, weeks, features, purchases, packs] = await db.batch([
    db.prepare(
      `SELECT day, count(*) AS runs, sum(status = 'answered') AS answered, sum(status = 'failed') AS failed,
              sum(status = 'stopped') AS stopped, sum(pool = 'free') AS free, count(DISTINCT account_id) AS accounts,
              sum(points) AS points
         FROM runs WHERE day >= ?1 AND ${inScope(env)} GROUP BY day`,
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
      `WITH a AS (SELECT latency_ms AS ms FROM runs WHERE day >= ?1 AND ${inScope(env)} AND status = 'answered' AND latency_ms IS NOT NULL),
            n AS (SELECT count(*) AS c FROM a)
       SELECT (SELECT ms FROM a ORDER BY ms LIMIT 1 OFFSET (SELECT c / 2 FROM n)) AS p50,
              (SELECT ms FROM a ORDER BY ms LIMIT 1 OFFSET (SELECT c * 9 / 10 FROM n)) AS p90,
              (SELECT c FROM n) AS answered`,
    ).bind(week),
    db.prepare("SELECT key, value FROM valves WHERE key IN ('pool_free_usd', 'pool_paid_usd', 'paused', 'search_provider')"),
    db.prepare("SELECT version, published_at FROM policies ORDER BY version DESC LIMIT 1"),
    // Start with periods_end so old cycles never enter the account lookup.
    db.prepare(
      `SELECT a.environment, p.plan, count(*) AS n, sum(used_points >= limit_points) AS spent, avg(min(used_points * 1.0 / max(limit_points, 1), 1)) AS share
         FROM periods p CROSS JOIN accounts a ON a.id = p.wallet_id
        WHERE end_ms > ?1 AND start_ms <= ?1 AND used_points > 0 AND ${inScope(env, "a.environment")} GROUP BY a.environment, p.plan`,
    ).bind(now.getTime()),
    db.prepare(
      `SELECT environment, plan, feature, count(*) AS runs, count(DISTINCT account_id) AS accounts, sum(status = 'answered') AS answered,
              sum(points) AS points, sum(cost_usd) AS cost
         FROM runs WHERE day >= ?1 AND ${inScope(env)} AND status <> 'running' GROUP BY environment, plan, feature ORDER BY plan, runs DESC`,
    ).bind(week),
    db.prepare(
      `SELECT environment, product_id, count(*) AS n,
              sum(revoked_at IS NULL AND (expires_at IS NULL OR expires_at > ?1)) AS active
         FROM purchases WHERE ${transactionsInScope(env)} GROUP BY environment, product_id ORDER BY environment, product_id`,
    ).bind(now.toISOString()),
    db.prepare(
      `SELECT environment, count(*) AS n, sum(points) AS points, sum(redeemed_at >= ?1) AS recent
         FROM packs WHERE revoked_at IS NULL AND ${transactionsInScope(env)} GROUP BY environment`,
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

  const daily = byDay.get(today);
  const pool = (name: "free" | "paid", label: string) => {
    const cap = Number(settings[`pool_${name}_usd`] ?? 0);
    const used = spent.get(today)?.[name] ?? 0;
    const share = cap > 0 ? Math.min(100, used / cap * 100) : 0;
    return html`<div class="card">${label}<b>${money(used, 2)}</b>
      <span class="meter" aria-hidden="true"><i style="width:${share}%"></i></span>
      <small class="${used > 0 && used >= cap * 0.8 ? "bad" : "muted"}">上限 ${money(cap, 2)} · ${percent(used, cap)}</small></div>`;
  };
  const trend = Array.from({ length: DAYS }, (_, i) => {
    const day = utcDay(new Date(now.getTime() - (DAYS - 1 - i) * 86_400_000));
    return { day, runs: byDay.get(day)?.runs ?? 0 };
  });
  const peak = Math.max(...trend.map(item => item.runs));
  const cards = html`<section class="activity" aria-label="运行概况">
    <div><span class="eyeline">今日运行 <time datetime="${today}">${today} UTC</time></span>
      <strong class="total"><a href="/runs?env=${env}&amp;day=${today}" aria-label="查看今日 ${count(daily?.runs)} 次运行">${count(daily?.runs)}</a></strong>
      <div class="outcomes"><a href="/runs?env=${env}&amp;day=${today}&amp;status=answered">答完 <b>${count(daily?.answered)}</b></a>
      <a href="/runs?env=${env}&amp;day=${today}&amp;status=failed">失败 <b>${count(daily?.failed)}</b></a></div></div>
    <figure><figcaption>近 14 天运行 <span>峰值 ${count(peak)}</span></figcaption>
      <div class="plot">${trend.map(({ day, runs }) => {
        const label = `${day} · ${count(runs)} 次运行`;
        return html`<a href="/runs?env=${env}&amp;day=${day}" aria-label="${label}" title="${label}">
          <i style="height:${peak ? runs / peak * 100 : 0}%"></i></a>`;
      })}</div><div class="axis"><span>${start.slice(5)}</span><span>${today.slice(5)}</span></div>
    </figure></section>
    <div class="cards metrics">
      <div class="card">今日使用人数<b>${count(daily?.accounts)}</b><small class="muted">免费版运行 ${count(daily?.free)} 次</small></div>
      ${pool("free", "今日免费池 · 全部环境")}${pool("paid", "今日付费池 · 全部环境")}
      <div class="card">7 天回答耗时 · p50<b>${seconds(speed.p50)}</b><small class="muted">p90 ${seconds(speed.p90)} · ${count(speed.answered)} 次</small></div>
    </div>
    <div class="policy-strip"><a href="/models"><b>模型与成本</b> →</a><a href="/rules">现行规则 <b>v${current.version}</b> →</a>
    <span class="${settings.paused ? "bad" : "muted"}">${settings.paused ? `暂停 ${settings.paused}` : `联网 ${settings.search_provider ?? ""}`}</span></div>`;

  const weekRows = (weeks.results as { environment: string; plan: string; n: number; spent: number; share: number }[]).map((row) => [
    html`${environmentLabel(row.environment)}`, html`${row.plan}`, html`${count(row.n)}`, html`${percent(row.share, 1)}`, html`<span class="${row.spent ? "bad" : ""}">${count(row.spent)}（${percent(row.spent, row.n)}）</span>`,
  ]);
  const featureRows = (features.results as { environment: string; plan: string; feature: string; runs: number; accounts: number; answered: number; points: number; cost: number }[])
    .map((row) => [
      html`${environmentLabel(row.environment)}`, html`${row.plan}`, html`<a href="/runs?${new URLSearchParams({ env: row.environment, plan: row.plan, feature: row.feature })}">${row.feature}</a>`,
      html`${count(row.runs)}`, html`${count(row.accounts)}`, html`${percent(row.answered, row.runs)}`,
      html`${(row.points / row.runs).toFixed(1)}`, html`${money(row.cost / row.runs)}`,
    ]);

  const rows: Html[][] = trend.toReversed().map(({ day }) => {
    const r = byDay.get(day);
    const s = searched.get(day);
    const money2 = spent.get(day);
    return [
      html`<a href="/runs?env=${env}&amp;day=${day}">${day.slice(5)}</a>`,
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
    ];
  });

  const bought = (purchases.results as { environment: string; product_id: string; n: number; active: number }[])
    .map((row) => [html`${environmentLabel(row.environment)}`, html`${row.product_id}`, html`${count(row.n)}`, html`${count(row.active)}`]);
  const packRows = (packs.results as { environment: string; n: number; points: number; recent: number }[])
    .map((row) => [html`${row.environment === "test" ? "测试包（免费）" : environmentLabel(row.environment)}`, html`${count(row.n)}`, html`${count(row.recent)}`, html`${count(row.points)}`]);

  return page("概览", html`${environmentTabs(url)}
    <p class="muted">沙盒包含 TestFlight 和连接 Apple 沙盒的开发版。本地测试包含 Xcode 模拟交易和本地安装账户。来源不明的记录归入未知。</p>
    ${cards}
    <h2>本期额度使用</h2>
    <p class="muted">按账户最近的环境汇总本期额度，运行按发起时的环境统计。</p>
    ${table(["环境", "套餐", "用过的账户", "平均用掉", "用完的"], weekRows, "这一期还没人用")}
    <h2>近 7 天功能用量</h2>
    ${table(["环境", "套餐", "功能", "运行", "人数", "答完", "每次积分", "每次成本"], featureRows, "近 7 天没有运行")}
    <details class="daily"><summary>最近 ${DAYS} 天明细（UTC）</summary>
    <p class="muted">花费、联网和反馈为全部环境合计。</p>
    ${table(["日期", "运行", "答完", "失败", "中止", "人数", "积分", "花费 免费池/付费池", "联网 官方/自带", "换 Brave/失败", "反馈"], rows)}</details>
    <div class="pair"><section><h2>Pro 购买</h2>
    ${table(["环境", "产品", "已验证", "有效"], bought, "没有已验证的购买记录")}
    </section><section><h2>加油包</h2>
    ${table(["环境 / 种类", "兑换", "近 7 天", "积分"], packRows, "还没有兑换")}</section></div>
    <p class="muted">购买按问问验证过的原始交易计数，有效状态按最近验证的到期和退款信息计算。免费测试包仅在全部环境显示。</p>
    <p class="muted">花费含官方模型调用和所有网页搜索；自带模型的提问不经过服务器，只有它们的联网记在这里。</p>`, { path: "/", env });
}
