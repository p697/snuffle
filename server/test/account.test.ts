// Subscription months and the account the app shows.
import { describe, expect, it } from "vitest";
import { accountOf, subscriptionMonth } from "../src/account.ts";
import type { Config } from "../src/store.ts";

const config: Config = {
  daily_usd_ceiling: 10, trial_questions: 5, monthly_questions: 50, lifetime_grant: 100, pack_questions: 100,
  max_installs_per_purchase: 3, install_daily_questions: 60, min_build: 1, test_packs_per_month: 3,
};
const at = (iso: string) => new Date(iso);
const month = (purchase: string, now: string) => {
  const { start, end } = subscriptionMonth(at(purchase), at(now));
  return [start.toISOString(), end.toISOString()];
};

describe("subscription months", () => {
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
  const usage = { trialUsed: 0, allowanceUsed: 0, grantUsed: 0, packsLeft: 0, testPacks: 0 };

  it("reports the free trial", () => {
    expect(accountOf({ kind: "free" }, { ...usage, trialUsed: 2 }, config)).toEqual({
      plan: "free", trial: { used: 2, limit: 5 }, allowance: null, packs: { left: 0 }, testPacks: { left: 3 }, state: "ok",
      level: 0.6, redeemed: [],
    });
    expect(accountOf({ kind: "free" }, { ...usage, trialUsed: 5 }, config)).toMatchObject({ state: "out", level: 0 });
    // Packs carry on once the trial is used up.
    expect(accountOf({ kind: "free" }, { ...usage, trialUsed: 5, packsLeft: 100 }, config))
      .toMatchObject({ state: "ok", level: 1, packs: { left: 100 } });
  });

  it("reports the subscription month and the lifetime grant", () => {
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
    });
    expect(accountOf(subscription, { ...usage, allowanceUsed: 41 }, config)).toMatchObject({ state: "low", level: 0.18 });
    expect(accountOf({ kind: "lifetime", purchaseId: "2" }, { ...usage, grantUsed: 100, packsLeft: -3 }, config))
      .toMatchObject({ allowance: { used: 100, limit: 100, resetsAt: null }, packs: { left: 0 }, state: "out" });
  });

  it("reports the test packs left this month, or none while they are off", () => {
    expect(accountOf({ kind: "free" }, { ...usage, testPacks: 2 }, config).testPacks).toEqual({ left: 1 });
    expect(accountOf({ kind: "free" }, { ...usage, testPacks: 4 }, config).testPacks).toEqual({ left: 0 });
    expect(accountOf({ kind: "free" }, usage, { ...config, test_packs_per_month: 0 }).testPacks).toBeNull();
  });
});
