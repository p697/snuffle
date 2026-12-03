// Months of a purchase and the account the app shows.
import { describe, expect, it } from "vitest";
import { accountOf, purchaseMonth } from "../src/account.ts";
import type { Config } from "../src/store.ts";

const config: Config = {
  official_model: "gpt-6.1-terra", official_effort: "low", search_provider: "parallel", daily_usd_ceiling: 10,
  trial_questions: 5, monthly_questions: 50, pack_questions: 20, test_packs_per_month: 3, account_daily_questions: 60,
  question_searches: 2, byok_daily_searches: 30, feedback_daily: 20, search_usd_parallel: 0.001, search_usd_brave: 0.005,
  min_build: 1,
  model: { id: "gpt-6.1-terra", provider: "openai", input_usd: 1, cached_usd: 0.05, written_usd: 0, output_usd: 5, efforts: "low" },
};
const at = (iso: string) => new Date(iso);
const month = (purchase: string, now: string) => {
  const { start, end } = purchaseMonth(at(purchase), at(now));
  return [start.toISOString(), end.toISOString()];
};

describe("months of a purchase", () => {
  it("follow the billing day and time", () => {
    expect(month("2026-11-28T03:12:00Z", "2026-12-02T08:00:00Z"))
      .toEqual(["2026-11-28T03:12:00.000Z", "2026-12-28T03:12:00.000Z"]);
    // A yearly subscription is still counted in months.
    expect(month("2026-03-15T10:00:00Z", "2026-12-15T09:59:59Z"))
      .toEqual(["2026-11-15T10:00:00.000Z", "2026-12-15T10:00:00.000Z"]);
    expect(month("2026-03-15T10:00:00Z", "2026-12-15T10:00:00Z"))
      .toEqual(["2026-12-15T10:00:00.000Z", "2027-01-15T10:00:00.000Z"]);
  });

  it("put a missing day on the month's last day, without drifting", () => {
    expect(month("2026-01-31T12:00:00Z", "2026-02-10T00:00:00Z"))
      .toEqual(["2026-01-31T12:00:00.000Z", "2026-02-28T12:00:00.000Z"]);
    expect(month("2026-01-31T12:00:00Z", "2026-03-05T00:00:00Z"))
      .toEqual(["2026-02-28T12:00:00.000Z", "2026-03-31T12:00:00.000Z"]);
    expect(month("2027-12-31T00:00:00Z", "2028-02-29T13:00:00Z"))
      .toEqual(["2028-02-29T00:00:00.000Z", "2028-03-31T00:00:00.000Z"]);
  });

  it("start at the purchase when the clock is behind it", () => {
    expect(month("2026-12-02T08:00:00Z", "2026-12-02T07:59:00Z"))
      .toEqual(["2026-12-02T08:00:00.000Z", "2027-01-02T08:00:00.000Z"]);
  });
});

describe("account", () => {
  const usage = { trialUsed: 0, allowanceUsed: 0, packsLeft: 0, testPacks: 0 };

  it("reports the free trial", () => {
    expect(accountOf({ kind: "free" }, { ...usage, trialUsed: 2 }, config)).toEqual({
      plan: "free", trial: { used: 2, limit: 5 }, allowance: null, packs: { left: 0 }, testPacks: { left: 3 }, state: "ok",
      level: 0.6, redeemed: [], official: { protocol: "responses" },
    });
    expect(accountOf({ kind: "free" }, { ...usage, trialUsed: 5 }, config)).toMatchObject({ state: "out", level: 0 });
    // Packs carry on once the trial is used up.
    expect(accountOf({ kind: "free" }, { ...usage, trialUsed: 5, packsLeft: 20 }, config))
      .toMatchObject({ state: "ok", level: 1, packs: { left: 20 } });
  });

  it("reports the Pro month, for subscriptions and lifetime alike", () => {
    const subscription = {
      kind: "subscription" as const, purchaseId: "1", windowStart: at("2026-11-28T03:12:00Z"), windowEnd: at("2026-12-28T03:12:00Z"),
    };
    expect(accountOf(subscription, { ...usage, allowanceUsed: 12 }, config, ["2000000123456789"])).toEqual({
      plan: "subscription",
      trial: { used: 0, limit: 5 },
      allowance: { used: 12, limit: 50, resetsAt: "2026-12-28T03:12:00Z" },
      packs: { left: 0 },
      testPacks: { left: 3 },
      state: "ok",
      level: 0.76,
      redeemed: ["2000000123456789"],
      official: { protocol: "responses" },
    });
    expect(accountOf(subscription, { ...usage, allowanceUsed: 41 }, config)).toMatchObject({ state: "low", level: 0.18 });
    expect(accountOf({ ...subscription, kind: "lifetime" }, { ...usage, allowanceUsed: 50, packsLeft: -3 }, config))
      .toMatchObject({ plan: "lifetime", allowance: { used: 50, limit: 50, resetsAt: "2026-12-28T03:12:00Z" }, packs: { left: 0 }, state: "out" });
  });

  it("reports the test packs left this month, or none while they are off", () => {
    expect(accountOf({ kind: "free" }, { ...usage, testPacks: 2 }, config).testPacks).toEqual({ left: 1 });
    expect(accountOf({ kind: "free" }, { ...usage, testPacks: 4 }, config).testPacks).toEqual({ left: 0 });
    expect(accountOf({ kind: "free" }, usage, { ...config, test_packs_per_month: 0 }).testPacks).toBeNull();
  });

  it("names the official model's protocol, or none without a model", () => {
    const anthropic = { ...config.model!, id: "claude-sonnet-5-5", provider: "anthropic" as const };
    expect(accountOf({ kind: "free" }, usage, { ...config, model: anthropic }).official).toEqual({ protocol: "messages" });
    expect(accountOf({ kind: "free" }, usage, { ...config, model: null }).official).toBeNull();
  });
});
