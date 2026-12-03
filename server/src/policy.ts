// The rule document (policy): what each plan gets, which model each plan and feature use, and what things cost in
// points. Every publish is a new version in `policies`; each wallet's week keeps the version it opened with, so a
// tighter rule reaches people at their next week (PROTOCOL.md, "Quota"). Messages are for the admin, in Chinese.
import type { ModelRow } from "./store.ts";

export const PLANS = ["free", "trial", "pro", "lifetime"] as const;
export type PlanName = (typeof PLANS)[number];

/** At multipliers of 1 a point is $0.0001, so points stay close to what things really cost. */
export const POINTS_PER_USD = 10_000;
export const WEEK_MS = 7 * 86_400_000;

export interface PlanRules {
  /** Points per week. */
  weekly: number;
  /** Runs an account may start per UTC day, whatever becomes of them. */
  dailyRuns: number;
  /** Scheduled tasks the plan may keep. */
  tasks: number;
  /** Web search for questions asked with the person's own model key. */
  byok: boolean;
  features: string[];
}

/** Where a run of a plan and feature goes. Arms split accounts for experiments; an arm without a model calls none. */
export interface Arm {
  name: string;
  weight: number;
  model: string | null;
  effort: string | null;
  /** Official web searches per run. */
  searches: number;
}

export interface Prices {
  /** Multiplier per model id. */
  models: Record<string, number>;
  /** Multiplier per feature; `ask` is the lowest, so a run labelled as another feature never costs less. */
  features: Record<string, number>;
  /** Points per web search, whichever provider answers. */
  search: number;
  /** Points per run of a scheduled feature, booked when the alarm sends it. */
  runFee: Record<string, number>;
  /** Points a question pack adds. */
  pack: number;
  /** A run stops gathering at this many points: its next call has to answer. */
  runMax: number;
  /** Model calls per run; the last may not call tools. */
  callsMax: number;
}

export interface Policy {
  plans: Record<PlanName, PlanRules>;
  /** `plan/feature`, or `*\/feature` for every plan without its own. */
  routes: Record<string, Arm[]>;
  prices: Prices;
}

export class PolicyError extends Error {
  constructor(readonly problems: string[]) {
    super(problems.join("；"));
  }
}

const NAME = /^[a-z][a-z0-9_]{0,23}$/;
const ARM = /^[a-z0-9_-]{1,24}$/;

/**
 * Reads a rule document, normalizing the short route form `{ model, effort, searches }` to one arm. With `models`, it
 * also checks every routed model and effort exists; with `promisedMultiple`, that every paid plan gets at least that
 * many times the free plan's week (the paywall's promise). Throws PolicyError listing every problem.
 */
export function parsePolicy(input: unknown, options: { models?: Map<string, ModelRow>; promisedMultiple?: number } = {}): Policy {
  const problems: string[] = [];
  const problem = (text: string) => problems.push(text);
  const body = isRecord(input) ? input : (problem("规则要是一个 JSON 对象"), {});
  const prices = readPrices(body.prices, problem);
  const features = new Set(Object.keys(prices.features));

  const plans = {} as Record<PlanName, PlanRules>;
  const rawPlans = isRecord(body.plans) ? body.plans : (problem("缺少 plans"), {});
  for (const name of Object.keys(rawPlans)) {
    if (!(PLANS as readonly string[]).includes(name)) problem(`plans 里没有 ${name} 这个套餐`);
  }
  for (const name of PLANS) {
    const raw = rawPlans[name];
    if (!isRecord(raw)) {
      problem(`缺少套餐 ${name}`);
      continue;
    }
    const plan: PlanRules = {
      weekly: count(raw.weekly, `${name}.weekly`, problem, 10_000_000),
      dailyRuns: count(raw.dailyRuns, `${name}.dailyRuns`, problem, 10_000, 1),
      tasks: count(raw.tasks, `${name}.tasks`, problem, 100),
      byok: raw.byok === true,
      features: Array.isArray(raw.features) ? [...new Set(raw.features.map(String))] : (problem(`${name}.features 要是列表`), []),
    };
    if (raw.byok !== undefined && typeof raw.byok !== "boolean") problem(`${name}.byok 要是 true 或 false`);
    for (const feature of plan.features) if (!features.has(feature)) problem(`${name} 用到的功能 ${feature} 在 prices.features 里没有倍率`);
    plans[name] = plan;
  }

  const routes: Record<string, Arm[]> = {};
  const rawRoutes = isRecord(body.routes) ? body.routes : (problem("缺少 routes"), {});
  for (const [key, raw] of Object.entries(rawRoutes)) {
    const [plan, feature, extra] = key.split("/");
    if (extra !== undefined || !(plan === "*" || (PLANS as readonly string[]).includes(plan)) || !features.has(feature ?? "")) {
      problem(`路由 ${key} 要写成 套餐/功能 或 */功能，功能要在 prices.features 里`);
      continue;
    }
    routes[key] = readArms(raw, key, problem, options.models);
  }
  for (const name of PLANS) {
    for (const feature of plans[name]?.features ?? []) {
      if (!routes[`${name}/${feature}`] && !routes[`*/${feature}`]) problem(`${name} 的 ${feature} 没有路由`);
    }
  }
  for (const arms of Object.values(routes)) {
    for (const arm of arms) {
      if (arm.model && !(arm.model in prices.models)) problem(`模型 ${arm.model} 在 prices.models 里没有倍率`);
    }
  }

  if (options.promisedMultiple !== undefined && plans.free) {
    for (const name of ["trial", "pro", "lifetime"] as const) {
      const plan = plans[name];
      if (plan && plan.weekly < plans.free.weekly * options.promisedMultiple) {
        problem(`${name} 每周 ${plan.weekly} 点，不到免费版的 ${options.promisedMultiple} 倍（付费墙的承诺）`);
      }
    }
  }
  if (problems.length > 0) throw new PolicyError(problems);
  return { plans, routes, prices };
}

function readPrices(raw: unknown, problem: (text: string) => void): Prices {
  if (!isRecord(raw)) {
    problem("缺少 prices");
    return { models: {}, features: {}, search: 0, runFee: {}, pack: 0, runMax: 1, callsMax: 1 };
  }
  const multipliers = (value: unknown, field: string, names: RegExp) => {
    const out: Record<string, number> = {};
    if (!isRecord(value)) {
      problem(`prices.${field} 要是对象`);
      return out;
    }
    for (const [name, multiplier] of Object.entries(value)) {
      if (!names.test(name)) problem(`prices.${field} 里的 ${name} 名字不对`);
      if (typeof multiplier !== "number" || !(multiplier > 0) || multiplier > 100) problem(`prices.${field}.${name} 要是 0 到 100 之间的正数`);
      else out[name] = multiplier;
    }
    return out;
  };
  const features = multipliers(raw.features, "features", NAME);
  if (!("ask" in features)) problem("prices.features 里要有 ask");
  for (const [feature, multiplier] of Object.entries(features)) {
    if (multiplier < (features.ask ?? 0)) problem(`功能 ${feature} 的倍率低于 ask，改过的 App 能借它少扣`);
  }
  const runFee: Record<string, number> = {};
  if (raw.runFee !== undefined && !isRecord(raw.runFee)) problem("prices.runFee 要是对象");
  for (const [feature, fee] of Object.entries(isRecord(raw.runFee) ? raw.runFee : {})) {
    if (!(feature in features)) problem(`prices.runFee 里的 ${feature} 不是功能`);
    runFee[feature] = count(fee, `prices.runFee.${feature}`, problem, 10_000);
  }
  return {
    models: multipliers(raw.models, "models", /^[A-Za-z0-9._:-]{1,100}$/),
    features,
    search: count(raw.search, "prices.search", problem, 10_000),
    runFee,
    pack: count(raw.pack, "prices.pack", problem, 1_000_000),
    runMax: count(raw.runMax, "prices.runMax", problem, 1_000_000, 1),
    callsMax: count(raw.callsMax, "prices.callsMax", problem, 10, 1),
  };
}

function readArms(raw: unknown, key: string, problem: (text: string) => void, models?: Map<string, ModelRow>): Arm[] {
  // Stored rules list the arms; the admin may also write `{ arms: [...] }` or one target `{ model, effort, searches }`.
  const list = Array.isArray(raw) ? raw : isRecord(raw) && Array.isArray(raw.arms) ? raw.arms : [isRecord(raw) ? { name: "default", weight: 1, ...raw } : raw];
  const arms: Arm[] = [];
  for (const [index, item] of list.entries()) {
    const where = `路由 ${key} 的第 ${index + 1} 组`;
    if (!isRecord(item)) {
      problem(`${where} 要是对象`);
      continue;
    }
    const name = typeof item.name === "string" && ARM.test(item.name) ? item.name : (problem(`${where} 的 name 要是小写字母、数字、- 或 _`), "");
    const model = item.model == null ? null : String(item.model);
    const effort = item.effort == null ? null : String(item.effort);
    if (model === null && effort !== null) problem(`${where} 没有模型，就不要写档位`);
    if (model !== null && effort === null) problem(`${where} 要写推理档位 effort`);
    if (model !== null && models) {
      const row = models.get(model);
      if (!row) problem(`${where} 的模型 ${model} 不在模型目录里`);
      else if (effort !== null && !row.efforts.split(",").includes(effort)) problem(`${where} 的模型 ${model} 没有 ${effort} 档`);
    }
    arms.push({
      name,
      weight: count(item.weight ?? 1, `${where} 的 weight`, problem, 10_000, 1),
      model,
      effort,
      searches: model === null ? 0 : count(item.searches ?? 0, `${where} 的 searches`, problem, 5),
    });
  }
  if (arms.length === 0) problem(`路由 ${key} 至少要有一组`);
  if (new Set(arms.map((arm) => arm.name)).size !== arms.length) problem(`路由 ${key} 的组名重复了`);
  return arms;
}

function count(value: unknown, field: string, problem: (text: string) => void, max: number, min = 0): number {
  if (typeof value !== "number" || !Number.isInteger(value) || value < min || value > max) {
    problem(`${field} 要是 ${min} 到 ${max} 之间的整数`);
    return min;
  }
  return value;
}

const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

// ---------------------------------------------------------------------------------------------------------------
// Using a policy

export interface Route {
  /** The key that matched: `pro/ask` or `*\/ask`. */
  key: string;
  arm: Arm;
}

/** The route of a plan's feature for a wallet, or null when the plan does not have the feature. */
export function routeFor(policy: Policy, plan: PlanName, feature: string, walletId: string): Route | null {
  if (!policy.plans[plan].features.includes(feature)) return null;
  const key = policy.routes[`${plan}/${feature}`] ? `${plan}/${feature}` : `*/${feature}`;
  const arms = policy.routes[key];
  if (!arms) return null;
  return { key, arm: pickArm(arms, `${walletId}|${key}`) };
}

/** A stable choice by weight: the same wallet lands in the same arm for as long as the arms stay the same. */
export function pickArm(arms: Arm[], seed: string): Arm {
  const total = arms.reduce((sum, arm) => sum + arm.weight, 0);
  let point = fnv1a(seed) % total;
  for (const arm of arms) {
    if (point < arm.weight) return arm;
    point -= arm.weight;
  }
  return arms[arms.length - 1];
}

function fnv1a(text: string): number {
  let hash = 0x811c9dc5;
  for (const byte of new TextEncoder().encode(text)) {
    hash ^= byte;
    hash = Math.imul(hash, 0x01000193) >>> 0;
  }
  return hash;
}

/** Points for what a model call cost: cost × 10,000 × the model's and the feature's multipliers, to 0.01. */
export function pointsFor(costUsd: number, policy: Policy, model: string, feature: string): number {
  const multiplier = (policy.prices.models[model] ?? 1) * (policy.prices.features[feature] ?? 1);
  return Math.round(costUsd * POINTS_PER_USD * multiplier * 100) / 100;
}

/** The week of a wallet that `nowMs` falls in: 7-day steps from the wallet's first use. */
export function weekOf(anchorMs: number, nowMs: number): { startMs: number; endMs: number } {
  const startMs = anchorMs + Math.floor((nowMs - anchorMs) / WEEK_MS) * WEEK_MS;
  return { startMs, endMs: startMs + WEEK_MS };
}

// ---------------------------------------------------------------------------------------------------------------
// Comparing versions

/**
 * What a new version takes away from people (tighter) and what it gives (looser), as lines for the admin. Without
 * anything tighter it may apply to everyone at once; otherwise each wallet moves to it at its next week, unless the
 * admin publishes it as an emergency. Route changes (which model answers) are quality, not quota: the admin's preview
 * shows what they do to points per run from real usage.
 */
export function compare(old: Policy, next: Policy): { tighter: string[]; looser: string[] } {
  const tighter: string[] = [];
  const looser: string[] = [];
  const more = (label: string, before: number, after: number, higherIsLooser = true) => {
    if (before === after) return;
    ((after > before) === higherIsLooser ? looser : tighter).push(`${label} ${before} → ${after}`);
  };
  for (const name of PLANS) {
    const a = old.plans[name];
    const b = next.plans[name];
    more(`${name} 每周点数`, a.weekly, b.weekly);
    more(`${name} 每天次数`, a.dailyRuns, b.dailyRuns);
    more(`${name} 定时任务`, a.tasks, b.tasks);
    if (a.byok !== b.byok) (b.byok ? looser : tighter).push(`${name} 自带模型联网 ${a.byok ? "有" : "无"} → ${b.byok ? "有" : "无"}`);
    for (const feature of a.features) if (!b.features.includes(feature)) tighter.push(`${name} 去掉 ${feature}`);
    for (const feature of b.features) if (!a.features.includes(feature)) looser.push(`${name} 加上 ${feature}`);
  }
  const p = old.prices;
  const q = next.prices;
  for (const model of new Set([...Object.keys(p.models), ...Object.keys(q.models)])) {
    if (p.models[model] !== undefined && q.models[model] !== undefined) more(`模型 ${model} 倍率`, p.models[model], q.models[model], false);
  }
  for (const feature of new Set([...Object.keys(p.features), ...Object.keys(q.features)])) {
    if (p.features[feature] !== undefined && q.features[feature] !== undefined) {
      more(`功能 ${feature} 倍率`, p.features[feature], q.features[feature], false);
    }
  }
  for (const feature of new Set([...Object.keys(p.runFee), ...Object.keys(q.runFee)])) {
    more(`${feature} 运行费`, p.runFee[feature] ?? 0, q.runFee[feature] ?? 0, false);
  }
  more("联网每次", p.search, q.search, false);
  more("加油包点数", p.pack, q.pack);
  more("每次运行最多点数", p.runMax, q.runMax);
  more("每次运行最多调用", p.callsMax, q.callsMax);
  return { tighter, looser };
}
