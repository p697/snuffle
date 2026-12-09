import type { ModelRow } from "../src/store.ts";
import { html, money, seconds, table } from "./html.ts";

export interface CatalogModel extends ModelRow {
  eval_score: number | null;
  eval_usd: number | null;
  eval_ms: number | null;
  eval_at: string | null;
}

// Keep small configured rates visible without padding whole-dollar prices with zeros.
const usdRate = new Intl.NumberFormat("en-US", { style: "currency", currency: "USD", maximumFractionDigits: 10 });
export const rateLabel = (rate: number) => usdRate.format(rate);

export function priceCells(model: ModelRow) {
  return [model.input_usd, model.cached_usd, model.written_usd, model.output_usd].map(rate => html`${rateLabel(rate)}`);
}

export function catalogue(models: CatalogModel[], routed: Set<string>) {
  const rows = models.map(model => [
    html`<b>${model.id}</b><br><small class="muted">${model.provider} · ${model.efforts}</small>`,
    ...priceCells(model),
    html`<form class="inline" method="post" action="/models/multiplier"><input type="hidden" name="id" value="${model.id}">
      <input aria-label="${model.id} 积分倍率" name="multiplier" type="number" step="any" min="0.01" max="10" value="${model.multiplier}" required><button>保存</button></form>`,
    html`${model.eval_score ?? "–"} · ${model.eval_usd === null ? "–" : money(model.eval_usd)} · ${seconds(model.eval_ms)}
      <small class="muted">${model.eval_at ?? ""}</small>`,
    routed.has(model.id) ? html`已配置` : html`<form method="post" action="/models/delete"><input type="hidden" name="id" value="${model.id}"><button class="link">删除</button></form>`,
  ]);
  return html`<h2 id="catalogue">模型目录</h2>
    <p class="muted">单价为每百万 token 的美元成本。积分按成本 × 1,000 × 倍率计算，倍率小于 1 时由 Snuffle 补贴。</p>
    <p class="muted">保存后，新倍率从该模型的下一次调用起生效，包括正在回答的问题中的后续调用。</p>
    ${table(["模型", "输入", "缓存读", "缓存写", "输出", "积分倍率", "测评分数 · 每题成本 · 耗时", ""], rows)}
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
    <p class="muted">价格用来记账、算积分和池子上限；填错会让用户的额度和上限一起失准。新模型的倍率先是 1.5。规则还在用的模型不能删。</p></details>`;
}
