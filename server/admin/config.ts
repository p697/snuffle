// Safety valves and the model catalogue (prices and multipliers). The ask Worker reads both on every request, so a
// change here applies to the next request; each change is logged in admin_changes. The rules (plans, routes): rules.ts.
import { parsePolicy, type Policy } from "../src/policy.ts";
import { html, money, page, sectionLinks, seconds, table, time } from "./html.ts";

type Kind = "int" | "usd" | "search" | "paused";

const VALVES: Record<string, { label: string; hint: string; kind: Kind }> = {
  paused: { label: "暂停的功能", hint: "这些功能不开始新的运行，逗号分隔；* 是全部；留空不停", kind: "paused" },
  pool_free_usd: { label: "免费池每日上限", hint: "免费账户的模型和搜索，按 UTC 日；到了只拒绝免费版的新运行", kind: "usd" },
  pool_paid_usd: { label: "付费池每日上限", hint: "试用、Pro、买断", kind: "usd" },
  promised_multiple: { label: "付费墙倍数", hint: "Pro 的额度至少是免费版的这么多倍，付费墙照这个数写；改它要先看商店文案", kind: "int" },
  search_provider: { label: "网页搜索", hint: "parallel 失败时会用 brave 再试一次", kind: "search" },
  search_usd_parallel: { label: "Parallel 单价", hint: "每次，记账用", kind: "usd" },
  search_usd_brave: { label: "Brave 单价", hint: "每次，记账用", kind: "usd" },
  search_multiplier: { label: "联网倍率", hint: "联网积分 = 实际成本 × 1000 × 这个数；1 是按成本收", kind: "usd" },
  byok_daily_searches: { label: "自带模型每日搜索", hint: "每账户每 UTC 日", kind: "int" },
  feedback_daily: { label: "每日反馈", hint: "每账户每 UTC 日", kind: "int" },
  test_packs_per_month: { label: "免费测试包", hint: "每账户每 UTC 月；上架前改成 0", kind: "int" },
  min_build: { label: "最低 App 构建号", hint: "更旧的构建会被要求更新", kind: "int" },
};

interface Model {
  id: string;
  provider: string;
  input_usd: number;
  cached_usd: number;
  written_usd: number;
  output_usd: number;
  efforts: string;
  eval_score: number | null;
  eval_usd: number | null;
  eval_ms: number | null;
  eval_at: string | null;
  multiplier: number;
}

export async function configPage(db: D1Database, url: URL, now: Date) {
  const [valves, models, changes, alerts] = await db.batch([
    db.prepare("SELECT key, value, updated_at FROM valves"),
    db.prepare("SELECT * FROM models ORDER BY provider, id"),
    db.prepare("SELECT * FROM admin_changes WHERE kind IN ('valve', 'model') ORDER BY id DESC LIMIT 50"),
    db.prepare("SELECT * FROM alerts ORDER BY sent_at DESC LIMIT 20"),
  ]);
  const values = new Map((valves.results as { key: string; value: string | number; updated_at: string }[]).map((row) => [row.key, row]));
  const modelRows = models.results as unknown as Model[];
  const inUse = await modelsInUse(db);
  const keys = [...Object.keys(VALVES).filter((key) => values.has(key)), ...[...values.keys()].filter((key) => !(key in VALVES))];

  const input = (key: string, value: string | number) => {
    const kind = VALVES[key]?.kind ?? (typeof value === "number" ? "usd" : "paused");
    if (kind === "search") {
      return html`<select aria-label="${VALVES[key]?.label ?? key}" name="value">${["parallel", "brave"].map((choice) => html`<option${choice === String(value) ? html` selected` : ""}>${choice}</option>`)}</select>`;
    }
    if (kind === "paused") return html`<input aria-label="${VALVES[key]?.label ?? key}" name="value" value="${value}" placeholder="不停">`;
    return html`<input aria-label="${VALVES[key]?.label ?? key}" name="value" value="${value}" type="number" min="0" step="${kind === "int" ? 1 : "any"}" required>`;
  };
  const valveRows = keys.map((key) => {
    const row = values.get(key)!;
    return [
      html`<b>${VALVES[key]?.label ?? key}</b><br><span class="muted">${VALVES[key]?.hint ?? ""}</span>`,
      html`<form class="inline" method="post" action="/config"><input type="hidden" name="key" value="${key}">${input(key, row.value)}<button>保存</button></form>`,
      html`<span class="muted">${time(row.updated_at)}</span>`,
    ];
  });

  const modelTable = modelRows.map((model) => [
    html`<b>${model.id}</b>${inUse.has(model.id) ? html` <span class="good">在用</span>` : ""}`,
    html`${model.provider}`,
    html`${money(model.input_usd, 3)} / ${money(model.cached_usd, 3)} / ${money(model.written_usd, 3)} / ${money(model.output_usd, 3)}`,
    html`<form class="inline" method="post" action="/models/multiplier"><input type="hidden" name="id" value="${model.id}"><input aria-label="${model.id} 倍率" name="multiplier" type="number" step="any" min="0.01" max="10" value="${model.multiplier}" style="width:5em" required><button>保存</button></form>
      ${model.multiplier < 1 ? html`<span class="bad">补贴</span>` : model.multiplier > 1 ? html`<span class="good">赚</span>` : html`<span class="muted">按成本</span>`}`,
    html`${model.efforts}`,
    html`${model.eval_score ?? "–"} · ${model.eval_usd === null ? "–" : money(model.eval_usd)} · ${seconds(model.eval_ms)}
      <span class="muted">${model.eval_at ?? ""}</span>`,
    inUse.has(model.id)
      ? html``
      : html`<form method="post" action="/models/delete"><input type="hidden" name="id" value="${model.id}"><button class="link">删除</button></form>`,
  ]);

  const changeRows = (changes.results as { key: string; old_value: unknown; new_value: unknown; changed_at: string }[]).map((change) => [
    html`${time(change.changed_at)}`, html`${change.key}`, html`<div class="wrap">${String(change.old_value ?? "–")}</div>`,
    html`<div class="wrap">${String(change.new_value ?? "–")}</div>`,
  ]);
  const alertRows = (alerts.results as { key: string; sent_at: string }[]).map((alert) => [html`${time(alert.sent_at)}`, html`${alert.key}`]);

  const error = url.searchParams.get("error");
  const saved = url.searchParams.get("saved");
  return page("设置", html`
    ${error ? html`<div class="note">没保存：${error}</div>` : saved ? html`<p class="notice" role="status">已保存 ${saved}</p>` : ""}
    ${sectionLinks([["valves", "安全阀"], ["models", "模型目录"], ["history", "改动记录"], ["alerts", "告警邮件"]])}
    <h2 id="valves">安全阀</h2>
    <p class="muted">不进规则版本，随时生效；只拒绝新的请求，不改用户已经用掉的。</p>
    ${table(["阀门", "值", "改于"], valveRows)}
    <h2 id="models">模型目录</h2>
    <p class="muted">积分 = 成本 × 1000 × 倍率：大于 1 赚钱，小于 1 补贴用户。改了下一次调用就按新倍率扣。</p>
    ${table(["模型", "服务商", "每百万 token：输入 / 缓存读 / 缓存写 / 输出", "倍率", "档位", "AskEval 分数 · 每题成本 · 耗时", ""], modelTable)}
    <details><summary>添加或更新模型</summary>
    <form class="filters" method="post" action="/models">
      <label>模型 ID<input name="id" required></label>
      <label>服务商<select name="provider"><option>openai</option><option>anthropic</option></select></label>
      <label>输入<input name="input_usd" type="number" step="any" min="0" required></label>
      <label>缓存读<input name="cached_usd" type="number" step="any" min="0" required></label>
      <label>缓存写<input name="written_usd" type="number" step="any" min="0" required></label>
      <label>输出<input name="output_usd" type="number" step="any" min="0" required></label>
      <label>推理档位<input name="efforts" placeholder="low,medium,high" required></label>
      <label>AskEval 分数<input name="eval_score" type="number" step="any" min="0"></label>
      <label>每题成本<input name="eval_usd" type="number" step="any" min="0"></label>
      <label>耗时 ms<input name="eval_ms" type="number" step="1" min="0"></label>
      <button>添加或更新</button>
    </form>
    <p class="muted">价格用来记账、算积分和池子上限；填错会让用户的额度和上限一起失准。新模型的倍率先是 1.5。规则还在用的模型不能删。</p></details>
    <h2 id="history">改动记录</h2>
    ${table(["时间", "项", "原来", "改成"], changeRows, "还没改过")}
    <h2 id="alerts">告警邮件</h2>
    ${table(["发出", "告警"], alertRows, "还没发过")}
    <form method="post" action="/alerts/test"><button>发一封测试邮件</button></form>`, "/config");
}

/** The rules in force. */
async function currentPolicy(db: D1Database): Promise<Policy> {
  const row = await db.prepare("SELECT body FROM policies ORDER BY version DESC LIMIT 1").first<{ body: string }>();
  return parsePolicy(JSON.parse(row!.body));
}

async function modelsInUse(db: D1Database): Promise<Set<string>> {
  const used = new Set<string>();
  for (const arms of Object.values((await currentPolicy(db)).routes)) for (const arm of arms) if (arm.model) used.add(arm.model);
  return used;
}

const number = (text: string, kind: "int" | "usd") => {
  const value = Number(text);
  if (text.trim() === "" || !Number.isFinite(value) || value < 0 || value > 1_000_000) return null;
  if (kind === "int" && !Number.isInteger(value)) return null;
  return value;
};

/** Saves one valve; returns an error to show, or null. */
export async function saveValve(db: D1Database, form: FormData, now: Date): Promise<string | null> {
  const key = String(form.get("key") ?? "");
  const text = String(form.get("value") ?? "").trim();
  const current = await db.prepare("SELECT value FROM valves WHERE key = ?1").bind(key).first<{ value: string | number }>();
  if (!current) return "没有这个阀门";
  const kind = VALVES[key]?.kind ?? (typeof current.value === "number" ? "usd" : "paused");
  let value: string | number | null = text;
  if (kind === "int" || kind === "usd") {
    value = number(text, kind);
    if (value === null) return kind === "int" ? "要一个非负整数" : "要一个非负数";
  } else if (kind === "search") {
    if (text !== "parallel" && text !== "brave") return "只能是 parallel 或 brave";
  } else if (kind === "paused") {
    value = text.split(",").map((name) => name.trim()).filter(Boolean).join(",");
    if (!/^(\*|[a-z][a-z0-9_]*(,[a-z][a-z0-9_]*)*)?$/.test(value)) return "写功能名，逗号分隔，或 *";
  }
  if (key === "promised_multiple") {
    const policy = await currentPolicy(db);
    try {
      parsePolicy(policy, { promisedMultiple: Number(value) });
    } catch (error) {
      return `现在的规则做不到：${error instanceof Error ? error.message : error}`;
    }
  }
  if (value === current.value) return null;
  await db.batch([
    db.prepare("UPDATE valves SET value = ?2, updated_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now') WHERE key = ?1").bind(key, value),
    logChange(db, "valve", key, current.value, value),
  ]);
  return null;
}

export function logChange(db: D1Database, kind: "valve" | "model" | "policy" | "account", key: string, old: unknown, value: unknown, note: string | null = null) {
  return db.prepare("INSERT INTO admin_changes (kind, key, old_value, new_value, note) VALUES (?1, ?2, ?3, ?4, ?5)")
    .bind(kind, key, old ?? null, value ?? null, note);
}

/** Adds a model (at a multiplier of 1.5) or updates its prices, efforts and AskEval results. */
export async function saveModel(db: D1Database, form: FormData, now: Date): Promise<string | null> {
  const id = String(form.get("id") ?? "").trim();
  const provider = String(form.get("provider") ?? "");
  const efforts = String(form.get("efforts") ?? "").replace(/\s/g, "");
  if (!/^[A-Za-z0-9._:-]{1,100}$/.test(id)) return "模型 id 不对";
  if (provider !== "openai" && provider !== "anthropic") return "服务商只能是 openai 或 anthropic";
  if (!/^[a-z]+(,[a-z]+)*$/.test(efforts)) return "档位写成 low,medium,high";
  const prices = (["input_usd", "cached_usd", "written_usd", "output_usd"] as const).map((name) => number(String(form.get(name) ?? ""), "usd"));
  if (prices.some((price) => price === null || price > 1000)) return "价格要是 0 到 1000 之间的数";
  const optional = (name: string, kind: "int" | "usd") => {
    const text = String(form.get(name) ?? "").trim();
    return text === "" ? null : number(text, kind);
  };
  const evalScore = optional("eval_score", "usd");
  const evalUsd = optional("eval_usd", "usd");
  const evalMs = optional("eval_ms", "int");
  for (const arms of Object.values((await currentPolicy(db)).routes)) {
    for (const arm of arms) {
      if (arm.model === id && arm.effort && !efforts.split(",").includes(arm.effort)) return `规则还在用它的 ${arm.effort} 档，要留着`;
    }
  }
  const old = await db.prepare("SELECT * FROM models WHERE id = ?1").bind(id).first<Model>();
  const evaluated = evalScore !== null || evalUsd !== null || evalMs !== null;
  const row = {
    id, provider, input_usd: prices[0], cached_usd: prices[1], written_usd: prices[2], output_usd: prices[3], efforts,
    eval_score: evaluated ? evalScore : old?.eval_score ?? null,
    eval_usd: evaluated ? evalUsd : old?.eval_usd ?? null,
    eval_ms: evaluated ? evalMs : old?.eval_ms ?? null,
    eval_at: evaluated ? now.toISOString().slice(0, 10) : old?.eval_at ?? null,
  };
  await db.batch([
    db.prepare(
      `INSERT INTO models (id, provider, input_usd, cached_usd, written_usd, output_usd, efforts, eval_score, eval_usd, eval_ms, eval_at)
       VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
       ON CONFLICT (id) DO UPDATE SET provider = ?2, input_usd = ?3, cached_usd = ?4, written_usd = ?5, output_usd = ?6,
                                      efforts = ?7, eval_score = ?8, eval_usd = ?9, eval_ms = ?10, eval_at = ?11`,
    ).bind(id, provider, prices[0], prices[1], prices[2], prices[3], efforts, row.eval_score, row.eval_usd, row.eval_ms, row.eval_at),
    logChange(db, "model", id, old ? JSON.stringify(old) : null, JSON.stringify(row)),
  ]);
  return null;
}

export async function deleteModel(db: D1Database, form: FormData): Promise<string | null> {
  const id = String(form.get("id") ?? "");
  const old = await db.prepare("SELECT * FROM models WHERE id = ?1").bind(id).first<Model>();
  if (!old) return null;
  if ((await modelsInUse(db)).has(id)) return "规则还在用它，先改规则";
  await db.batch([db.prepare("DELETE FROM models WHERE id = ?1").bind(id), logChange(db, "model", id, JSON.stringify(old), null)]);
  return null;
}

/** Sets a model's multiplier: credits per call = cost × 1,000 × it, from the next call. */
export async function saveMultiplier(db: D1Database, form: FormData): Promise<string | null> {
  const id = String(form.get("id") ?? "");
  const multiplier = Number(String(form.get("multiplier") ?? "").trim() || Number.NaN);
  if (!(multiplier >= 0.01 && multiplier <= 10)) return "倍率要在 0.01 到 10 之间";
  const old = await db.prepare("SELECT multiplier FROM models WHERE id = ?1").bind(id).first<{ multiplier: number }>();
  if (!old) return "没有这个模型";
  if (old.multiplier === multiplier) return null;
  await db.batch([
    db.prepare("UPDATE models SET multiplier = ?2 WHERE id = ?1").bind(id, multiplier),
    logChange(db, "model", `${id} 倍率`, old.multiplier, multiplier),
  ]);
  return null;
}
