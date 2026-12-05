// The account the app shows: whole credits of the cycle, the packs held and when the cycle comes back.
import { describe, expect, it } from "vitest";
import { accountOf, reportingEnvironment, type Asker, type Wallet } from "../src/account.ts";
import { parsePolicy } from "../src/policy.ts";
import type { Config, WalletState } from "../src/store.ts";
import { BASE_VERSION, startingRules } from "./fixtures.ts";

const policy = parsePolicy(await startingRules());
const config = {
  paused: "", pool_free_usd: 5, pool_paid_usd: 20, promised_multiple: 10, search_provider: "parallel", search_usd_parallel: 0.001,
  search_usd_brave: 0.005, search_multiplier: 1, byok_daily_searches: 30, feedback_daily: 20, test_packs_per_month: 0, min_build: 1,
  version: BASE_VERSION, policy,
  models: new Map([["gpt-6.1-terra", { id: "gpt-6.1-terra", provider: "openai", input_usd: 1, cached_usd: 0.05, written_usd: 0, output_usd: 5, efforts: "low", multiplier: 1.5 }]]),
} as Config;
const free: Asker = { environment: "Production", accountId: "a", plan: "free", transaction: null };

function wallet(state: Partial<WalletState>, limit = 200): Wallet {
  return {
    state: {
      environment: "Production", walletId: "a", periodId: 1, endMs: Date.parse("2026-12-07T01:30:00.250Z"), plan: "free", limit, used: 0, bonus: 0,
      today: 0, allowanceOverride: null, blocked: false, testPacks: 0, run: null, ...state,
    },
    policy,
    limit,
    changed: false,
  };
}

describe("account", () => {
  it("shows the credits left, today, the packs and the reset as whole credits and a time", () => {
    expect(accountOf(free, wallet({ used: 37.5, today: 14.6, bonus: 12.9 }), config)).toMatchObject({
      credits: { left: 162, allowance: 200, today: 15, bonus: 12, pack: 1000 },
      resetsAt: "2026-12-07T01:30:00Z",
      cycleDays: 30,
      state: "ok",
      proMultiple: 10,
      freeAllowance: 200,
      proAllowance: 2000,
      testPacks: null,
    });
  });

  it("is low under a fifth of the allowance, packs included, and out with nothing left", () => {
    expect(accountOf(free, wallet({ used: 170 }), config).state).toBe("low");
    expect(accountOf(free, wallet({ used: 170, bonus: 20 }), config).state).toBe("ok");
    expect(accountOf(free, wallet({ used: 210 }), config)).toMatchObject({ credits: { left: 0 }, state: "out" });
    expect(accountOf(free, wallet({ used: 210, bonus: 1 }), config).state).toBe("low");
    expect(accountOf(free, wallet({ used: 210, bonus: -1000 }), config)).toMatchObject({ credits: { bonus: 0 }, state: "out" });
  });

  it("names how each feature reaches the model, or that it runs without one", () => {
    const account = accountOf({ ...free, plan: "pro" }, wallet({}, 2000), config);
    expect(account.features.ask).toEqual({ protocol: "responses", arm: "default", searches: 2 });
    expect(account.features.watch).toEqual({ protocol: null, arm: "rules", searches: 0 });
    // A model the catalogue lacks cannot be called.
    expect(account.features.weekly.protocol).toBeNull();
  });
});

it("requires production evidence for production usage, including on the free plan", () => {
  expect(reportingEnvironment("Production")).toBe("Production");
  expect(reportingEnvironment("Sandbox")).toBe("Sandbox");
  expect(reportingEnvironment("Production", "Sandbox")).toBe("Sandbox");
  expect(reportingEnvironment("Sandbox", "Production")).toBe("Sandbox");
  expect(reportingEnvironment("Xcode", "Production")).toBe("Xcode");
  expect(reportingEnvironment("Production", "")).toBe("Unknown");
  expect(reportingEnvironment("future")).toBe("Unknown");
});
