import { DAY_MS, FEATURES, parsePolicy, PLANS, type Policy } from "../src/policy.ts";
import { utcDay } from "../src/store.ts";
import { catalogue, priceCells, rateLabel, type CatalogModel } from "./catalog.ts";
import { count, html, money, page, percent, table } from "./html.ts";

const scenes: Record<(typeof FEATURES)[number], string> = {
  ask: "官方聊天", task_ask: "定时提问", brief: "早报", weekly: "周报", watch: "监控",
};
const plans = { free: "免费", trial: "试用", pro: "Pro", lifetime: "买断" };
const names: Record<string, string> = {
  "claude-sonnet-5-6": "Claude Sonnet 5.6",
  "claude-sonnet-5-5": "Claude Sonnet 5.5", "claude-haiku-5-5": "Claude Haiku 5.5",
  "gpt-6-luna": "GPT-6 Luna", "gpt-6.1-terra": "GPT-6.1 Terra", "gpt-6.2-sol": "GPT-6.2 Sol",
};
const nameOf = (id: string) => Object.hasOwn(names, id) ? names[id] : id;

function assignment(policy: Policy, key: string) {
  const [plan, feature] = key.split("/");
  const eligible = PLANS.filter(p => policy.plans[p].features.includes(feature)
    && (p === plan || (plan === "*" && !policy.routes[`${p}/${feature}`])));
  return {
    title: scenes[feature as keyof typeof scenes],
    scope: eligible.length === PLANS.length ? "全部套餐" : eligible.map(p => plans[p]).join("、") || "无适用套餐",
  };
}

interface Version { version: number; body: string }
const latest = "SELECT version, body FROM policies ORDER BY version DESC LIMIT 1";

export async function modelPage(db: D1Database, url: URL, now: Date) {
  const [versions, catalog, drafts] = await db.batch([
    db.prepare(latest), db.prepare("SELECT * FROM models ORDER BY provider, id"),
    db.prepare("SELECT 1 FROM policy_draft WHERE id = 1"),
  ]);
  const version = versions.results[0] as unknown as Version;
  const policy = parsePolicy(JSON.parse(version.body));
  const models = catalog.results as unknown as CatalogModel[];
  const hasDraft = drafts.results.length > 0;
  const editing = url.searchParams.get("route");
  if (editing !== null) {
    const arm = Object.hasOwn(policy.routes, editing) ? policy.routes[editing].find(a => a.name === url.searchParams.get("arm")) : undefined;
    if (!arm?.model) return page("未找到模型分组", html`<a href="/models">返回模型</a>`, "/models", 404);
    const scene = assignment(policy, editing);
    return page(`更换${scene.title}模型`, html`<section class="editor">
      <p class="muted">${scene.scope} · ${policy.routes[editing].length > 1 ? `分组 ${arm.name} · ` : ""}现行规则 v${version.version}</p>
      <h2>当前模型</h2><strong class="model-name">${nameOf(arm.model)}</strong> <span class="status">${arm.effort}</span>
      ${hasDraft ? draftNotice : html`<form method="post" action="/models/switch">
        <input type="hidden" name="route" value="${editing}"><input type="hidden" name="arm" value="${arm.name}">
        <input type="hidden" name="version" value="${version.version}">
        <label>新模型与推理档位<select name="target" required><option value="" selected disabled>请选择模型与档位</option>
          ${models.map(m => html`<optgroup label="${nameOf(m.id)}">${m.efforts.split(",").filter(e => m.id !== arm.model || e !== arm.effort)
            .map(e => html`<option value="${m.id}/${e}">${nameOf(m.id)} · ${e}</option>`)}</optgroup>`)}</select></label>
        <p class="muted">发布后，此分组的新提问和已有对话中的追问都使用所选模型。正在回答的问题会继续用原模型答完。</p>
        <div class="editor-actions"><button>发布模型变更</button><a href="/models">取消</a></div>
      </form>`}</section>
      <h2>比较单价</h2><p class="muted">美元 / 百万 token</p>
      ${table(["模型", "输入", "缓存读", "缓存写", "输出"], models.map(m => [html`${nameOf(m.id)}`, ...priceCells(m)]))}`, "/models");
  }

  const since = utcDay(new Date(now.getTime() - 6 * DAY_MS));
  // calls_started bounds the scan to the seven displayed UTC days, including calls from retired routes.
  const usage = await db.prepare(`SELECT model, count(*) AS calls, count(DISTINCT run_id) AS runs, sum(cost_usd) AS cost
    FROM calls WHERE started_at BETWEEN ?1 AND ?2 AND kind = 'model' AND outcome <> 'running'
    GROUP BY model ORDER BY cost DESC`).bind(`${since}T00:00:00.000Z`, now.toISOString())
    .all<{ model: string; calls: number; runs: number; cost: number }>();
  const byId = new Map(models.map(m => [m.id, m]));
  const routed = new Set(Object.values(policy.routes).flatMap(arms => arms.flatMap(a => a.model ? [a.model] : [])));
  const routeCards = (features: readonly string[]) => features.flatMap(feature => Object.entries(policy.routes).filter(([key]) => key.endsWith(`/${feature}`))
    .map(([key, arms]) => {
      const scene = assignment(policy, key);
      const total = arms.reduce((sum, arm) => sum + arm.weight, 0);
      return html`<article class="route-card"><header><h3>${scene.title}</h3><small>${scene.scope}</small></header>
        ${arms.map(arm => {
          const rate = arm.model && byId.get(arm.model);
          return html`<div class="route-arm"><div><strong class="model-name">${arm.model ? nameOf(arm.model) : "仅用规则"}</strong>
            <small>${[arm.effort, arms.length > 1 ? `${arm.name} 组 · ${percent(arm.weight, total)} 账户` : null].filter(Boolean).join(" · ")}</small></div>
            ${arm.model ? html`<a class="action" aria-label="更换${scene.title}模型 · ${scene.scope} · ${arm.name}" href="/models?${new URLSearchParams({ route: key, arm: arm.name })}">更换模型</a>` : ""}</div>
            ${rate ? html`<small class="route-price">每百万 token · 输入 ${rateLabel(rate.input_usd)} / 输出 ${rateLabel(rate.output_usd)}</small>` : ""}`;
        })}</article>`;
    }));
  const chat = routeCards(["ask", "task_ask"]);
  const scheduled = routeCards(FEATURES.filter(f => f !== "ask" && f !== "task_ask"));
  // Include configured models with no calls and recently billed models that are no longer routed.
  const costs = new Map(usage.results.map(r => [r.model, r]));
  const costRows = [...new Set([...routed, ...costs.keys()])].map(id => {
    const row = costs.get(id);
    return [html`<b>${nameOf(id)}</b>${routed.has(id) ? "" : html`<br><small class="muted">历史用量</small>`}`, html`${money(row?.cost)}`, html`${count(row?.calls)}`,
      html`${row?.runs ? money(row.cost / row.runs) : "–"}`];
  });
  const error = url.searchParams.get("error");
  const saved = url.searchParams.get("saved");
  return page("模型", html`${error ? html`<p class="note" role="alert">${error}</p>` : saved ? html`<p class="notice" role="status">${saved}</p>` : ""}
    <div class="section-heading first"><h2>聊天模型</h2><a class="muted" href="/rules">现行规则 v${version.version}</a></div>
    <div class="route-grid">${chat}</div>
    <p class="muted">自带密钥的聊天使用用户在 iPhone 上选择的模型。</p>
    <h2 id="cost">模型成本</h2>
    <div class="cost-strip"><div><small>近 7 天已记账 · 全部环境</small><strong>${money(usage.results.reduce((sum, r) => sum + r.cost, 0))}</strong></div>
      <p>${since} — ${utcDay(now)} UTC<br>仅计模型调用，含估算用量，排除联网费用。</p></div>
    ${table(["模型", "已记账", "调用次数", "平均每次运行"], costRows, "暂无模型调用")}
    <h2>其他场景</h2><div class="route-grid">${scheduled}</div>
    <p class="muted">以上为服务端规则。当前 iPhone 在本机生成早报，周报和监控尚无独立的模型调用入口。</p>
    ${catalogue(models, routed)}`, "/models");
}

const draftNotice = html`<p class="note">有一份未发布的规则草稿。请先到<a href="/rules#draft">规则</a>处理草稿，再切换模型。</p>`;

/** A model-only publish creates a normal policy version without changing open cycles or overwriting a rules draft. */
export async function switchModel(db: D1Database, form: FormData, now: Date) {
  const current = (await db.prepare(latest).first<Version>())!;
  if (String(current.version) !== form.get("version")) return "现行规则已更新，请重新选择模型";
  const key = String(form.get("route"));
  const policy = parsePolicy(JSON.parse(current.body));
  const arm = Object.hasOwn(policy.routes, key) && policy.routes[key].find(a => a.name === form.get("arm"));
  if (!arm || !arm.model) return "没有这个模型分组";
  const [model, effort, extra] = String(form.get("target")).split("/");
  if (!model || !effort || !/^[a-z]+$/.test(effort) || extra !== undefined) return "请选择有效的模型和档位";
  if (model === arm.model && effort === arm.effort) return "已经在使用这个模型和档位";
  const next = current.version + 1;
  const note = `${key} (${arm.name}): ${arm.model} / ${arm.effort} → ${model} / ${effort}`;
  arm.model = model;
  arm.effort = effort;
  // Validate the catalogue, draft and version at the moment of the write. changes() guards its audit entry
  // inside the same D1 transaction. The existing policy and every other field of this arm are preserved.
  const [inserted] = await db.batch([
    db.prepare(`INSERT INTO policies (version, body, published_at, note)
      SELECT ?1, ?2, ?3, ?4 WHERE (SELECT max(version) FROM policies) = ?5 AND NOT EXISTS (SELECT 1 FROM policy_draft)
        AND EXISTS (SELECT 1 FROM models WHERE id = ?6 AND instr(',' || efforts || ',', ',' || ?7 || ',') > 0)`)
      .bind(next, JSON.stringify(policy), now.toISOString(), note, current.version, model, effort),
    db.prepare(`INSERT INTO admin_changes (kind, key, old_value, new_value, note)
      SELECT 'policy', ?1, ?2, ?3, ?4 WHERE changes() = 1`).bind(`v${next}`, current.version, next, note),
  ]);
  return inserted.meta.changes ? null : "未发布。请检查规则草稿、现行版本和模型支持的档位后重试";
}
