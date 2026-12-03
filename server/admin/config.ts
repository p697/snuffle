// Operator settings (app_config) and the official models. The ask Worker reads both on every request, so a change here
// applies to the next question; each change is logged in config_changes.
import { html, money, page, table, time } from "./html.ts";

type Kind = "int" | "usd" | "model" | "effort" | "search";

const SETTINGS: Record<string, { label: string; hint: string; kind: Kind }> = {
  official_model: { label: "官方模型", hint: "免费试问和 Pro 的提问都用它", kind: "model" },
  official_effort: { label: "推理档位", hint: "官方模型允许的档位", kind: "effort" },
  search_provider: { label: "网页搜索", hint: "parallel 失败时会用 brave 再试一次", kind: "search" },
  daily_usd_ceiling: { label: "每日花费上限", hint: "所有人的模型和搜索，按 UTC 日；到了就拒绝新提问", kind: "usd" },
  trial_questions: { label: "免费试问", hint: "每个 Apple 账户一共", kind: "int" },
  monthly_questions: { label: "Pro 每月次数", hint: "订阅和买断都是，按购买日算月", kind: "int" },
  pack_questions: { label: "加油包次数", hint: "每买一次，兑换时定下", kind: "int" },
  test_packs_per_month: { label: "免费测试包", hint: "每账户每 UTC 月；上架前改成 0", kind: "int" },
  account_daily_questions: { label: "每账户每日提问", hint: "防刷，不管答没答完", kind: "int" },
  question_searches: { label: "每题网页搜索", hint: "官方提问", kind: "int" },
  byok_daily_searches: { label: "自带模型每日搜索", hint: "每账户每 UTC 日", kind: "int" },
  feedback_daily: { label: "每日反馈", hint: "每账户每 UTC 日", kind: "int" },
  search_usd_parallel: { label: "Parallel 单价", hint: "每次，记账用", kind: "usd" },
  search_usd_brave: { label: "Brave 单价", hint: "每次，记账用", kind: "usd" },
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
}

export async function configPage(db: D1Database, url: URL) {
  const [settings, models, changes, alerts] = await db.batch([
    db.prepare("SELECT key, value, updated_at FROM app_config"),
    db.prepare("SELECT * FROM models ORDER BY provider, id"),
    db.prepare("SELECT * FROM config_changes ORDER BY id DESC LIMIT 50"),
    db.prepare("SELECT * FROM alerts ORDER BY sent_at DESC LIMIT 20"),
  ]);
  const values = new Map((settings.results as { key: string; value: string | number; updated_at: string }[]).map((row) => [row.key, row]));
  const modelRows = models.results as unknown as Model[];
  const official = String(values.get("official_model")?.value ?? "");
  const efforts = modelRows.find((model) => model.id === official)?.efforts.split(",") ?? [];
  const keys = [...Object.keys(SETTINGS).filter((key) => values.has(key)), ...[...values.keys()].filter((key) => !(key in SETTINGS))];

  const input = (key: string, value: string | number) => {
    const kind = SETTINGS[key]?.kind ?? (typeof value === "number" ? "usd" : "text");
    const choices = kind === "model" ? modelRows.map((model) => model.id) : kind === "effort" ? efforts : kind === "search" ? ["parallel", "brave"] : null;
    if (choices) {
      return html`<select name="value">${choices.map((choice) => html`<option${choice === String(value) ? html` selected` : ""}>${choice}</option>`)}</select>`;
    }
    return html`<input name="value" value="${value}" ${kind === "int" || kind === "usd" ? html`type="number" min="0" step="${kind === "int" ? 1 : "any"}"` : ""} required>`;
  };
  const settingRows = keys.map((key) => {
    const row = values.get(key)!;
    return [
      html`<b>${SETTINGS[key]?.label ?? key}</b><br><span class="muted">${SETTINGS[key]?.hint ?? ""}</span>`,
      html`<form class="inline" method="post" action="/config"><input type="hidden" name="key" value="${key}">${input(key, row.value)}<button>保存</button></form>`,
      html`<span class="muted">${time(row.updated_at)}</span>`,
    ];
  });

  const modelTable = modelRows.map((model) => [
    html`<b>${model.id}</b>${model.id === official ? html` <span class="good">官方</span>` : ""}`,
    html`${model.provider}`,
    html`${money(model.input_usd, 3)} / ${money(model.cached_usd, 3)} / ${money(model.written_usd, 3)} / ${money(model.output_usd, 3)}`,
    html`${model.efforts}`,
    model.id === official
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
  return page("配置", html`
    ${error ? html`<div class="note">没保存：${error}</div>` : saved ? html`<p class="good">已保存 ${saved}</p>` : ""}
    ${table(["设置", "值", "改于"], settingRows)}
    <h2>官方模型</h2>
    ${table(["模型", "服务商", "每百万 token：输入 / 缓存读 / 缓存写 / 输出", "档位", ""], modelTable)}
    <form class="filters" method="post" action="/models">
      <input name="id" placeholder="模型 id" required>
      <select name="provider"><option>openai</option><option>anthropic</option></select>
      <input name="input_usd" type="number" step="any" min="0" placeholder="输入" required>
      <input name="cached_usd" type="number" step="any" min="0" placeholder="缓存读" required>
      <input name="written_usd" type="number" step="any" min="0" placeholder="缓存写" required>
      <input name="output_usd" type="number" step="any" min="0" placeholder="输出" required>
      <input name="efforts" placeholder="low,medium,high" required>
      <button>添加或更新</button>
    </form>
    <p class="muted">价格只用来记账和算每日上限；填错会让上限失准。</p>
    <h2>改动记录</h2>
    ${table(["时间", "项", "原来", "改成"], changeRows, "还没改过")}
    <h2>告警邮件</h2>
    ${table(["发出", "告警"], alertRows, "还没发过")}
    <form method="post" action="/alerts/test"><button>发一封测试邮件</button></form>`, "/config");
}

const number = (text: string, kind: "int" | "usd") => {
  const value = Number(text);
  if (text.trim() === "" || !Number.isFinite(value) || value < 0 || value > 1_000_000) return null;
  if (kind === "int" && !Number.isInteger(value)) return null;
  return value;
};

/** Saves one setting; returns an error to show, or null. */
export async function saveSetting(db: D1Database, form: FormData): Promise<string | null> {
  const key = String(form.get("key") ?? "");
  const text = String(form.get("value") ?? "").trim();
  const current = await db.prepare("SELECT value FROM app_config WHERE key = ?1").bind(key).first<{ value: string | number }>();
  if (!current) return "没有这项设置";
  const kind = SETTINGS[key]?.kind ?? (typeof current.value === "number" ? "usd" : "text");
  const extra: D1PreparedStatement[] = [];
  let value: string | number | null = text;
  if (kind === "int" || kind === "usd") {
    value = number(text, kind);
    if (value === null) return kind === "int" ? "要一个非负整数" : "要一个非负数";
  } else if (kind === "search") {
    if (text !== "parallel" && text !== "brave") return "只能是 parallel 或 brave";
  } else if (kind === "model") {
    const model = await db.prepare("SELECT efforts FROM models WHERE id = ?1").bind(text).first<{ efforts: string }>();
    if (!model) return "先在下面添加这个模型";
    const effort = await db.prepare("SELECT value FROM app_config WHERE key = 'official_effort'").first<{ value: string }>();
    const allowed = model.efforts.split(",");
    // The new model may not have the current effort: it moves to the model's first.
    if (effort && !allowed.includes(effort.value)) extra.push(...change(db, "official_effort", effort.value, allowed[0]));
  } else if (kind === "effort") {
    const model = await db.prepare("SELECT efforts FROM models WHERE id = (SELECT value FROM app_config WHERE key = 'official_model')")
      .first<{ efforts: string }>();
    if (!model?.efforts.split(",").includes(text)) return "官方模型没有这个档位";
  } else if (!text) {
    return "不能为空";
  }
  if (value === current.value) return null;
  await db.batch([...change(db, key, current.value, value), ...extra]);
  return null;
}

function change(db: D1Database, key: string, old: unknown, value: unknown) {
  return [
    db.prepare("UPDATE app_config SET value = ?2, updated_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now') WHERE key = ?1").bind(key, value),
    db.prepare("INSERT INTO config_changes (key, old_value, new_value) VALUES (?1, ?2, ?3)").bind(key, old, value),
  ];
}

/** Adds a model or updates its prices and efforts. */
export async function saveModel(db: D1Database, form: FormData): Promise<string | null> {
  const id = String(form.get("id") ?? "").trim();
  const provider = String(form.get("provider") ?? "");
  const efforts = String(form.get("efforts") ?? "").replace(/\s/g, "");
  if (!/^[A-Za-z0-9._:-]{1,100}$/.test(id)) return "模型 id 不对";
  if (provider !== "openai" && provider !== "anthropic") return "服务商只能是 openai 或 anthropic";
  if (!/^[a-z]+(,[a-z]+)*$/.test(efforts)) return "档位写成 low,medium,high";
  const prices = (["input_usd", "cached_usd", "written_usd", "output_usd"] as const).map((name) => number(String(form.get(name) ?? ""), "usd"));
  if (prices.some((price) => price === null || price > 1000)) return "价格要是 0 到 1000 之间的数";
  const old = await db.prepare("SELECT * FROM models WHERE id = ?1").bind(id).first<Model>();
  const config = await db.prepare(
    "SELECT (SELECT value FROM app_config WHERE key = 'official_model') AS model, (SELECT value FROM app_config WHERE key = 'official_effort') AS effort",
  ).first<{ model: string; effort: string }>();
  if (config?.model === id && !efforts.split(",").includes(config.effort)) return `它是官方模型，档位里要留着 ${config.effort}`;
  const row = { id, provider, input_usd: prices[0], cached_usd: prices[1], written_usd: prices[2], output_usd: prices[3], efforts };
  await db.batch([
    db.prepare(
      `INSERT INTO models (id, provider, input_usd, cached_usd, written_usd, output_usd, efforts) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
       ON CONFLICT (id) DO UPDATE SET provider = ?2, input_usd = ?3, cached_usd = ?4, written_usd = ?5, output_usd = ?6, efforts = ?7`,
    ).bind(id, provider, prices[0], prices[1], prices[2], prices[3], efforts),
    db.prepare("INSERT INTO config_changes (key, old_value, new_value) VALUES (?1, ?2, ?3)")
      .bind(`model:${id}`, old ? JSON.stringify(old) : null, JSON.stringify(row)),
  ]);
  return null;
}

export async function deleteModel(db: D1Database, form: FormData): Promise<string | null> {
  const id = String(form.get("id") ?? "");
  const [old, official] = await Promise.all([
    db.prepare("SELECT * FROM models WHERE id = ?1").bind(id).first<Model>(),
    db.prepare("SELECT value FROM app_config WHERE key = 'official_model'").first<{ value: string }>(),
  ]);
  if (!old) return null;
  if (official?.value === id) return "官方模型不能删，先换一个";
  await db.batch([
    db.prepare("DELETE FROM models WHERE id = ?1").bind(id),
    db.prepare("INSERT INTO config_changes (key, old_value, new_value) VALUES (?1, ?2, NULL)").bind(`model:${id}`, JSON.stringify(old)),
  ]);
  return null;
}
