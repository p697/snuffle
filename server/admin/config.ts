// Safety valves and the model catalogue (prices and multipliers). The ask Worker reads both on every request, so a
// change here applies to the next request; each change is logged in admin_changes. The rules (plans, routes): rules.ts.
import { parsePolicy } from "../src/policy.ts";
import { html, page, sectionLinks, table, time } from "./html.ts";

import type { CatalogModel } from "./catalog.ts";

type Kind = "int" | "usd" | "search" | "paused";

const VALVES: Record<string, { label: string; hint: string; kind: Kind; group: string }> = {
  paused: { group: "运行与额度", label: "暂停的功能", hint: "这些功能不开始新的运行，逗号分隔；* 是全部；留空不停", kind: "paused" },
  pool_free_usd: { group: "运行与额度", label: "免费池每日上限", hint: "免费账户的模型和搜索，按 UTC 日；到了只拒绝免费版的新运行", kind: "usd" },
  pool_paid_usd: { group: "运行与额度", label: "付费池每日上限", hint: "试用、Pro、买断", kind: "usd" },
  promised_multiple: { group: "运行与额度", label: "付费墙倍数", hint: "Pro 的额度至少是免费版的这么多倍，付费墙照这个数写；改它要先看商店文案", kind: "int" },
  search_provider: { group: "联网搜索", label: "网页搜索", hint: "parallel 失败时会用 brave 再试一次", kind: "search" },
  search_usd_parallel: { group: "联网搜索", label: "Parallel 单价", hint: "每次，记账用", kind: "usd" },
  search_usd_brave: { group: "联网搜索", label: "Brave 单价", hint: "每次，记账用", kind: "usd" },
  search_multiplier: { group: "联网搜索", label: "联网倍率", hint: "联网积分 = 实际成本 × 1000 × 这个数；1 是按成本收", kind: "usd" },
  byok_daily_searches: { group: "联网搜索", label: "自带模型每日搜索", hint: "每账户每 UTC 日", kind: "int" },
  feedback_daily: { group: "客户端与测试", label: "每日反馈", hint: "每账户每 UTC 日", kind: "int" },
  test_packs_per_month: { group: "客户端与测试", label: "免费测试包", hint: "每账户每 UTC 月；上架前改成 0", kind: "int" },
  min_build: { group: "客户端与测试", label: "最低 App 构建号", hint: "更旧的构建会被要求更新", kind: "int" },
};

export async function configPage(db: D1Database, url: URL) {
  const [valves, changes, alerts] = await db.batch([
    db.prepare("SELECT key, value, updated_at FROM valves"),
    db.prepare("SELECT * FROM admin_changes WHERE kind IN ('valve', 'model') ORDER BY id DESC LIMIT 50"),
    db.prepare("SELECT * FROM alerts ORDER BY sent_at DESC LIMIT 20"),
  ]);
  const values = new Map((valves.results as { key: string; value: string | number; updated_at: string }[]).map((row) => [row.key, row]));
  const keys = [...Object.keys(VALVES).filter((key) => values.has(key)), ...[...values.keys()].filter((key) => !(key in VALVES))];

  const input = (key: string, value: string | number) => {
    const kind = VALVES[key]?.kind ?? (typeof value === "number" ? "usd" : "paused");
    if (kind === "search") {
      return html`<select aria-label="${VALVES[key]?.label ?? key}" name="value">${["parallel", "brave"].map((choice) => html`<option${choice === String(value) ? html` selected` : ""}>${choice}</option>`)}</select>`;
    }
    if (kind === "paused") return html`<input aria-label="${VALVES[key]?.label ?? key}" name="value" value="${value}" placeholder="不停">`;
    return html`<input aria-label="${VALVES[key]?.label ?? key}" name="value" value="${value}" type="number" min="0" step="${kind === "int" ? 1 : "any"}" required>`;
  };
  const groups = Map.groupBy(keys, key => VALVES[key]?.group ?? "其他设置");
  const valveGroups = [...groups].map(([group, members]) => html`<details><summary>${group}</summary>
    ${members.map(key => {
      const row = values.get(key)!;
      return html`<div class="valve"><div><b>${VALVES[key]?.label ?? key}</b><small>${VALVES[key]?.hint}</small></div>
        <form class="inline" method="post" action="/config"><input type="hidden" name="key" value="${key}">
        ${input(key, row.value)}<button>保存</button></form>
        <small>更新于 ${time(row.updated_at)} UTC</small></div>`;
    })}</details>`);

  const changeRows = (changes.results as { key: string; old_value: unknown; new_value: unknown; changed_at: string }[]).map((change) => [
    html`${time(change.changed_at)}`, html`${change.key}`, html`<div class="wrap">${String(change.old_value ?? "–")}</div>`,
    html`<div class="wrap">${String(change.new_value ?? "–")}</div>`,
  ]);
  const alertRows = (alerts.results as { key: string; sent_at: string }[]).map((alert) => [html`${time(alert.sent_at)}`, html`${alert.key}`]);

  const error = url.searchParams.get("error");
  const saved = url.searchParams.get("saved");
  return page("设置", html`
    ${error ? html`<div class="note">没保存：${error}</div>` : saved ? html`<p class="notice" role="status">${saved === "测试邮件" ? "测试邮件已发送" : `已保存 ${saved}`}</p>` : ""}
    <a id="models" class="settings-entry" href="/models"><span><b>模型与成本</b><small>查看当前模型、调用成本和单价</small></span><strong>管理模型 →</strong></a>
    ${sectionLinks([["valves", "安全阀"], ["alerts", "告警邮件"], ["history", "改动记录"]])}
    <h2 id="valves">安全阀</h2>
    <p class="muted">保存后从下一次请求起生效。</p>
    ${valveGroups}
    <section aria-labelledby="alerts"><div class="section-heading"><h2 id="alerts">告警邮件</h2>
      <form method="post" action="/alerts/test"><button>发一封测试邮件</button></form></div>
      ${table(["发出", "告警"], alertRows, "还没发过")}</section>
    <h2 id="history">改动记录</h2>
    ${table(["时间", "项", "原来", "改成"], changeRows, "还没改过")}`, "/config");
}

/** The rules in force. */
async function currentPolicy(db: D1Database) {
  const row = (await db.prepare("SELECT version, body FROM policies ORDER BY version DESC LIMIT 1").first<{ version: number; body: string }>())!;
  return { policy: parsePolicy(JSON.parse(row.body)), version: row.version };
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
    const { policy } = await currentPolicy(db);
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
  const { policy, version } = await currentPolicy(db);
  for (const arms of Object.values(policy.routes)) {
    for (const arm of arms) {
      if (arm.model === id && arm.effort && !efforts.split(",").includes(arm.effort)) return `规则还在用它的 ${arm.effort} 档，要留着`;
    }
  }
  const old = await db.prepare("SELECT * FROM models WHERE id = ?1").bind(id).first<CatalogModel>();
  const evaluated = evalScore !== null || evalUsd !== null || evalMs !== null;
  const row = {
    id, provider, input_usd: prices[0], cached_usd: prices[1], written_usd: prices[2], output_usd: prices[3], efforts,
    eval_score: evaluated ? evalScore : old?.eval_score ?? null,
    eval_usd: evaluated ? evalUsd : old?.eval_usd ?? null,
    eval_ms: evaluated ? evalMs : old?.eval_ms ?? null,
    eval_at: evaluated ? now.toISOString().slice(0, 10) : old?.eval_at ?? null,
  };
  const [saved] = await db.batch([
    db.prepare(
      `INSERT INTO models (id, provider, input_usd, cached_usd, written_usd, output_usd, efforts, eval_score, eval_usd, eval_ms, eval_at)
       SELECT ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11 WHERE (SELECT max(version) FROM policies) = ?12
       ON CONFLICT (id) DO UPDATE SET provider = ?2, input_usd = ?3, cached_usd = ?4, written_usd = ?5, output_usd = ?6,
                                      efforts = ?7, eval_score = ?8, eval_usd = ?9, eval_ms = ?10, eval_at = ?11`,
    ).bind(id, provider, prices[0], prices[1], prices[2], prices[3], efforts, row.eval_score, row.eval_usd, row.eval_ms, row.eval_at, version),
    logModelChange(db, id, old, row),
  ]);
  return saved.meta.changes ? null : "规则已更新，请刷新后重试";
}

// Follow a conditional catalogue write inside the same transaction.
function logModelChange(db: D1Database, id: string, old: unknown, next: unknown) {
  return db.prepare(`INSERT INTO admin_changes (kind, key, old_value, new_value)
    SELECT 'model', ?1, ?2, ?3 WHERE changes() = 1`).bind(id, old ? JSON.stringify(old) : null, next ? JSON.stringify(next) : null);
}

export async function deleteModel(db: D1Database, form: FormData): Promise<string | null> {
  const id = String(form.get("id") ?? "");
  const old = await db.prepare("SELECT * FROM models WHERE id = ?1").bind(id).first<CatalogModel>();
  if (!old) return null;
  const { policy, version } = await currentPolicy(db);
  if (Object.values(policy.routes).some(arms => arms.some(a => a.model === id))) return "规则还在用它，先更换模型";
  const [deleted] = await db.batch([
    db.prepare("DELETE FROM models WHERE id = ?1 AND (SELECT max(version) FROM policies) = ?2").bind(id, version),
    logModelChange(db, id, old, null),
  ]);
  return deleted.meta.changes ? null : "模型或规则已更新，请刷新后重试";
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
