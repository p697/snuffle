// The bookkeeping against a real (local) D1 with the production migration applied.
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { type Plan, Store } from "../src/store.ts";
import type { SignedTransaction } from "../src/storekit.ts";
import { resetDb, setConfig } from "./fixtures.ts";

const store = new Store(env.DB);
const installA = "00000000-0000-4000-8000-00000000000a";
const installB = "00000000-0000-4000-8000-00000000000b";
const t0 = new Date("2026-11-21T10:00:00Z");
const later = (minutes: number) => new Date(t0.getTime() + minutes * 60_000);
const free: Plan = { kind: "free" };
const monthly: Plan = {
  kind: "subscription",
  purchaseId: "2000000123",
  windowStart: new Date("2026-11-01T00:00:00Z"),
  windowEnd: new Date("2026-12-01T00:00:00Z"),
};
const lifetime: Plan = { kind: "lifetime", purchaseId: "3000000001" };

let counter = 0;
const nextId = () => `10000000-0000-4000-8000-${String(++counter).padStart(12, "0")}`;

function start(overrides: Partial<Parameters<Store["start"]>[0]> = {}) {
  return store.start({
    questionId: nextId(),
    installId: installA,
    plan: free,
    now: t0,
    toolset: 1,
    locale: "zh-Hans",
    model: "gpt-6.1-terra",
    effort: "low",
    maxSteps: 6,
    ...overrides,
  });
}

async function answered(overrides: Partial<Parameters<Store["start"]>[0]> = {}) {
  const questionId = nextId();
  const claim = await start({ questionId, ...overrides });
  if (typeof claim === "string") throw new Error(claim);
  await store.finish(questionId, "answered", overrides.now ?? t0);
  return claim.source;
}

const row = (questionId: string) => env.DB.prepare("SELECT * FROM questions WHERE question_id = ?").bind(questionId).first<any>();
const spend = async (day = "2026-11-21") =>
  (await env.DB.prepare("SELECT cost_usd FROM daily_spend WHERE day = ?").bind(day).first<{ cost_usd: number }>())?.cost_usd;

const transaction = (overrides: Partial<SignedTransaction> = {}): SignedTransaction => ({
  originalTransactionId: "2000000123",
  transactionId: "2000000456",
  productId: "ai.snuffle.pro.yearly",
  bundleId: "ai.snuffle.app",
  environment: "Production",
  purchaseDate: new Date("2026-11-01T00:00:00Z"),
  expiresDate: new Date("2027-11-01T00:00:00Z"),
  revocationDate: null,
  ...overrides,
});

beforeEach(resetDb);

describe("admission", () => {
  it("takes the trial on the free plan, then packs, then refuses", async () => {
    await setConfig("trial_questions", 2);
    expect(await answered()).toBe("trial");
    expect(await answered()).toBe("trial");
    expect(await start()).toBe("out");
    await store.redeemPacks(installA, [transaction({ transactionId: "p1", productId: "ai.snuffle.ask.pack" })], t0);
    await setConfig("pack_questions", 1); // a pack keeps the size it had when it was redeemed
    expect(await answered()).toBe("pack");
    expect(await answered()).toBe("pack");
    expect(await store.usage(installA, free, t0)).toEqual({ trialUsed: 2, allowanceUsed: 0, grantUsed: 0, packsLeft: 98, testPacks: 0 });
  });

  it("takes the subscription month first, shared by the purchase's installs, then packs", async () => {
    await setConfig("monthly_questions", 2);
    expect(await answered({ plan: monthly })).toBe("allowance");
    expect(await answered({ plan: monthly, installId: installB })).toBe("allowance");
    expect(await start({ plan: monthly })).toBe("out"); // Pro never falls back to the trial
    await store.redeemPacks(installA, [transaction({ transactionId: "p2", productId: "ai.snuffle.ask.pack" })], t0);
    expect(await answered({ plan: monthly })).toBe("pack");
    // A new month starts fresh; questions are counted by when they started.
    const december: Plan = { ...monthly, windowStart: monthly.windowEnd, windowEnd: new Date("2027-01-01T00:00:00Z") };
    expect(await answered({ plan: december, now: new Date("2026-12-01T00:00:00Z") })).toBe("allowance");
    expect((await store.usage(installA, monthly, t0)).allowanceUsed).toBe(2);
    expect((await store.usage(installA, december, new Date("2026-12-02T00:00:00Z"))).allowanceUsed).toBe(1);
  });

  it("takes the lifetime grant once", async () => {
    await setConfig("lifetime_grant", 1);
    expect(await answered({ plan: lifetime })).toBe("grant");
    expect(await start({ plan: lifetime, now: later(60 * 24 * 40) })).toBe("out");
  });

  it("gives the unit back when a question fails, stops, or is not continued for 10 minutes", async () => {
    await setConfig("trial_questions", 1);
    const failed = nextId();
    expect(await start({ questionId: failed })).toMatchObject({ source: "trial", steps: 1 });
    expect(await start()).toBe("out"); // held while running
    await store.finish(failed, "failed", t0, { error: "model" });
    const stopped = nextId();
    expect(await start({ questionId: stopped })).toMatchObject({ source: "trial" });
    await store.finish(stopped, "stopped", t0);
    const idle = nextId();
    expect(await start({ questionId: idle })).toMatchObject({ source: "trial" });
    expect(await start({ now: later(9) })).toBe("out");
    expect(await start({ now: later(11) })).toMatchObject({ source: "trial" });
    expect((await row(idle)).status).toBe("stopped"); // marked lazily by the next admission
  });

  it("is idempotent per question id; a failed question can be retried, others cannot reuse it", async () => {
    const questionId = nextId();
    expect(await start({ questionId })).toMatchObject({ steps: 1 });
    expect(await start({ questionId })).toBe("duplicate"); // still running
    await store.finish(questionId, "failed", t0, { error: "model" });
    expect(await start({ questionId, installId: installB })).toBe("duplicate");
    expect(await start({ questionId, now: later(1) })).toMatchObject({ source: "trial", steps: 2 });
    expect((await row(questionId)).status).toBe("running");
    await store.finish(questionId, "answered", later(1));
    expect(await start({ questionId })).toBe("duplicate");
  });

  it("limits questions started per install per day, whatever became of them", async () => {
    await setConfig("install_daily_questions", 2);
    const first = nextId();
    await start({ questionId: first });
    await store.finish(first, "stopped", t0);
    await start();
    expect(await start()).toBe("busy");
    expect(await start({ installId: installB })).toMatchObject({ source: "trial" });
    expect(await start({ now: new Date("2026-11-22T00:00:00Z") })).toMatchObject({ source: "trial" });
  });

  it("holds the daily ceiling, counting what failed and stopped questions spent", async () => {
    await setConfig("daily_usd_ceiling", 0.01);
    const questionId = nextId();
    await start({ questionId });
    const step = { inputTokens: 1, cachedTokens: 0, outputTokens: 1, reasoningTokens: 0, webSearches: 0, toolCalls: 0 };
    await store.recordStep(questionId, { ...step, costUsd: 0.004 });
    await store.recordStep(questionId, { ...step, costUsd: 0.006 });
    await store.finish(questionId, "stopped", t0);
    expect(await spend()).toBeCloseTo(0.01);
    expect(await start({ installId: installB })).toBe("ceiling");
    expect(await start({ now: new Date("2026-11-22T00:00:00Z") })).toMatchObject({ source: "trial" });
    expect(await row(questionId)).toMatchObject({ input_tokens: 2, output_tokens: 2, cost_usd: 0.01, status: "stopped" });
  });

  it("lets only one of many parallel questions through the last unit", async () => {
    await setConfig("trial_questions", 1);
    const results = await Promise.all(Array.from({ length: 8 }, () => start()));
    expect(results.filter((result) => typeof result === "object")).toHaveLength(1);
    expect(results.filter((result) => result === "out")).toHaveLength(7);
  });
});

describe("continuing", () => {
  it("claims the next step, up to the cap, and refuses other installs and finished questions", async () => {
    const questionId = nextId();
    await start({ questionId });
    const next = (overrides = {}) => store.continue({ questionId, installId: installA, plan: free, now: later(1), maxSteps: 3, ...overrides });
    expect(await next()).toMatchObject({ steps: 2, source: "trial" });
    expect(await next({ installId: installB })).toBe("state");
    expect(await next({ questionId: nextId() })).toBe("state");
    expect(await next()).toMatchObject({ steps: 3 });
    expect(await next()).toBe("state"); // the cap
  });

  it("takes a unit again after an error or a long pause", async () => {
    await setConfig("trial_questions", 1);
    const questionId = nextId();
    await start({ questionId });
    await store.finish(questionId, "failed", t0, { error: "model" });
    const next = (now: Date) => store.continue({ questionId, installId: installA, plan: free, now, maxSteps: 6 });
    expect(await next(later(1))).toMatchObject({ steps: 2 });
    expect(await next(later(20))).toMatchObject({ steps: 3 }); // idled out, then resumed
    await start({ now: later(40) }); // idled out again; another question takes the only unit
    expect(await next(later(41))).toBe("out");
  });

  it("is refused when the ceiling is reached", async () => {
    const questionId = nextId();
    await start({ questionId });
    await setConfig("daily_usd_ceiling", 0);
    expect(await store.continue({ questionId, installId: installA, plan: free, now: later(1), maxSteps: 6 })).toBe("ceiling");
  });
});

describe("purchases and packs", () => {
  it("links up to the allowed number of installs per purchase", async () => {
    await setConfig("max_installs_per_purchase", 2);
    expect(await store.linkPurchase(transaction(), installA)).toBe("ok");
    expect(await store.linkPurchase(transaction(), installA)).toBe("ok");
    expect(await store.linkPurchase(transaction(), installB)).toBe("ok");
    expect(await store.linkPurchase(transaction(), "00000000-0000-4000-8000-00000000000c")).toBe("shared");
    const renewed = transaction({ purchaseDate: new Date("2026-12-01T00:00:00Z"), expiresDate: new Date("2027-12-01T00:00:00Z") });
    await store.linkPurchase(renewed, installA);
    const purchase = await env.DB.prepare("SELECT purchase_date, expires_at FROM purchases").first();
    expect(purchase).toEqual({ purchase_date: "2026-12-01T00:00:00.000Z", expires_at: "2027-12-01T00:00:00.000Z" });
  });

  it("credits each pack once, to the install that sent it first, and stops counting a refunded one", async () => {
    const packOf = (id: string, revoked = false) =>
      transaction({ transactionId: id, productId: "ai.snuffle.ask.pack", revocationDate: revoked ? t0 : null });
    expect(await store.redeemPacks(installA, [packOf("p1"), packOf("p1")], t0)).toEqual(["p1"]);
    expect(await store.redeemPacks(installB, [packOf("p1"), packOf("p2")], t0)).toEqual(["p1", "p2"]);
    expect((await store.usage(installA, free, t0)).packsLeft).toBe(100);
    expect((await store.usage(installB, free, t0)).packsLeft).toBe(100);
    await store.redeemPacks(installA, [packOf("p1", true)], t0);
    expect((await store.usage(installA, free, t0)).packsLeft).toBe(0);
    await store.redeemPacks(installA, [packOf("p1")], t0); // a refund is not undone by an older copy
    expect((await store.usage(installA, free, t0)).packsLeft).toBe(0);
  });

  it("grants test packs up to the monthly limit per install, and none while they are off", async () => {
    await setConfig("test_packs_per_month", 2);
    const results = await Promise.all([1, 2, 3].map(() => store.grantTestPack(installA, t0)));
    expect(results.filter(Boolean)).toHaveLength(2);
    expect(await store.usage(installA, free, t0)).toMatchObject({ packsLeft: 200, testPacks: 2 });
    expect(await store.grantTestPack(installB, t0)).toBe(true);
    // A new UTC month starts over; earlier test packs still count as packs.
    const nextMonth = new Date("2026-12-01T00:00:00Z");
    expect(await store.usage(installA, free, nextMonth)).toMatchObject({ packsLeft: 200, testPacks: 0 });
    expect(await store.grantTestPack(installA, nextMonth)).toBe(true);
    await setConfig("test_packs_per_month", 0);
    expect(await store.grantTestPack(installB, t0)).toBe(false);
    await env.DB.prepare("DELETE FROM app_config WHERE key = 'test_packs_per_month'").run();
    expect(await store.grantTestPack(installB, t0)).toBe(false);
    await env.DB.prepare("INSERT INTO app_config (key, value) VALUES ('test_packs_per_month', 3)").run();
  });
});

describe("operator views", () => {
  it("summarise usage by day without any text", async () => {
    const questionId = nextId();
    await start({ questionId });
    await store.recordStep(questionId, {
      inputTokens: 400, cachedTokens: 100, outputTokens: 60, reasoningTokens: 20, webSearches: 1, toolCalls: 2, costUsd: 0.02,
    });
    await store.finish(questionId, "answered", t0, { latencyMs: 900 });
    expect(await env.DB.prepare("SELECT * FROM usage_by_day WHERE day = '2026-11-21'").first()).toMatchObject({
      questions: 1, answered: 1, installs: 1, model_calls: 1, tool_calls: 2, web_searches: 1, input_tokens: 400,
      cost_usd: 0.02, avg_latency_ms: 900,
    });
    expect(await env.DB.prepare("SELECT * FROM usage_by_source").first()).toMatchObject({ source: "trial", questions: 1 });
  });
});
