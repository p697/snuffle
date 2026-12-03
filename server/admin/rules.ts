// The rules (src/policy.ts): plans, routes and prices as one versioned JSON document. The owner edits a draft, sees
// what it takes away or gives and what it does to points per run on the last 7 days of real runs, then publishes it:
// for every open week at once when it takes nothing away, from each wallet's next week, or at once as an emergency
// with a reason. Published versions never change.
import { compare, parsePolicy, PLANS, POINTS_PER_USD, type Policy, PolicyError } from "../src/policy.ts";
import { type ModelRow, utcDay } from "../src/store.ts";
import { count, type Html, html, money, page, table, time } from "./html.ts";

const RULE: Record<string, string> = { now: "立即", next: "下周起", emergency: "紧急" };
const WEEKS_PER_MONTH = 365.25 / 12 / 7;

/**
 * A week's limit as the ask Worker computes it (account.ts, openWallet): the admin's override, else the weekly points
 * of the week's plan in the week's rules. Used where the admin changes either, so stored weeks show it at once.
 */
export const LIMIT_OF_PERIOD = `coalesce(
  (SELECT weekly_override FROM accounts WHERE wallet_id = periods.wallet_id AND weekly_override IS NOT NULL LIMIT 1),
  (SELECT json_extract(body, '$.plans.' || periods.plan || '.weekly') FROM policies WHERE version = periods.policy_version),
  limit_points)`;

interface Version {
  version: number;
  body: string;
  rule: string;
  note: string | null;
  published_at: string;
}

interface Draft {
  body: string;
  based_on: number;
  saved_at: string;
}

interface Valves {
  promised_multiple: number;
  search_provider: string;
  search_usd_parallel: number;
  search_usd_brave: number;
}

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

async function load(db: D1Database, now: Date) {
  const [current, draft, history, models, valves, open] = await db.batch([
    db.prepare("SELECT * FROM policies ORDER BY version DESC LIMIT 1"),
    db.prepare("SELECT body, based_on, saved_at FROM policy_draft WHERE id = 1"),
    db.prepare("SELECT version, rule, note, published_at FROM policies ORDER BY version DESC LIMIT 30"),
    db.prepare("SELECT * FROM models"),
    db.prepare("SELECT key, value FROM valves WHERE key IN ('promised_multiple', 'search_provider', 'search_usd_parallel', 'search_usd_brave')"),
    db.prepare("SELECT policy_version AS version, count(*) AS n FROM periods WHERE end_ms > ?1 GROUP BY policy_version").bind(now.getTime()),
  ]);
  const version = current.results[0] as unknown as Version;
  return {
    current: version,
    policy: parsePolicy(JSON.parse(version.body)),
    draft: (draft.results[0] as unknown as Draft | undefined) ?? null,
    history: history.results as unknown as Version[],
    models: new Map((models.results as unknown as (ModelRow & { eval_usd: number | null })[]).map((row) => [row.id, row])),
    valves: Object.fromEntries((valves.results as { key: string; value: unknown }[]).map((row) => [row.key, row.value])) as unknown as Valves,
    open: new Map((open.results as { version: number; n: number }[]).map((row) => [row.version, row.n])),
  };
}

export async function rulesPage(db: D1Database, url: URL, now: Date) {
  const state = await load(db, now);
  const { current, policy, draft, models, valves } = state;
  const text = draft?.body ?? JSON.stringify(policy, null, 2);
  const checked = draft ? check(draft.body, models, valves.promised_multiple) : null;
  const next = checked && "policy" in checked ? checked : null;
  const same = next !== null && next.body === JSON.stringify(policy);
  const changes = next && !same ? compare(policy, next.policy) : null;
  const usage = await usageOf(db, now);

  const error = url.searchParams.get("error");
  const saved = url.searchParams.get("saved");
  const flash = error ? html`<div class="note">${error}</div>` : saved ? html`<p class="good">${saved}</p>` : "";

  const problems = checked && "problems" in checked
    ? html`<div class="note"><b>还不能发布：</b><ul>${checked.problems.map((problem) => html`<li>${problem}</li>`)}</ul></div>`
    : "";
  const stale = draft && draft.based_on !== current.version
    ? html`<div class="note">草稿是照 v${draft.based_on} 改的，现在已经是 v${current.version}；下面的变化按 v${current.version} 算。</div>`
    : "";
  const lines = (title: string, items: string[], tone: string) =>
    items.length ? html`<p><b class="${tone}">${title}</b></p><ul>${items.map((item) => html`<li>${item}</li>`)}</ul>` : "";
  const changeView = changes
    ? html`<h2>变化</h2>${lines("收紧（拿走了东西）", changes.tighter, "bad")}${lines("放宽", changes.looser, "good")}
        ${!changes.tighter.length && !changes.looser.length ? html`<p class="muted">额度和价格没变，只改了路由：看下面每次运行的点数。</p>` : ""}`
    : same ? html`<p class="muted">草稿和现在的规则一样。</p>` : "";

  const preview = next && !same ? previewOf(policy, next.policy, usage, models, valves) : previewOf(policy, null, usage, models, valves);
  const publish = next && !same && changes ? html`<h2>发布为 v${current.version + 1}</h2>
    <form method="post" action="/rules/publish">
      <input type="hidden" name="based_on" value="${current.version}">
      <p><label><input type="radio" name="rule" value="now"${changes.tighter.length ? html` disabled` : html` checked`}>
        立即：所有人这一周就换成新规则${changes.tighter.length ? html` <span class="muted">（有收紧，不能立即）</span>` : ""}</label></p>
      <p><label><input type="radio" name="rule" value="next"${changes.tighter.length ? html` checked` : ""}>
        下周起：每个人从自己的下一周开始</label></p>
      <p><label><input type="radio" name="rule" value="emergency"> 紧急：收紧的也立即生效（要写原因）</label></p>
      <p><input name="note" placeholder="原因或说明" maxlength="500" style="width:100%"></p>
      <button>发布</button>
    </form>` : "";

  const versions = state.history.map((row) => [
    html`<b>v${row.version}</b>${row.version === current.version ? html` <span class="good">现行</span>` : ""}`,
    html`${RULE[row.rule] ?? row.rule}`,
    html`<div class="wrap">${row.note ?? ""}</div>`,
    html`${time(row.published_at)}`,
    html`${count(state.open.get(row.version))}`,
  ]);

  return page("规则", html`${flash}
    <p class="muted">现行 v${current.version}（${RULE[current.rule] ?? current.rule}，${time(current.published_at)}）。每个人的这一周按它开始时的版本算；
      点数 = 成本 × ${count(POINTS_PER_USD)} × 模型倍率 × 功能倍率，加上运行费和联网费。</p>
    <h2>草稿</h2>${stale}
    <form method="post" action="/rules/draft">
      <textarea name="body" spellcheck="false">${text}</textarea>
      <div class="filters"><button>检查并保存草稿</button>${draft ? html`<span class="muted">存于 ${time(draft.saved_at)}</span>` : ""}</div>
    </form>
    ${draft ? html`<form method="post" action="/rules/discard"><button class="link">丢掉草稿</button></form>` : ""}
    ${problems}${changeView}${preview}${publish}
    <h2>版本</h2>
    ${table(["版本", "生效", "说明", "发布", "还在用它的周"], versions)}
    <details><summary>现行 v${current.version} 全文</summary><pre>${JSON.stringify(policy, null, 2)}</pre></details>`, "/rules");
}

// ---------------------------------------------------------------------------------------------------------------
// Preview: what the rules do to real runs

/** Finished runs of the last 7 UTC days by feature and model (refunded ones left out: they cost nobody points). */
interface Usage {
  feature: string;
  model: string | null;
  runs: number;
  searches: number;
  /** Model calls only; searches are priced per search. */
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

/** Points per run of a feature on a model under `policy`, from usage, or estimated from AskEval when it has none. */
function pointsPerRun(policy: Policy, feature: string, model: string | null, usage: Usage[], models: Map<string, ModelRow & { eval_usd: number | null }>) {
  const fee = policy.prices.runFee[feature] ?? 0;
  if (model === null) return { points: fee, estimated: false };
  const multiplier = (policy.prices.models[model] ?? 1) * (policy.prices.features[feature] ?? 1);
  const seen = usage.find((row) => row.feature === feature && row.model === model);
  if (seen && seen.runs > 0) {
    const points = seen.model_cost * POINTS_PER_USD * multiplier + seen.searches * policy.prices.search + seen.runs * fee;
    return { points: points / seen.runs, estimated: false };
  }
  const evalUsd = models.get(model)?.eval_usd;
  if (evalUsd === null || evalUsd === undefined) return null;
  return { points: evalUsd * POINTS_PER_USD * multiplier + fee, estimated: true };
}

/** A plan's feature under `policy`: points per run averaged over its arms by weight, and how many runs a week buys. */
function weekBuys(policy: Policy, plan: (typeof PLANS)[number], feature: string, usage: Usage[], models: Map<string, ModelRow & { eval_usd: number | null }>) {
  if (!policy.plans[plan].features.includes(feature)) return null;
  const arms = policy.routes[`${plan}/${feature}`] ?? policy.routes[`*/${feature}`] ?? [];
  const total = arms.reduce((sum, arm) => sum + arm.weight, 0);
  let points = 0;
  let estimated = false;
  for (const arm of arms) {
    const per = pointsPerRun(policy, feature, arm.model, usage, models);
    if (!per) return { points: null, runs: null, estimated: false };
    points += (per.points * arm.weight) / total;
    estimated ||= per.estimated;
  }
  return { points, runs: points > 0 ? Math.floor(policy.plans[plan].weekly / points) : null, estimated };
}

/** The most a plan can cost a month if someone uses every week up on its cheapest-priced model. */
function worstMonth(policy: Policy, plan: (typeof PLANS)[number]) {
  let lowest = Infinity;
  for (const feature of policy.plans[plan].features) {
    const arms = policy.routes[`${plan}/${feature}`] ?? policy.routes[`*/${feature}`] ?? [];
    for (const arm of arms) {
      if (arm.model) lowest = Math.min(lowest, (policy.prices.models[arm.model] ?? 1) * (policy.prices.features[feature] ?? 1));
    }
  }
  if (lowest === Infinity) return 0;
  return (policy.plans[plan].weekly * WEEKS_PER_MONTH) / POINTS_PER_USD / lowest;
}

function previewOf(
  current: Policy,
  draft: Policy | null,
  usage: Usage[],
  models: Map<string, ModelRow & { eval_usd: number | null }>,
  valves: Valves,
): Html {
  const pair = (now: string, next: string | null) => draft === null || next === now ? html`${now}` : html`${now} → <b>${next}</b>`;
  const points = (value: number | null | undefined, estimated = false) =>
    value === null || value === undefined ? "–" : `${value.toFixed(1)}${estimated ? "（估）" : ""}`;

  const usageRows = usage.map((row) => {
    const now = pointsPerRun(current, row.feature, row.model, usage, models);
    const next = draft ? pointsPerRun(draft, row.feature, row.model, usage, models) : null;
    return [
      html`${row.feature}`, html`${row.model ?? "规则（不调模型）"}`, html`${count(row.runs)}`, html`${money(row.cost / row.runs)}`,
      html`${(row.searches / row.runs).toFixed(1)}`, pair(points(now?.points), draft ? points(next?.points) : null),
    ];
  });

  const features = [...new Set([...PLANS.flatMap((plan) => current.plans[plan].features), ...(draft ? PLANS.flatMap((plan) => draft.plans[plan].features) : [])])];
  const weekRows: Html[][] = [];
  for (const plan of PLANS) {
    for (const feature of features) {
      const now = weekBuys(current, plan, feature, usage, models);
      const next = draft ? weekBuys(draft, plan, feature, usage, models) : undefined;
      if (!now && !next) continue;
      const runs = (week: ReturnType<typeof weekBuys> | undefined) =>
        week === null ? "没有" : week?.runs === null || week === undefined ? "–" : `≈ ${count(week.runs)}${week.estimated ? "（估）" : ""}`;
      weekRows.push([
        html`${plan}`, html`${feature}`,
        pair(points(now?.points, now?.estimated), draft ? points(next?.points, next?.estimated) : null),
        pair(runs(now), draft ? runs(next) : null),
      ]);
    }
  }

  const worstRows = PLANS.map((plan) => [
    html`${plan}`,
    pair(count(current.plans[plan].weekly), draft ? count(draft.plans[plan].weekly) : null),
    pair(money(worstMonth(current, plan), 2), draft ? money(worstMonth(draft, plan), 2) : null),
  ]);

  const searchPoints = (draft ?? current).prices.search;
  const warnings = (["parallel", "brave"] as const)
    .map((provider) => ({ provider, usd: provider === "parallel" ? valves.search_usd_parallel : valves.search_usd_brave }))
    .filter(({ usd }) => usd > 0 && searchPoints < usd * POINTS_PER_USD)
    .map(({ provider, usd }) => html`<li>联网每次 ${searchPoints} 点，${provider} 一次 ${money(usd, 3)} 合 ${count(usd * POINTS_PER_USD)} 点：
      走 ${provider} 的联网按低于 1 倍收${provider === valves.search_provider ? "（现在用的就是它）" : "（只在替补时用）"}</li>`);

  return html`<h2>每次运行的点数</h2>
    <p class="muted">近 7 天答完和中止的运行，按${draft ? "现行 → 草稿" : "现行"}的价格重新计价；失败的已全额退回，不算。</p>
    ${table(["功能", "模型", "次数", "每次成本", "每次联网", "每次点数"], usageRows, "近 7 天没有运行")}
    <h2>一周够用几次</h2>
    <p class="muted">每周点数 ÷ 每次点数，按路由各组的权重平均；没有用量的模型按 AskEval 每题成本估。</p>
    ${table(["套餐", "功能", "每次点数", "一周"], weekRows)}
    <h2>最坏的月成本</h2>
    <p class="muted">每周都用完、全用倍率最低的模型时，一个账户一个月最多花多少（不含联网）。</p>
    ${table(["套餐", "每周点数", "每月最多"], worstRows)}
    ${warnings.length ? html`<ul class="bad">${warnings}</ul>` : ""}`;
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
 * Publishes the stored draft (what the page showed, not what the form says) as the next version. Returns an error to
 * show, or null.
 */
export async function publish(db: D1Database, form: FormData, now: Date): Promise<string | null> {
  const rule = String(form.get("rule") ?? "");
  const note = String(form.get("note") ?? "").trim().slice(0, 500) || null;
  const basedOn = Number(form.get("based_on"));
  if (!(rule in RULE)) return "选一种生效方式";
  const { current, policy, draft, models, valves } = await load(db, now);
  if (!draft) return "没有草稿";
  if (basedOn !== current.version) return `规则刚变成 v${current.version}，先看一遍新的变化`;
  const checked = check(draft.body, models, valves.promised_multiple);
  if ("problems" in checked) return `草稿有问题：${checked.problems.join("；")}`;
  if (checked.body === JSON.stringify(policy)) return "草稿和现在的规则一样";
  const { tighter } = compare(policy, checked.policy);
  if (rule === "now" && tighter.length) return `有收紧（${tighter.join("，")}），只能下周起或紧急发布`;
  if (rule === "emergency" && !note) return "紧急发布要写原因";

  const version = current.version + 1;
  const at = now.toISOString();
  // Every statement after the insert runs only if this publish inserted the version, so a second tab that published
  // first leaves nothing half done.
  const published = "EXISTS (SELECT 1 FROM policies WHERE version = ?1 AND published_at = ?2 AND body = ?3)";
  const statements = [
    db.prepare(
      `INSERT INTO policies (version, body, rule, note, published_at)
       SELECT ?1, ?3, ?4, ?5, ?2 WHERE (SELECT max(version) FROM policies) = ?6`,
    ).bind(version, at, checked.body, rule, note, current.version),
    db.prepare(
      `INSERT INTO admin_changes (kind, key, old_value, new_value, note)
       SELECT 'policy', ?6, ?4, ?1, ?5 WHERE ${published}`,
    ).bind(version, at, checked.body, current.version, [RULE[rule], note].filter(Boolean).join("："), `v${version}`),
    db.prepare(`DELETE FROM policy_draft WHERE ${published}`).bind(version, at, checked.body),
  ];
  if (rule !== "next") {
    statements.push(
      db.prepare(`UPDATE periods SET policy_version = ?1 WHERE end_ms > ?4 AND ${published}`).bind(version, at, checked.body, now.getTime()),
      db.prepare(`UPDATE periods SET limit_points = ${LIMIT_OF_PERIOD} WHERE end_ms > ?2 AND policy_version = ?1`).bind(version, now.getTime()),
    );
  }
  await db.batch(statements);
  const row = await db.prepare(`SELECT 1 FROM policies WHERE ${published}`).bind(version, at, checked.body).first();
  return row ? null : "规则刚被别处发布过，刷新再看";
}
