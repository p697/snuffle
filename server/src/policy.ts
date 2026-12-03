// The rule document (policy): what each plan gets, how often it comes back, and which model each plan and feature use.
// Every publish is a new version in `policies` and applies to everyone at once (PROTOCOL.md, "Quota"). What a call
// costs is not in it: credits follow each model's price and multiplier in `models`, so a margin changes with the next
// call. Messages are for the admin, in Chinese.
import type { ModelRow } from "./store.ts";

export const PLANS = ["free", "trial", "pro", "lifetime"] as const;
export type PlanName = (typeof PLANS)[number];

/** What the app runs: a question, a scheduled question, the morning brief, the weekly review, a watch. */
export const FEATURES = ["ask", "task_ask", "brief", "weekly", "watch"] as const;

/** Credits (积分) per dollar of model or search price: at a multiplier of 1 a credit is $0.001. */
export const POINTS_PER_USD = 1_000;
export const DAY_MS = 86_400_000;

export interface PlanRules {
  /** Credits per cycle. */
  allowance: number;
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

export interface Policy {
  /** Days until an allowance comes back, counted from the account's first use. */
  cycleDays: number;
  plans: Record<PlanName, PlanRules>;
  /** `plan/feature`, or `*\/feature` for every plan without its own. */
  routes: Record<string, Arm[]>;
  /** Credits a pack adds. */
  pack: number;
  /** A run stops gathering at this many credits: its next call has to answer. */
  runMax: number;
  /** Model calls per run; the last may not call tools. */
  callsMax: number;
}

export class PolicyError extends Error {
  constructor(readonly problems: string[]) {
    super(problems.join("；"));
  }
}

const ARM = /^[a-z0-9_-]{1,24}$/;
const isFeature = (name: string) => (FEATURES as readonly string[]).includes(name);

/**
 * Reads a rule document, normalizing the short route form `{ model, effort, searches }` to one arm. With `models`, it
 * also checks every routed model and effort exists; with `promisedMultiple`, that every paid plan gets at least that
 * many times the free plan's allowance (the paywall's promise). Throws PolicyError listing every problem.
 */
export function parsePolicy(input: unknown, options: { models?: Map<string, ModelRow>; promisedMultiple?: number } = {}): Policy {
  const problems: string[] = [];
  const problem = (text: string) => problems.push(text);
  const body = isRecord(input) ? input : (problem("规则要是一个 JSON 对象"), {});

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
      allowance: count(raw.allowance, `${name}.allowance`, problem, 10_000_000),
      dailyRuns: count(raw.dailyRuns, `${name}.dailyRuns`, problem, 10_000, 1),
      tasks: count(raw.tasks, `${name}.tasks`, problem, 100),
      byok: raw.byok === true,
      features: Array.isArray(raw.features) ? [...new Set(raw.features.map(String))] : (problem(`${name}.features 要是列表`), []),
    };
    if (raw.byok !== undefined && typeof raw.byok !== "boolean") problem(`${name}.byok 要是 true 或 false`);
    for (const feature of plan.features) if (!isFeature(feature)) problem(`${name} 用到的功能 ${feature} 不存在，可用：${FEATURES.join("、")}`);
    plans[name] = plan;
  }

  const routes: Record<string, Arm[]> = {};
  const rawRoutes = isRecord(body.routes) ? body.routes : (problem("缺少 routes"), {});
  for (const [key, raw] of Object.entries(rawRoutes)) {
    const [plan, feature, extra] = key.split("/");
    if (extra !== undefined || !(plan === "*" || (PLANS as readonly string[]).includes(plan)) || !isFeature(feature ?? "")) {
      problem(`路由 ${key} 要写成 套餐/功能 或 */功能`);
      continue;
    }
    routes[key] = readArms(raw, key, problem, options.models);
  }
  for (const name of PLANS) {
    for (const feature of plans[name]?.features ?? []) {
      if (!routes[`${name}/${feature}`] && !routes[`*/${feature}`]) problem(`${name} 的 ${feature} 没有路由`);
    }
  }

  if (options.promisedMultiple !== undefined && plans.free) {
    for (const name of ["trial", "pro", "lifetime"] as const) {
      const plan = plans[name];
      if (plan && plan.allowance < plans.free.allowance * options.promisedMultiple) {
        problem(`${name} 每期 ${plan.allowance} 积分，不到免费版的 ${options.promisedMultiple} 倍（付费墙的承诺）`);
      }
    }
  }
  const policy: Policy = {
    cycleDays: count(body.cycleDays, "cycleDays", problem, 366, 1),
    plans,
    routes,
    pack: count(body.pack, "pack", problem, 10_000_000),
    runMax: count(body.runMax, "runMax", problem, 1_000_000, 1),
    callsMax: count(body.callsMax, "callsMax", problem, 10, 1),
  };
  if (problems.length > 0) throw new PolicyError(problems);
  return policy;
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

/** Credits for what a call or search cost: cost × 1,000 × its multiplier, to 0.01. */
export function pointsFor(costUsd: number, multiplier: number): number {
  return Math.round(costUsd * POINTS_PER_USD * multiplier * 100) / 100;
}

// ---------------------------------------------------------------------------------------------------------------
// Comparing versions

/**
 * What a new version takes away from people (tighter) and what it gives (looser), as lines for the admin to read
 * before publishing; either way it applies to everyone at once. Route changes (which model answers) are quality, not
 * quota: the admin's preview shows what they do to credits per run from real usage.
 */
export function compare(old: Policy, next: Policy): { tighter: string[]; looser: string[] } {
  const tighter: string[] = [];
  const looser: string[] = [];
  const more = (label: string, before: number, after: number, higherIsLooser = true) => {
    if (before === after) return;
    ((after > before) === higherIsLooser ? looser : tighter).push(`${label} ${before} → ${after}`);
  };
  more("每期天数", old.cycleDays, next.cycleDays, false);
  for (const name of PLANS) {
    const a = old.plans[name];
    const b = next.plans[name];
    more(`${name} 每期积分`, a.allowance, b.allowance);
    more(`${name} 每天次数`, a.dailyRuns, b.dailyRuns);
    more(`${name} 定时任务`, a.tasks, b.tasks);
    if (a.byok !== b.byok) (b.byok ? looser : tighter).push(`${name} 自带模型联网 ${a.byok ? "有" : "无"} → ${b.byok ? "有" : "无"}`);
    for (const feature of a.features) if (!b.features.includes(feature)) tighter.push(`${name} 去掉 ${feature}`);
    for (const feature of b.features) if (!a.features.includes(feature)) looser.push(`${name} 加上 ${feature}`);
  }
  more("加油包积分", old.pack, next.pack);
  more("每次运行最多积分", old.runMax, next.runMax);
  more("每次运行最多调用", old.callsMax, next.callsMax);
  return { tighter, looser };
}
