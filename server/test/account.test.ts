// The account the app shows: shares of the week, never points.
import { describe, expect, it } from "vitest";
import { accountOf, type Asker, type Wallet } from "../src/account.ts";
import { parsePolicy } from "../src/policy.ts";
import type { Config, WalletState } from "../src/store.ts";
import { startingRules } from "./fixtures.ts";

const policy = parsePolicy(await startingRules());
const config = {
  paused: "", pool_free_usd: 5, pool_paid_usd: 20, promised_multiple: 10, search_provider: "parallel", search_usd_parallel: 0.001,
  search_usd_brave: 0.005, byok_daily_searches: 30, feedback_daily: 20, test_packs_per_month: 0, min_build: 1, version: 1, policy,
  models: new Map([["gpt-6.1-terra", { id: "gpt-6.1-terra", provider: "openai", input_usd: 1, cached_usd: 0.05, written_usd: 0, output_usd: 5, efforts: "low" }]]),
} as Config;
const free: Asker = { accountId: "a", plan: "free", transaction: null };

function wallet(state: Partial<WalletState>, limit = 150): Wallet {
  return {
    state: {
      walletId: "a", periodId: 1, endMs: Date.parse("2026-12-07T01:30:00.250Z"), version: 1, plan: "free", limit, used: 0, bonus: 0,
      today: 0, weeklyOverride: null, blocked: false, testPacks: 0, run: null, ...state,
    },
    policy,
    limit,
    changed: false,
  };
}

describe("account", () => {
  it("shows the week left, today and the reset as shares and a time", () => {
    expect(accountOf(free, wallet({ used: 37.5, today: 15 }), config)).toMatchObject({
      week: { left: 0.75, today: 0.1, resetsAt: "2026-12-07T01:30:00Z" },
      bonus: { weeks: 0 },
      pack: { weeks: 5.333 },
      state: "ok",
      testPacks: null,
    });
  });

  it("is low under a fifth of a week, packs included, and out with nothing left", () => {
    expect(accountOf(free, wallet({ used: 125 }), config).state).toBe("low");
    expect(accountOf(free, wallet({ used: 125, bonus: 10 }), config).state).toBe("ok");
    expect(accountOf(free, wallet({ used: 160 }), config)).toMatchObject({ week: { left: 0 }, state: "out" });
    expect(accountOf(free, wallet({ used: 160, bonus: 1 }), config).state).toBe("low");
    expect(accountOf(free, wallet({ used: 160, bonus: -800 }), config)).toMatchObject({ bonus: { weeks: 0 }, state: "out" });
  });

  it("names how each feature reaches the model, or that it runs without one", () => {
    const account = accountOf({ ...free, plan: "pro" }, wallet({}, 1500), config);
    expect(account.features.ask).toEqual({ protocol: "responses", arm: "default", searches: 2 });
    expect(account.features.watch).toEqual({ protocol: null, arm: "rules", searches: 0 });
    // A model the catalogue lacks cannot be called.
    expect(account.features.weekly.protocol).toBeNull();
  });
});
