// The rule document: reading it, using it and telling tighter versions from looser ones.
import { describe, expect, it } from "vitest";
import { compare, parsePolicy, pickArm, pointsFor, PolicyError, routeFor, WEEK_MS, weekOf } from "../src/policy.ts";
import type { ModelRow } from "../src/store.ts";
import { startingRules } from "./fixtures.ts";

const models = new Map<string, ModelRow>([
  ["gpt-6.1-terra", { id: "gpt-6.1-terra", provider: "openai", input_usd: 1, cached_usd: 0.05, written_usd: 0, output_usd: 5, efforts: "low,medium,high" }],
  ["gpt-6-luna", { id: "gpt-6-luna", provider: "openai", input_usd: 0.1, cached_usd: 0.01, written_usd: 0, output_usd: 0.5, efforts: "low,medium,high" }],
]);

/** The problems parsePolicy finds in the starting rules changed by `edit`. */
async function problems(edit: (rules: any) => void): Promise<string[]> {
  const rules = await startingRules();
  edit(rules);
  try {
    parsePolicy(rules, { models, promisedMultiple: 10 });
    return [];
  } catch (error) {
    if (error instanceof PolicyError) return error.problems;
    throw error;
  }
}

describe("reading rules", () => {
  it("accepts the starting rules and the short route form", async () => {
    expect(await problems(() => {})).toEqual([]);
    const rules = await startingRules();
    rules.routes["pro/ask"] = { model: "gpt-6-luna", effort: "medium", searches: 3 };
    rules.routes["free/brief"] = { arms: [{ name: "a", weight: 3 }, { name: "b", weight: 1, model: "gpt-6-luna", effort: "low" }] };
    const policy = parsePolicy(rules, { models });
    expect(policy.routes["pro/ask"]).toEqual([{ name: "default", weight: 1, model: "gpt-6-luna", effort: "medium", searches: 3 }]);
    expect(policy.routes["free/brief"][0]).toEqual({ name: "a", weight: 3, model: null, effort: null, searches: 0 });
  });

  it("lists every problem in one go", async () => {
    const found = await problems((rules) => {
      delete rules.plans.trial;
      rules.plans.free.weekly = -1;
      rules.plans.pro.features.push("export");
      rules.routes["*/ask"][0].model = "gpt-0";
      rules.routes["*/weekly"][0].effort = "max";
      rules.routes["team/ask"] = rules.routes["*/ask"];
      rules.prices.features.brief = 0.5;
      rules.prices.callsMax = 0;
    });
    expect(found).toEqual(expect.arrayContaining([
      "缺少套餐 trial",
      "free.weekly 要是 0 到 10000000 之间的整数",
      "pro 用到的功能 export 在 prices.features 里没有倍率",
      "路由 */ask 的第 1 组 的模型 gpt-0 不在模型目录里",
      "路由 */weekly 的第 1 组 的模型 gpt-6-luna 没有 max 档",
      "路由 team/ask 要写成 套餐/功能 或 */功能，功能要在 prices.features 里",
      "功能 brief 的倍率低于 ask，改过的 App 能借它少扣",
      "prices.callsMax 要是 1 到 10 之间的整数",
    ]));
  });

  it("holds paid plans to the paywall's multiple", async () => {
    expect(await problems((rules) => {
      rules.plans.free.weekly = 200;
    })).toEqual([
      "trial 每周 1500 点，不到免费版的 10 倍（付费墙的承诺）",
      "pro 每周 1500 点，不到免费版的 10 倍（付费墙的承诺）",
      "lifetime 每周 1500 点，不到免费版的 10 倍（付费墙的承诺）",
    ]);
    expect(await problems((rules) => {
      rules.plans.pro.weekly = 3000;
    })).toEqual([]);
  });

  it("needs a route for every feature a plan has", async () => {
    expect(await problems((rules) => {
      delete rules.routes["*/watch"];
    })).toEqual(["trial 的 watch 没有路由", "pro 的 watch 没有路由", "lifetime 的 watch 没有路由"]);
  });
});

describe("using rules", () => {
  it("routes a plan's own route before the shared one, and nothing the plan lacks", async () => {
    const rules = await startingRules();
    rules.routes["pro/ask"] = { model: "gpt-6-luna", effort: "low" };
    const policy = parsePolicy(rules);
    expect(routeFor(policy, "pro", "ask", "w")).toMatchObject({ key: "pro/ask", arm: { model: "gpt-6-luna" } });
    expect(routeFor(policy, "free", "ask", "w")).toMatchObject({ key: "*/ask", arm: { model: "gpt-6.1-terra" } });
    expect(routeFor(policy, "free", "task_ask", "w")).toBeNull();
  });

  it("splits arms by weight, the same way every time", () => {
    const arms = [
      { name: "a", weight: 3, model: null, effort: null, searches: 0 },
      { name: "b", weight: 1, model: null, effort: null, searches: 0 },
    ];
    const picks = Array.from({ length: 4000 }, (_, index) => pickArm(arms, `wallet-${index}|*/brief`).name);
    const share = picks.filter((name) => name === "a").length / picks.length;
    expect(share).toBeGreaterThan(0.7);
    expect(share).toBeLessThan(0.8);
    expect(pickArm(arms, "wallet-7|*/brief")).toBe(pickArm(arms, "wallet-7|*/brief"));
  });

  it("prices cost with the model's and the feature's multipliers", async () => {
    const rules = await startingRules();
    rules.prices.models["gpt-6.1-terra"] = 0.5;
    const policy = parsePolicy(rules);
    expect(pointsFor(0.0038, policy, "gpt-6.1-terra", "ask")).toBe(19);
    expect(pointsFor(0.0038, policy, "gpt-6.1-terra", "task_ask")).toBe(28.5);
    expect(pointsFor(0.00001234, policy, "gpt-6-luna", "ask")).toBe(0.12);
  });

  it("finds the week in 7-day steps from the anchor", () => {
    const anchor = Date.parse("2026-11-01T09:30:00Z");
    expect(weekOf(anchor, anchor)).toEqual({ startMs: anchor, endMs: anchor + WEEK_MS });
    expect(weekOf(anchor, anchor + 3 * WEEK_MS + 5)).toEqual({ startMs: anchor + 3 * WEEK_MS, endMs: anchor + 4 * WEEK_MS });
  });
});

describe("comparing versions", () => {
  it("calls a version tighter when it takes anything away, looser when it only gives", async () => {
    const old = parsePolicy(await startingRules());
    const looser = await startingRules();
    looser.plans.pro.weekly = 2000;
    looser.prices.models["gpt-6.1-terra"] = 0.5;
    looser.routes["*/ask"][0].model = "gpt-6-luna";
    expect(compare(old, parsePolicy(looser))).toEqual({
      tighter: [],
      looser: ["pro 每周点数 1500 → 2000", "模型 gpt-6.1-terra 倍率 1 → 0.5"],
    });

    const tighter = await startingRules();
    tighter.plans.free.features = ["ask"];
    tighter.prices.search = 20;
    tighter.prices.runMax = 300;
    tighter.prices.runFee.brief = 0;
    expect(compare(old, parsePolicy(tighter))).toEqual({
      tighter: ["free 去掉 brief", "联网每次 15 → 20", "每次运行最多点数 400 → 300"],
      looser: ["brief 运行费 5 → 0"],
    });
  });
});
