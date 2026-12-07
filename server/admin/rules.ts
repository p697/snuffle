// The rules (src/policy.ts): plans, how often allowances come back, routes and run limits as one JSON document. The
// owner edits a draft, sees what it changes and what it does to credits per run and runs per cycle on the last 7 days
// of real runs, then publishes it: it applies to everyone at once, open cycles included. Published versions are kept
// as history. What a call costs is not here: each model's multiplier is on 模型 (models.ts).
import { compare, DAY_MS, parsePolicy, PLANS, POINTS_PER_USD, type Policy, PolicyError } from "../src/policy.ts";
import { type ModelRow, utcDay } from "../src/store.ts";
import { count, type Html, html, money, page, sectionLinks, table, time } from "./html.ts";

const DAYS_PER_MONTH = 365.25 / 12;

/**
 * A cycle's limit as the ask Worker computes it (account.ts, openWallet): the admin's override, else the allowance of
 * the cycle's plan in the current rules. Used where the admin changes either, so open cycles show it at once.
 */
export const LIMIT_OF_PERIOD = `coalesce(
  (SELECT allowance_override FROM accounts WHERE wallet_id = periods.wallet_id AND allowance_override IS NOT NULL LIMIT 1),
  (SELECT json_extract(body, '$.plans.' || periods.plan || '.allowance') FROM policies ORDER BY version DESC LIMIT 1),
  limit_points)`;

interface Version {
  version: number;
  body: string;
  note: string | null;
  published_at: string;
}

interface Draft {
  body: string;
  based_on: number;
  saved_at: string;
}

type Model = ModelRow & { eval_usd: number | null };

/** A draft as the publish step reads it: the rules, or every problem with them. */
type Checked = { policy: Policy; body: string } | { problems: string[] };

function check(text: string, models: Map<string, ModelRow>, promisedMultiple: number): Checked {
  let json: unknown;
  try {
    json = JSON.parse(text);
  } catch (error) {
    return { problems: [`不是合法的 JSON：${error instanceof Error ? error.message : error}`] };
  }
  try {
    const policy = parsePolicy(json, { models, promisedMultiple });
    return { policy, body: JSON.stringify(policy) };
  } catch (error) {
    if (error instanceof PolicyError) return { problems: error.problems };
    throw error;
  }
}

async function load(db: D1Database) {
  const [current, draft, history, models, valves] = await db.batch([
    db.prepare("SELECT * FROM policies ORDER BY version DESC LIMIT 1"),
    db.prepare("SELECT body, based_on, saved_at FROM policy_draft WHERE id = 1"),
    db.prepare("SELECT version, note, published_at FROM policies ORDER BY version DESC LIMIT 30"),
    db.prepare("SELECT * FROM models"),
    db.prepare("SELECT key, value FROM valves WHERE key IN ('promised_multiple', 'search_multiplier')"),
  ]);
  const version = current.results[0] as unknown as Version;
  const valve = Object.fromEntries((valves.results as { key: string; value: number }[]).map((row) => [row.key, row.value]));
  return {
    current: version,
    policy: parsePolicy(JSON.parse(version.body)),
    draft: (draft.results[0] as unknown as Draft | undefined) ?? null,
    history: history.results as unknown as Version[],
    models: new Map((models.results as unknown as Model[]).map((row) => [row.id, row])),
    promisedMultiple: valve.promised_multiple ?? 0,
    searchMultiplier: valve.search_multiplier ?? 1,
  };
}

export async function rulesPage(db: D1Database, url: URL, now: Date) {
  const state = await load(db);
  const { current, policy, draft, models } = state;
  const text = draft?.body ?? JSON.stringify(policy, null, 2);
  const checked = draft ? check(draft.body, models, state.promisedMultiple) : null;
  const next = checked && "policy" in checked ? checked : null;
  const same = next !== null && next.body === JSON.stringify(policy);
  const changes = next && !same ? compare(policy, next.policy) : null;
  const usage = await usageOf(db, now);

  const error = url.searchParams.get("error");
  const saved = url.searchParams.get("saved");
  const flash = error ? html`<div class="note">${error}</div>` : saved ? html`<p class="notice" role="status">${saved}</p>` : "";

  const problems = checked && "problems" in checked
    ? html`<div class="note"><b>还不能发布：</b><ul>${checked.problems.map((problem) => html`<li>${problem}</li>`)}</ul></div>`
    : "";
  const stale = draft && draft.based_on !== current.version
    ? html`<div class="note">草稿是照 v${draft.based_on} 改的，现在已经是 v${current.version}；下面的变化按 v${current.version} 算。</div>`
    : "";
  const lines = (title: string, items: string[], tone: string) =>
    items.length ? html`<p><b class="${tone}">${title}</b></p><ul>${items.map((item) => html`<li>${item}</li>`)}</ul>` : "";
  const changeView = changes
    ? html`<h2>变化</h2>${lines("给得少了", changes.tighter, "bad")}${lines("给得多了", changes.looser, "good")}
        ${!changes.tighter.length && !changes.looser.length ? html`<p class="muted">额度没变，只改了路由：看下面每次运行的积分。</p>` : ""}`
    : same ? html`<p class="muted">草稿和现在的规则一样。</p>` : "";

  const preview = previewOf(policy, next && !same ? next.policy : null, usage, models, state.searchMultiplier);
  const publish = next && !same ? html`<h2>发布为 v${current.version + 1}</h2>
    <form method="post" action="/rules/publish">
      <input type="hidden" name="based_on" value="${current.version}">
      <p class="muted">发布后立即对所有人生效，这一期也按新额度算${changes?.tighter.length ? html`；<span class="bad">给得少的部分，已经用超的人会马上用完</span>` : ""}。</p>
      <p><input aria-label="发布说明" name="note" placeholder="说明（可不填）" maxlength="500" style="width:100%"></p>
      <button>发布</button>
    </form>` : "";

  const versions = state.history.map((row) => [
    html`<b>v${row.version}</b>${row.version === current.version ? html` <span class="good">现行</span>` : ""}`,
    html`<div class="wrap">${row.note ?? ""}</div>`,
    html`${time(row.published_at)}`,
  ]);

  return page("规则", html`${flash}
    <p class="muted">现行 v${current.version}（${time(current.published_at)}），每 ${policy.cycleDays} 天恢复一次额度。改了就对所有人立即生效。
      积分 = 成本 × ${count(POINTS_PER_USD)} × 模型倍率（在<a href="/models#catalogue">模型目录</a>里按模型改，下一次调用就生效），联网 = 成本 × ${count(POINTS_PER_USD)} × ${state.searchMultiplier}。</p>
    ${sectionLinks([["draft", "草稿"], ["preview", "用量估算"], ["versions", "版本"]])}
    <p><a href="/models">按场景查看或更换模型 →</a></p>
    <h2 id="draft">草稿</h2>${stale}
    <form method="post" action="/rules/draft">
      <textarea aria-label="规则草稿 JSON" name="body" spellcheck="false">${text}</textarea>
      <div class="filters"><button>检查并保存草稿</button>${draft ? html`<span class="muted">存于 ${time(draft.saved_at)}</span>` : ""}</div>
    </form>
    ${draft ? html`<form method="post" action="/rules/discard"><button class="link">丢掉草稿</button></form>` : ""}
    ${problems}${changeView}${preview}${publish}
    <h2 id="versions">版本</h2>
    ${table(["版本", "说明", "发布"], versions)}
    <details><summary>现行 v${current.version} 全文</summary><pre>${JSON.stringify(policy, null, 2)}</pre></details>`, "/rules");
}

// ---------------------------------------------------------------------------------------------------------------
// Preview: what the rules do to real runs

/** Finished runs of the last 7 UTC days by feature and model (refunded ones left out: they cost nobody credits). */
interface Usage {
  feature: string;
  model: string | null;
  runs: number;
  searches: number;
  /** Model calls only; the rest of `cost` is searches. */
  model_cost: number;
  cost: number;
}

async function usageOf(db: D1Database, now: Date): Promise<Usage[]> {
  const { results } = await db.prepare(
    `SELECT feature, model, count(*) AS runs, sum(web_searches) AS searches, sum(cost_usd) AS cost,
            coalesce(sum((SELECT sum(cost_usd) FROM calls WHERE run_id = runs.id AND kind = 'model')), 0) AS model_cost
       FROM runs WHERE day >= ?1 AND status IN ('answered', 'stopped')
      GROUP BY feature, model`,
  ).bind(utcDay(new Date(now.getTime() - 6 * 86_400_000))).all<Usage>();
  return results;
}

/** Credits per run of a feature on a model at today's multipliers, from usage, or estimated from AskEval without. */
function pointsPerRun(feature: string, model: string | null, usage: Usage[], models: Map<string, Model>, searchMultiplier: number) {
  if (model === null) return { points: 0, estimated: false };
  const multiplier = models.get(model)?.multiplier ?? 1;
  const seen = usage.find((row) => row.feature === feature && row.model === model);
  if (seen && seen.runs > 0) {
    const points = (seen.model_cost * multiplier + (seen.cost - seen.model_cost) * searchMultiplier) * POINTS_PER_USD;
    return { points: points / seen.runs, estimated: false };
  }
  const evalUsd = models.get(model)?.eval_usd;
  if (evalUsd === null || evalUsd === undefined) return null;
  return { points: evalUsd * POINTS_PER_USD * multiplier, estimated: true };
}

/** A plan's feature under `policy`: credits per run averaged over its arms by weight, and how many runs a cycle buys. */
function cycleBuys(policy: Policy, plan: (typeof PLANS)[number], feature: string, usage: Usage[], models: Map<string, Model>, searchMultiplier: number) {
  if (!policy.plans[plan].features.includes(feature)) return null;
  const arms = policy.routes[`${plan}/${feature}`] ?? policy.routes[`*/${feature}`] ?? [];
  const total = arms.reduce((sum, arm) => sum + arm.weight, 0);
  let points = 0;
  let estimated = false;
  for (const arm of arms) {
    const per = pointsPerRun(feature, arm.model, usage, models, searchMultiplier);
    if (!per) return { points: null, runs: null, estimated: false };
    points += (per.points * arm.weight) / total;
    estimated ||= per.estimated;
  }
  // Billing rounds to cents of a credit; so does this, or 0.009000000000000001 × 1,000 buys 39 of 200.
  points = Math.round(points * 100) / 100;
  return { points, runs: points > 0 ? Math.floor(policy.plans[plan].allowance / points) : null, estimated };
}

/** The most a plan can cost a month if someone uses every cycle up on the routed model with the lowest multiplier. */
function worstMonth(policy: Policy, plan: (typeof PLANS)[number], models: Map<string, Model>) {
  let lowest = Infinity;
  for (const feature of policy.plans[plan].features) {
    const arms = policy.routes[`${plan}/${feature}`] ?? policy.routes[`*/${feature}`] ?? [];
    for (const arm of arms) if (arm.model) lowest = Math.min(lowest, models.get(arm.model)?.multiplier ?? 1);
  }
  if (lowest === Infinity) return 0;
  return (policy.plans[plan].allowance * (DAYS_PER_MONTH / policy.cycleDays)) / POINTS_PER_USD / lowest;
}

function previewOf(current: Policy, draft: Policy | null, usage: Usage[], models: Map<string, Model>, searchMultiplier: number): Html {
  const pair = (now: string, next: string | null) => draft === null || next === now ? html`${now}` : html`${now} → <b>${next}</b>`;
  const points = (value: number | null | undefined, estimated = false) =>
    value === null || value === undefined ? "–" : `${value.toFixed(1)}${estimated ? "（估）" : ""}`;

  const usageRows = usage.map((row) => [
    html`${row.feature}`, html`${row.model ?? "规则（不调模型）"}`, html`${count(row.runs)}`, html`${money(row.cost / row.runs)}`,
    html`${(row.searches / row.runs).toFixed(1)}`, html`${points(pointsPerRun(row.feature, row.model, usage, models, searchMultiplier)?.points)}`,
  ]);

  const features = [...new Set([...PLANS.flatMap((plan) => current.plans[plan].features), ...(draft ? PLANS.flatMap((plan) => draft.plans[plan].features) : [])])];
  const cycleRows: Html[][] = [];
  for (const plan of PLANS) {
    for (const feature of features) {
      const now = cycleBuys(current, plan, feature, usage, models, searchMultiplier);
      const next = draft ? cycleBuys(draft, plan, feature, usage, models, searchMultiplier) : undefined;
      if (!now && !next) continue;
      const runs = (cycle: ReturnType<typeof cycleBuys> | undefined) =>
        cycle === null ? "没有" : cycle?.runs === null || cycle === undefined ? "–" : `≈ ${count(cycle.runs)}${cycle.estimated ? "（估）" : ""}`;
      cycleRows.push([
        html`${plan}`, html`${feature}`,
        pair(points(now?.points, now?.estimated), draft ? points(next?.points, next?.estimated) : null),
        pair(runs(now), draft ? runs(next) : null),
      ]);
    }
  }

  const worstRows = PLANS.map((plan) => [
    html`${plan}`,
    pair(count(current.plans[plan].allowance), draft ? count(draft.plans[plan].allowance) : null),
    pair(money(worstMonth(current, plan, models), 2), draft ? money(worstMonth(draft, plan, models), 2) : null),
  ]);

  return html`<h2 id="preview">每次运行的积分</h2>
    <p class="muted">近 7 天答完和中止的运行，按现在的倍率重新计价；失败的已全额退回，不算。</p>
    ${table(["功能", "模型", "次数", "每次成本", "每次联网", "每次积分"], usageRows, "近 7 天没有运行")}
    <h2>一期够用几次</h2>
    <p class="muted">每期积分 ÷ 每次积分，按路由各组的权重平均；没有用量的模型按 AskEval 每题成本估。</p>
    ${table(["套餐", "功能", "每次积分", "一期"], cycleRows)}
    <h2>最坏的月成本</h2>
    <p class="muted">每期都用完、全用倍率最低的模型时，一个账户一个月最多花多少（不含联网）。</p>
    ${table(["套餐", "每期积分", "每月最多"], worstRows)}`;
}

// ---------------------------------------------------------------------------------------------------------------
// Writes

/** Saves the draft as typed, valid or not, so nothing typed is lost; the page shows its problems. */
export async function saveDraft(db: D1Database, form: FormData, now: Date): Promise<string | null> {
  const body = String(form.get("body") ?? "").trim();
  if (!body) return "草稿是空的";
  await db.prepare(
    `INSERT INTO policy_draft (id, body, based_on, saved_at) SELECT 1, ?1, max(version), ?2 FROM policies WHERE true
     ON CONFLICT (id) DO UPDATE SET body = excluded.body, based_on = excluded.based_on, saved_at = excluded.saved_at`,
  ).bind(body, now.toISOString()).run();
  return null;
}

export async function discardDraft(db: D1Database) {
  await db.prepare("DELETE FROM policy_draft").run();
}

/**
 * Publishes the stored draft (what the page showed, not what the form says) as the next version, for everyone at
 * once: open cycles take the new allowances, and a new cycle length moves their ends (one already past its new end
 * ends now, so the next request opens a fresh cycle). Returns an error to show, or null.
 */
export async function publish(db: D1Database, form: FormData, now: Date): Promise<string | null> {
  const note = String(form.get("note") ?? "").trim().slice(0, 500) || null;
  const basedOn = Number(form.get("based_on"));
  const { current, policy, draft, models, promisedMultiple } = await load(db);
  if (!draft) return "没有草稿";
  if (basedOn !== current.version) return `规则刚变成 v${current.version}，先看一遍新的变化`;
  const checked = check(draft.body, models, promisedMultiple);
  if ("problems" in checked) return `草稿有问题：${checked.problems.join("；")}`;
  if (checked.body === JSON.stringify(policy)) return "草稿和现在的规则一样";

  const version = current.version + 1;
  const at = now.toISOString();
  const nowMs = now.getTime();
  // Every statement after the insert runs only if this publish inserted the version, so a second tab that published
  // first leaves nothing half done.
  const published = "EXISTS (SELECT 1 FROM policies WHERE version = ?1 AND published_at = ?2 AND body = ?3)";
  const statements = [
    db.prepare(
      `INSERT INTO policies (version, body, note, published_at)
       SELECT ?1, ?3, ?4, ?2 WHERE (SELECT max(version) FROM policies) = ?5`,
    ).bind(version, at, checked.body, note, current.version),
    db.prepare(
      `INSERT INTO admin_changes (kind, key, old_value, new_value, note)
       SELECT 'policy', ?6, ?4, ?1, ?5 WHERE ${published}`,
    ).bind(version, at, checked.body, current.version, note, `v${version}`),
    db.prepare(`DELETE FROM policy_draft WHERE ${published}`).bind(version, at, checked.body),
    db.prepare(`UPDATE periods SET limit_points = ${LIMIT_OF_PERIOD} WHERE end_ms > ?4 AND ${published}`)
      .bind(version, at, checked.body, nowMs),
  ];
  if (checked.policy.cycleDays !== policy.cycleDays) {
    statements.push(
      db.prepare(`UPDATE periods SET end_ms = max(start_ms + ?4, ?5) WHERE end_ms > ?5 AND ${published}`)
        .bind(version, at, checked.body, checked.policy.cycleDays * DAY_MS, nowMs),
    );
  }
  await db.batch(statements);
  const row = await db.prepare(`SELECT 1 FROM policies WHERE ${published}`).bind(version, at, checked.body).first();
  return row ? null : "规则刚被别处发布过，刷新再看";
}
