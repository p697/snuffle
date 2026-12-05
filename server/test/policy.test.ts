// The rule document: reading it, using it and telling tighter versions from looser ones.
import { describe, expect, it } from "vitest";
import { compare, parsePolicy, pickArm, pointsFor, PolicyError, routeFor } from "../src/policy.ts";
import type { ModelRow } from "../src/store.ts";
import { startingRules } from "./fixtures.ts";

const models = new Map<string, ModelRow>([
  ["gpt-6.1-terra", { id: "gpt-6.1-terra", provider: "openai", input_usd: 1, cached_usd: 0.05, written_usd: 0, output_usd: 5, efforts: "low,medium,high", multiplier: 1.5 }],
  ["gpt-6-luna", { id: "gpt-6-luna", provider: "openai", input_usd: 0.1, cached_usd: 0.01, written_usd: 0, output_usd: 0.5, efforts: "low,medium,high", multiplier: 1.5 }],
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
      rules.plans.free.allowance = -1;
      rules.plans.pro.features.push("export");
      rules.routes["*/ask"][0].model = "gpt-0";
      rules.routes["*/weekly"][0].effort = "max";
      rules.routes["team/ask"] = rules.routes["*/ask"];
      rules.cycleDays = 0;
      rules.callsMax = 0;
    });
    expect(found).toEqual(expect.arrayContaining([
      "缺少套餐 trial",
      "free.allowance 要是 0 到 10000000 之间的整数",
      "pro 用到的功能 export 不存在，可用：ask、task_ask、brief、weekly、watch",
      "路由 */ask 的第 1 组 的模型 gpt-0 不在模型目录里",
      "路由 */weekly 的第 1 组 的模型 gpt-6-luna 没有 max 档",
      "路由 team/ask 要写成 套餐/功能 或 */功能",
      "cycleDays 要是 1 到 366 之间的整数",
      "callsMax 要是 1 到 30 之间的整数",
    ]));
  });

  it("holds paid plans to the paywall's multiple", async () => {
    expect(await problems((rules) => {
      rules.plans.free.allowance = 300;
    })).toEqual([
      "trial 每期 2000 积分，不到免费版的 10 倍（付费墙的承诺）",
      "pro 每期 2000 积分，不到免费版的 10 倍（付费墙的承诺）",
      "lifetime 每期 2000 积分，不到免费版的 10 倍（付费墙的承诺）",
    ]);
    expect(await problems((rules) => {
      rules.plans.pro.allowance = 3000;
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

  it("prices cost at 1,000 credits a dollar times the multiplier", () => {
    expect(pointsFor(0.0038, 1.5)).toBe(5.7);
    expect(pointsFor(0.0038, 0.5)).toBe(1.9);
    expect(pointsFor(0.001, 1)).toBe(1);
    expect(pointsFor(0.00001234, 1.2)).toBe(0.01);
  });
});

describe("comparing versions", () => {
  it("calls a version tighter when it takes anything away, looser when it only gives", async () => {
    const old = parsePolicy(await startingRules());
    const looser = await startingRules();
    looser.plans.pro.allowance = 3000;
    looser.pack = 1500;
    looser.routes["*/ask"][0].model = "gpt-6-luna";
    expect(compare(old, parsePolicy(looser))).toEqual({
      tighter: [],
      looser: ["pro 每期积分 2000 → 3000", "加油包积分 1000 → 1500"],
    });

    const tighter = await startingRules();
    tighter.plans.free.features = ["ask"];
    tighter.cycleDays = 31;
    tighter.runMax = 40;
    tighter.plans.free.tasks = 2;
    expect(compare(old, parsePolicy(tighter))).toEqual({
      tighter: ["每期天数 30 → 31", "free 去掉 brief", "每次运行最多积分 200 → 40"],
      looser: ["free 定时任务 1 → 2"],
    });
  });
});
