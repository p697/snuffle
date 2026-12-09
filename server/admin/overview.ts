import { utcDay } from "../src/store.ts";
import { environmentLabel, environmentTabs, inScope, scope, transactionsInScope } from "./environment.ts";
import { count, type Html, html, money, page, percent, seconds, table } from "./html.ts";

const ranges = [7, 30, 90];

interface Day {
  day: string;
  runs: number;
  answered: number;
  failed: number;
  stopped: number;
  free: number;
  accounts: number;
  points: number;
  cost: number;
  free_cost: number;
}

export async function overview(db: D1Database, url: URL, now: Date) {
  const env = scope(url);
  const today = utcDay(now);
  const requested = Number(url.searchParams.get("days"));
  const period = ranges.includes(requested) ? requested : 30;
  const dayAgo = (offset: number) => utcDay(new Date(now.getTime() - offset * 86_400_000));
  const start = dayAgo(period - 1);
  const retainedFrom = dayAgo(29);
  const [days, spend, searches, feedback, latency, valves, version, weeks, features, purchases, packs] = await db.batch([
    db.prepare(
      `SELECT day, count(*) AS runs, sum(status = 'answered') AS answered, sum(status = 'failed') AS failed,
              sum(status = 'stopped') AS stopped, sum(pool = 'free') AS free, count(DISTINCT account_id) AS accounts,
              sum(points) AS points, sum(cost_usd) AS cost,
              sum(CASE WHEN pool = 'free' THEN cost_usd ELSE 0 END) AS free_cost
         FROM runs WHERE day BETWEEN ?1 AND ?2 AND ${inScope(env)} GROUP BY day`,
    ).bind(dayAgo(period * 2 - 1), today),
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
    ).bind(start),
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
    ).bind(start),
    db.prepare(
      `SELECT environment, product_id, count(*) AS n,
              sum(revoked_at IS NULL AND (expires_at IS NULL OR expires_at > ?1)) AS active
         FROM purchases WHERE ${transactionsInScope(env)} GROUP BY environment, product_id ORDER BY environment, product_id`,
    ).bind(now.toISOString()),
    db.prepare(
      `SELECT environment, count(*) AS n, sum(retained_points) AS points, sum(redeemed_at >= ?1) AS recent
         FROM packs WHERE retained_points > 0 AND ${transactionsInScope(env)} GROUP BY environment`,
    ).bind(`${start}T00:00:00.000Z`),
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
  const trend = Array.from({ length: period }, (_, i) => {
    const day = dayAgo(period - 1 - i);
    const row = byDay.get(day);
    return { day, runs: row?.runs ?? 0, cost: row?.cost ?? 0 };
  });
  let cost = 0;
  let previousCost = 0;
  let freeCost = 0;
  let runs = 0;
  for (const row of byDay.values()) {
    if (row.day < start) {
      previousCost += row.cost;
    } else {
      cost += row.cost;
      freeCost += row.free_cost;
      runs += row.runs;
    }
  }
  const change = previousCost > 0
    ? `较上期 ${cost >= previousCost ? "+" : "−"}${percent(Math.abs(cost - previousCost), previousCost)}`
    : "上期无成本";
  function chart(metric: "cost" | "runs", title: string) {
    const peak = Math.max(...trend.map(item => item[metric]));
    const scale = peak || 1;
    const x = (i: number) => (i + 0.5) / trend.length * 100;
    const height = (value: number) => value / scale * 100;
    const peakLabel = metric === "cost" ? money(scale, scale < 0.1 ? 4 : 2) : count(scale);
    const tickCount = period === 7 ? 4 : 5;
    const ticks = Array.from({ length: tickCount }, (_, i) => Math.round(i * (period - 1) / (tickCount - 1)));
    return html`<figure class="trend trend-${metric}"><figcaption>${title}<small>UTC</small></figcaption>
      <div class="trend-grid"><div class="scale" aria-hidden="true"><span>${peakLabel}</span><span>0</span></div>
      <div class="plot">
        ${metric === "runs" ? html`<svg class="run-line" aria-hidden="true" viewBox="0 0 100 100" preserveAspectRatio="none">
          <polyline points="${trend.map((item, i) => `${x(i)},${100 - height(item.runs)}`).join(" ")}"/></svg>` : ""}
        ${trend.map((item, i) => {
          const label = `${item.day} · ${title} · 成本 ${money(item.cost)} · ${count(item.runs)} 次运行`;
          return html`<a href="/runs?env=${env}&amp;day=${item.day}" aria-label="${label}"
            style="--value:${height(item[metric])}%;--x:${x(i)}%">
            <i aria-hidden="true"></i><span class="readout" aria-hidden="true"><time>${item.day} UTC</time>
              <span>运行成本 <b>${money(item.cost)}</b></span><span>运行次数 <b>${count(item.runs)}</b></span></span></a>`;
        })}
      </div><div class="axis" aria-hidden="true">${ticks.map(i => html`<span style="--x:${x(i)}%">${trend[i].day.slice(5)}</span>`)}</div></div></figure>`;
  }
  const cards = html`<section class="cards metrics" aria-label="周期成本">
      <div class="card">AI 运行成本<b>${money(cost, 2)}</b><small class="muted">${change} · 上期 ${money(previousCost, 2)}</small></div>
      <div class="card">免费池运行成本<b>${money(freeCost, 2)}</b><small class="muted">占运行成本 ${percent(freeCost, cost)}</small></div>
      <div class="card">单次运行成本<b>${runs ? money(cost / runs) : "–"}</b><small class="muted">共 ${count(runs)} 次运行</small></div>
      <div class="card">回答耗时 · p50<b>${seconds(speed.p50)}</b><small class="muted">p90 ${seconds(speed.p90)} · ${count(speed.answered)} 次</small></div>
    </section>
    <div class="overview-panels"><section class="activity" aria-label="每日趋势">
      ${chart("cost", "每日 AI 运行成本")}${chart("runs", "每日运行次数")}
    </section><section class="budget"><h2>今日预算</h2>
      ${pool("free", "今日免费池 · 全部环境")}${pool("paid", "今日付费池 · 全部环境")}
      <a href="/config">预算设置 →</a></section></div>
    <div class="today-line"><strong>今日运行 <a href="/runs?env=${env}&amp;day=${today}">${count(daily?.runs)}</a></strong>
      <a href="/runs?env=${env}&amp;day=${today}&amp;status=answered">答完 ${count(daily?.answered)}</a>
      <a href="/runs?env=${env}&amp;day=${today}&amp;status=failed">失败 ${count(daily?.failed)}</a>
      <span>${count(daily?.accounts)} 人使用 · 免费版运行 ${count(daily?.free)} 次</span></div>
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
      html`${money(r?.cost)}`,
      html`${count(r?.answered)}`,
      html`<span class="${r?.failed ? "bad" : ""}">${count(r?.failed)}</span>`,
      html`${count(r?.stopped)}`,
      html`${count(r?.accounts)}`,
      html`${count(Math.round(r?.points ?? 0))}`,
      html`${money(money2?.free, 3)} / ${money(money2?.paid, 3)}`,
      day < retainedFrom ? html`–` : html`${count(s?.official)} / ${count(s?.own)}`,
      day < retainedFrom ? html`–` : html`<span class="${s?.failed ? "bad" : ""}">${count(s?.fallbacks)} / ${count(s?.failed)}</span>`,
      day < retainedFrom ? html`–` : html`${count(reported.get(day))}`,
    ];
  });

  const bought = (purchases.results as { environment: string; product_id: string; n: number; active: number }[])
    .map((row) => [html`${environmentLabel(row.environment)}`, html`${row.product_id}`, html`${count(row.n)}`, html`${count(row.active)}`]);
  const packRows = (packs.results as { environment: string; n: number; points: number; recent: number }[])
    .map((row) => [html`${row.environment === "test" ? "测试包（免费）" : environmentLabel(row.environment)}`, html`${count(row.n)}`, html`${count(row.recent)}`, html`${count(row.points)}`]);

  return page("概览", html`<div class="overview-filters">${environmentTabs(url)}
    <nav class="section-links" aria-label="统计周期">${ranges.map(n => html`<a href="?env=${env}&amp;days=${n}"${n === period ? html` aria-current="page"` : ""}>近 ${n} 天</a>`)}</nav></div>
    ${cards}
    <p class="muted">沙盒包含 TestFlight 和连接 Apple 沙盒的开发版。本地测试包含 Xcode 模拟交易和本地安装账户。来源不明的记录归入未知。</p>
    <h2>本期额度使用</h2>
    <p class="muted">按账户最近的环境汇总本期额度，运行按发起时的环境统计。</p>
    ${table(["环境", "套餐", "用过的账户", "平均用掉", "用完的"], weekRows, "这一期还没人用")}
    <h2>近 ${period} 天功能用量</h2>
    ${table(["环境", "套餐", "功能", "运行", "人数", "答完", "每次积分", "每次成本"], featureRows, "所选时段没有运行")}
    <details class="daily"><summary>最近 ${period} 天明细（UTC）</summary>
    <p class="muted">花费、联网和反馈为全部环境合计。联网和反馈仅展示最近 30 个 UTC 日。</p>
    ${table(["日期", "运行", "运行成本", "答完", "失败", "中止", "人数", "积分", "花费 免费池/付费池", "联网 官方/自带", "换 Brave/失败", "反馈"], rows)}</details>
    <div class="pair"><section><h2>Pro 购买</h2>
    ${table(["环境", "产品", "已验证", "有效"], bought, "没有已验证的购买记录")}
    </section><section><h2>加油包</h2>
    ${table(["环境 / 种类", "兑换", `近 ${period} 天`, "积分"], packRows, "还没有兑换")}</section></div>
    <p class="muted">购买按问问验证过的原始交易计数，有效状态按最近验证的到期和退款信息计算。免费测试包仅在全部环境显示。</p>
    <p class="muted">运行成本按发起日统计，含该次运行的模型与搜索费用。资金池花费含官方模型调用和所有网页搜索；自带模型的提问不经过服务器，只有它们的联网记在这里。</p>`, { path: "/", env });
}
