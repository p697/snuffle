// The bookkeeping against a real (local) D1 with the production migrations applied.
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { type CallRecord, type Plan, Store } from "../src/store.ts";
import type { SignedTransaction } from "../src/storekit.ts";
import { resetDb, setConfig } from "./fixtures.ts";

const store = new Store(env.DB);
const alice = "705000000000001";
const bob = "705000000000002";
const install = "00000000-0000-4000-8000-00000000000a";
const t0 = new Date("2026-11-21T10:00:00Z");
const later = (minutes: number) => new Date(t0.getTime() + minutes * 60_000);
const free: Plan = { kind: "free" };
const yearly: Plan = {
  kind: "subscription",
  purchaseId: "2000000123",
  windowStart: new Date("2026-11-01T00:00:00Z"),
  windowEnd: new Date("2026-12-01T00:00:00Z"),
};

let counter = 0;
const nextId = () => `10000000-0000-4000-8000-${String(++counter).padStart(12, "0")}`;

function claim(overrides: Partial<Parameters<Store["claimCall"]>[0]> = {}) {
  return store.claimCall({
    questionId: nextId(),
    accountId: alice,
    installId: install,
    plan: free,
    now: t0,
    build: 300,
    model: "gpt-6.1-terra",
    effort: "low",
    ...overrides,
  });
}

const record = (call: number, overrides: Partial<CallRecord> = {}): CallRecord => ({
  call,
  startedAt: t0,
  ms: 1200,
  firstByteMs: 300,
  outcome: "answered",
  tools: [],
  tokens: { input: 1000, cached: 500, written: 0, output: 200, reasoning: 100 },
  estimated: false,
  costUsd: 0.002,
  error: null,
  ...overrides,
});

/** A question that took its unit and was answered in one call. */
async function answered(overrides: Partial<Parameters<Store["claimCall"]>[0]> = {}) {
  const questionId = overrides.questionId ?? nextId();
  const claimed = await claim({ ...overrides, questionId });
  if (typeof claimed === "string") throw new Error(claimed);
  await store.recordCall(questionId, record(claimed.call), overrides.now ?? t0, { status: "answered" });
  return claimed.source;
}

const row = (questionId: string) => env.DB.prepare("SELECT * FROM questions WHERE question_id = ?").bind(questionId).first<any>();
const spend = async (day = "2026-11-21") =>
  (await env.DB.prepare("SELECT cost_usd FROM daily_spend WHERE day = ?").bind(day).first<{ cost_usd: number }>())?.cost_usd ?? 0;

const pack = (transactionId: string, overrides: Partial<SignedTransaction> = {}): SignedTransaction => ({
  originalTransactionId: transactionId,
  transactionId,
  productId: "ai.snuffle.ask.pack",
  bundleId: "ai.snuffle.app",
  environment: "Production",
  purchaseDate: t0,
  expiresDate: null,
  revocationDate: null,
  ...overrides,
});

beforeEach(resetDb);

describe("units", () => {
  it("give the free plan five questions per Apple Account, whatever the install", async () => {
    for (let index = 0; index < 5; index++) expect(await answered({ installId: nextId() })).toBe("trial");
    expect(await claim()).toBe("out");
    expect(await answered({ accountId: bob })).toBe("trial");
    expect((await store.usage(alice, free, t0)).trialUsed).toBe(5);
  });

  it("come back when a question fails, stops or idles for ten minutes", async () => {
    await setConfig("trial_questions", 1);
    const failed = nextId();
    await claim({ questionId: failed });
    expect(await claim()).toBe("out");
    await store.recordCall(failed, record(1, { outcome: "failed", error: "openai_500" }), t0, { status: "failed", error: "openai_500" });
    expect((await store.usage(alice, free, t0)).trialUsed).toBe(0);

    const stopped = nextId();
    expect(await claim({ questionId: stopped })).toEqual({ source: "trial", call: 1 });
    await store.stop(stopped, bob, t0);
    expect((await row(stopped)).status).toBe("running");
    await store.stop(stopped, alice, t0);
    expect((await row(stopped)).status).toBe("stopped");

    const idle = nextId();
    await claim({ questionId: idle });
    expect(await claim({ now: later(9) })).toBe("out");
    expect(await claim({ now: later(11) })).toEqual({ source: "trial", call: 1 });
    expect(await row(idle)).toMatchObject({ status: "stopped", error: "idle" });
  });

  it("take Pro's month per purchase, then packs; the next month starts over", async () => {
    await setConfig("monthly_questions", 2);
    expect(await answered({ plan: yearly })).toBe("allowance");
    // Another Apple Account presenting the same purchase shares its month.
    expect(await answered({ plan: yearly, accountId: bob })).toBe("allowance");
    expect(await claim({ plan: yearly })).toBe("out");
    await store.redeemPacks(alice, [pack("9001")], t0);
    expect(await answered({ plan: yearly })).toBe("pack");
    expect(await store.usage(alice, yearly, t0)).toMatchObject({ allowanceUsed: 2, packsLeft: 19 });

    const december: Plan = { ...yearly, windowStart: yearly.windowEnd, windowEnd: new Date("2027-01-01T00:00:00Z") };
    expect(await answered({ plan: december, now: new Date("2026-12-01T10:00:00Z") })).toBe("allowance");
    // The trial is the free plan's alone.
    expect((await store.usage(alice, free, t0)).trialUsed).toBe(0);
  });

  it("credit each pack once, to the account that sends it first, and stop counting a refunded one", async () => {
    expect(await store.redeemPacks(alice, [pack("9001"), pack("9001")], t0)).toEqual(["9001"]);
    await store.redeemPacks(bob, [pack("9001")], t0);
    expect((await store.usage(alice, free, t0)).packsLeft).toBe(20);
    expect((await store.usage(bob, free, t0)).packsLeft).toBe(0);
    await store.redeemPacks(alice, [pack("9001", { revocationDate: t0 })], t0);
    expect((await store.usage(alice, free, t0)).packsLeft).toBe(0);
  });

  it("give test packs up to the month's limit, and none while they are off", async () => {
    await setConfig("test_packs_per_month", 2);
    expect(await store.grantTestPack(alice, t0)).toBe(true);
    expect(await store.grantTestPack(alice, t0)).toBe(true);
    expect(await store.grantTestPack(alice, t0)).toBe(false);
    expect(await store.grantTestPack(alice, new Date("2026-12-01T00:00:00Z"))).toBe(true);
    expect(await store.usage(alice, free, new Date("2026-12-01T00:00:00Z"))).toMatchObject({ packsLeft: 60, testPacks: 1 });
    await setConfig("test_packs_per_month", 0);
    expect(await store.grantTestPack(bob, t0)).toBe(false);
  });
});

describe("model calls", () => {
  it("number a question's calls, up to six, for its own account only", async () => {
    const questionId = nextId();
    for (let call = 1; call <= 6; call++) {
      expect(await claim({ questionId, now: later(call) })).toEqual({ source: "trial", call });
      if (call < 6) await store.recordCall(questionId, record(call, { outcome: "tools", tools: ["metric_window"] }), later(call));
    }
    expect(await claim({ questionId, now: later(7) })).toBe("state");
    expect(await claim({ questionId, accountId: bob, now: later(7) })).toBe("state");
    await store.recordCall(questionId, record(6), later(7), { status: "answered" });
    expect(await claim({ questionId, now: later(8) })).toBe("state");
    expect(await row(questionId)).toMatchObject({
      status: "answered",
      calls: 6,
      tool_calls: 5,
      tools: "metric_window,metric_window,metric_window,metric_window,metric_window",
      input_tokens: 6000,
      cached_tokens: 3000,
      output_tokens: 1200,
      reasoning_tokens: 600,
      latency_ms: 6 * 60_000,
    });
    const calls = await env.DB.prepare("SELECT count(*) AS n FROM model_calls WHERE question_id = ?").bind(questionId).first<{ n: number }>();
    expect(calls!.n).toBe(6);
  });

  it("resume a failed question with a new unit, keeping its call count", async () => {
    await setConfig("trial_questions", 1);
    const questionId = nextId();
    await claim({ questionId });
    await store.recordCall(questionId, record(1, { outcome: "failed" }), t0, { status: "failed", error: "stream" });
    expect(await claim({ questionId })).toEqual({ source: "trial", call: 2 });
    expect(await row(questionId)).toMatchObject({ status: "running", error: null });
    await store.recordCall(questionId, record(2, { outcome: "failed" }), t0, { status: "failed" });
    await answered();
    expect(await claim({ questionId })).toBe("out");
  });

  it("start at most account_daily_questions a UTC day, whatever became of them", async () => {
    await setConfig("account_daily_questions", 2);
    await store.redeemPacks(alice, [pack("9001")], t0);
    const failed = nextId();
    await claim({ questionId: failed });
    await store.recordCall(failed, record(1), t0, { status: "failed" });
    await answered();
    expect(await claim()).toBe("busy");
    expect(await answered({ now: new Date("2026-11-22T00:00:01Z") })).toBe("trial");
  });

  it("book what calls cost on the day, and start none past the ceiling", async () => {
    await setConfig("daily_usd_ceiling", 0.005);
    const questionId = nextId();
    await claim({ questionId });
    await store.recordCall(questionId, record(1, { outcome: "tools", costUsd: 0.003 }), t0);
    expect(await spend()).toBeCloseTo(0.003);
    await claim({ questionId });
    await store.recordCall(questionId, record(2, { costUsd: 0.003 }), t0, { status: "answered" });
    expect(await spend()).toBeCloseTo(0.006);
    expect((await row(questionId)).cost_usd).toBeCloseTo(0.006);
    expect(await claim()).toBe("ceiling");
  });
});

describe("web searches", () => {
  async function running() {
    const questionId = nextId();
    await claim({ questionId });
    return questionId;
  }

  it("allow question_searches per running question of the account; failed ones do not count", async () => {
    const questionId = await running();
    expect(await store.claimSearch(questionId, bob, t0)).toBe("state");
    const first = await store.claimSearch(questionId, alice, t0);
    expect(first).toBeTypeOf("number");
    await store.finishSearch(first as number, questionId, { provider: null, fallback: false, outcome: "failed", results: 0, ms: 100, costUsd: 0, error: "parallel_402,brave_timeout" });
    const second = await store.claimSearch(questionId, alice, t0);
    await store.finishSearch(second as number, questionId, { provider: "brave", fallback: true, outcome: "ok", results: 3, ms: 900, costUsd: 0.005, error: "parallel_500" });
    expect(await store.claimSearch(questionId, alice, t0)).toBeTypeOf("number");
    expect(await store.claimSearch(questionId, alice, t0)).toBe("busy");
    expect(await row(questionId)).toMatchObject({ web_searches: 1, cost_usd: 0.005 });
    expect(await spend()).toBeCloseTo(0.005);

    await store.stop(questionId, alice, t0);
    expect(await store.claimSearch(questionId, alice, t0)).toBe("state");
  });

  it("allow byok_daily_searches own-key searches per account and day, booked on the day", async () => {
    await setConfig("byok_daily_searches", 1);
    const id = await store.claimByokSearch(alice, t0);
    await store.finishSearch(id as number, null, { provider: "parallel", fallback: false, outcome: "ok", results: 2, ms: 600, costUsd: 0.001, error: null });
    expect(await store.claimByokSearch(alice, t0)).toBe("busy");
    expect(await store.claimByokSearch(bob, t0)).toBeTypeOf("number");
    expect(await spend()).toBeCloseTo(0.001);
    await setConfig("daily_usd_ceiling", 0.001);
    expect(await store.claimByokSearch("705000000000003", t0)).toBe("ceiling");
  });
});

describe("feedback", () => {
  it("keeps feedback_daily transcripts per account and day", async () => {
    await setConfig("feedback_daily", 1);
    const feedback = { accountId: alice, questionId: nextId(), note: null, transcript: "{}", now: t0 };
    expect(await store.addFeedback(feedback)).toBe(true);
    expect(await store.addFeedback(feedback)).toBe(false);
    expect(await store.addFeedback({ ...feedback, now: new Date("2026-11-22T00:00:00Z") })).toBe(true);
  });
});

describe("config", () => {
  it("reads every setting with its type, and the official model's row", async () => {
    const config = await store.config();
    expect(config).toMatchObject({ official_model: "gpt-6.1-terra", search_provider: "parallel", trial_questions: 5, search_usd_parallel: 0.001 });
    expect(config.model).toMatchObject({ id: "gpt-6.1-terra", provider: "openai", input_usd: 1 });
    await setConfig("official_model", "claude-sonnet-5-5");
    expect((await store.config()).model).toMatchObject({ provider: "anthropic", written_usd: 2.5 });
    await setConfig("official_model", "no-such-model");
    expect((await store.config()).model).toBeNull();
  });
});
