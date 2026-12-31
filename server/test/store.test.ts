// The bookkeeping against a real (local) D1 with the production migrations applied.
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { DAY_MS } from "../src/policy.ts";
import { type CallRecord, type RunRow, Store, sweepIdle, type WalletState } from "../src/store.ts";
import type { SignedTransaction } from "../src/storekit.ts";
import { BASE_VERSION, resetDb, setValve } from "./fixtures.ts";

const store = new Store(env.DB);
const alice = "705000000000001";
const bob = "705000000000002";
const install = "00000000-0000-4000-8000-00000000000a";
const t0 = new Date("2026-11-21T10:00:00Z");
const later = (minutes: number) => new Date(t0.getTime() + minutes * 60_000);
const midnight = (at: Date) => new Date(`${at.toISOString().slice(0, 10)}T00:00:00.000Z`);

let counter = 0;
const nextId = () => `10000000-0000-4000-8000-${String(++counter).padStart(12, "0")}`;

const CYCLE_MS = 30 * DAY_MS;

function open(at = t0, overrides: Partial<Parameters<Store["open"]>[0]> = {}) {
  return store.open({ environment: "Production", accountId: alice, plan: "free", now: at, dayStart: midnight(at), cycleMs: CYCLE_MS, limit: 200, ...overrides });
}

async function claim(wallet: WalletState, overrides: Partial<Parameters<Store["claimCall"]>[0]> = {}) {
  return store.claimCall({
    runId: nextId(),
    accountId: alice,
    installId: install,
    wallet,
    limit: null,
    version: BASE_VERSION,
    plan: "free",
    feature: "ask",
    route: { key: "*/ask", arm: "default", model: "gpt-6.1-terra", effort: "low", searches: 2 },
    conversationId: null,
    build: 300,
    now: t0,
    callsMax: 6,
    dailyRuns: 20,
    poolUsd: 5,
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
  points: 20,
  error: null,
  ...overrides,
});

/** A run answered in one call of `points` points at `at`. */
async function answered(points: number, at = t0, account = alice): Promise<RunRow> {
  const wallet = await open(at, { accountId: account });
  const claimed = await claim(wallet, { accountId: account, now: at });
  if (typeof claimed === "string") throw new Error(claimed);
  await store.recordCall(claimed.run, record(claimed.call, { points, startedAt: at }), at, { status: "answered" });
  return claimed.run;
}

const pack = (transactionId: string, overrides: Partial<SignedTransaction> = {}): SignedTransaction => ({
  appTransactionId: alice,
  originalTransactionId: transactionId,
  transactionId,
  productId: "ai.snuffle.ask.pack",
  bundleId: "ai.snuffle.app",
  environment: "Production",
  purchaseDate: t0,
  expiresDate: null,
  revocationDate: null,
  refundMilli: overrides.revocationDate ? 100_000 : 0,
  trial: false,
  ...overrides,
});

beforeEach(resetDb);

describe("cycles", () => {
  it("run in steps of the cycle from the wallet's first use, each with its own credits", async () => {
    await answered(25);
    expect(await open(later(30 * 24 * 60 - 1))).toMatchObject({ used: 25, endMs: t0.getTime() + CYCLE_MS });
    expect(await open(later(30 * 24 * 60))).toMatchObject({ used: 0, endMs: t0.getTime() + 2 * CYCLE_MS });
    // Away for months: the next cycle still starts on the wallet's step.
    expect(await open(later(100 * 24 * 60))).toMatchObject({ used: 0, endMs: t0.getTime() + 4 * CYCLE_MS });
    const periods = await env.DB.prepare("SELECT count(*) AS n FROM periods").first<{ n: number }>();
    expect(periods!.n).toBe(3);
  });

  it("take a new length from where the last cycle ended, and only then", async () => {
    await open();
    const week = 7 * DAY_MS;
    expect(await open(later(60), { cycleMs: week })).toMatchObject({ endMs: t0.getTime() + CYCLE_MS });
    expect(await open(new Date(t0.getTime() + CYCLE_MS + 8 * DAY_MS), { cycleMs: week }))
      .toMatchObject({ endMs: t0.getTime() + CYCLE_MS + 2 * week });
  });

  it("belong to the wallet, shared by every install of the account", async () => {
    await answered(25);
    expect(await open(later(1))).toMatchObject({ walletId: alice, used: 25 });
    expect(await open(later(1), { accountId: bob })).toMatchObject({ walletId: bob, used: 0 });
  });

  it("change their plan and limit when told", async () => {
    const wallet = await open();
    await store.saveLimit(wallet.periodId, "pro", 2000);
    expect(await open(later(1), { plan: "pro" })).toMatchObject({ plan: "pro", limit: 2000 });
  });
});

describe("credits", () => {
  it("keeps packs intact even when a sample run crosses the cycle limit", async () => {
    const wallet = await open(t0, { limit: 10 });
    await store.redeemPacks(alice, alice, [pack("4000000000000001")], 20, t0);
    const sample = { feature: "sample_ask" };
    const claimed = await claim(wallet, sample);
    if (typeof claimed === "string") throw new Error(claimed);
    await store.recordCall(claimed.run, record(1), t0, { status: "answered" });
    expect(await open()).toMatchObject({ used: 20, bonus: 20 });
    expect(await claim(wallet, sample)).toBe("quota");
    expect(await claim(wallet)).toMatchObject({ call: 1 });
  });

  it("come from the cycle, then the bonus; only past both does the cycle run over", async () => {
    const wallet = await open(t0, { limit: 30 });
    await store.redeemPacks(alice, alice, [pack("4000000000000001")], 20, t0);
    const claimed = await claim(wallet);
    if (typeof claimed === "string") throw new Error(claimed);
    await store.recordCall(claimed.run, record(1, { outcome: "tools", points: 25 }), t0);
    await store.recordCall(claimed.run, record(2, { outcome: "tools", points: 15 }), t0);
    expect(await open()).toMatchObject({ used: 30, bonus: 10 });
    await store.recordCall(claimed.run, record(3, { points: 25 }), t0, { status: "answered" });
    expect(await open()).toMatchObject({ used: 45, bonus: 0 });
    const run = await env.DB.prepare("SELECT points, allowance, bonus FROM runs").first();
    expect(run).toEqual({ points: 65, allowance: 45, bonus: 20 });
  });

  it("come back to where they came from when a run fails on our side", async () => {
    const wallet = await open(t0, { limit: 30 });
    await store.redeemPacks(alice, alice, [pack("4000000000000001")], 20, t0);
    const claimed = await claim(wallet);
    if (typeof claimed === "string") throw new Error(claimed);
    await store.recordCall(claimed.run, record(1, { outcome: "tools", points: 40 }), t0);
    await store.recordCall(claimed.run, record(2, { outcome: "failed", points: 5 }), t0, { status: "failed", error: "stream" });
    expect(await open()).toMatchObject({ used: 0, bonus: 20, today: 0 });
    const spend = await env.DB.prepare("SELECT cost_usd FROM spend").first<{ cost_usd: number }>();
    expect(spend!.cost_usd).toBeCloseTo(0.004, 8);
  });

  it("count today from the person's midnight", async () => {
    await answered(10, new Date("2026-11-21T01:00:00Z"));
    await answered(20, new Date("2026-11-21T20:00:00Z"));
    const at = new Date("2026-11-21T21:00:00Z");
    expect(await open(at, { dayStart: new Date("2026-11-21T16:00:00Z") })).toMatchObject({ today: 20, used: 30 });
    expect(await open(at, { dayStart: new Date("2026-11-20T16:00:00Z") })).toMatchObject({ today: 30 });
  });
});

describe("runs", () => {
  it("number their calls up to the limit, for their own account only", async () => {
    const wallet = await open();
    const runId = nextId();
    for (let call = 1; call <= 3; call++) {
      const claimed = await claim(wallet, { runId, callsMax: 3 });
      expect(claimed).toMatchObject({ call, run: { id: runId, calls: call } });
    }
    expect(await claim(wallet, { runId, callsMax: 3 })).toBe("state");
    const bobs = await open(t0, { accountId: bob });
    expect(await claim(bobs, { runId: nextId(), accountId: bob })).toMatchObject({ call: 1 });
    expect(await claim(bobs, { runId, accountId: bob })).toBe("state");
  });

  it("go on after failing or stopping, once after answering, never after a second answer", async () => {
    const wallet = await open();
    const runId = nextId();
    const first = await claim(wallet, { runId });
    if (typeof first === "string") throw new Error(first);
    await store.recordCall(first.run, record(1, { outcome: "failed" }), t0, { status: "failed" });
    const second = await claim(wallet, { runId });
    expect(second).toMatchObject({ call: 2, run: { status: "running" } });
    await store.stop(runId, alice, t0);
    const third = await claim(wallet, { runId });
    if (typeof third === "string") throw new Error(third);
    await store.recordCall(third.run, record(3), t0, { status: "answered" });
    // The app asks once more for an answer that showed nothing.
    const fourth = await claim(wallet, { runId });
    if (typeof fourth === "string") throw new Error(fourth);
    expect(fourth).toMatchObject({ call: 4, run: { status: "running" } });
    await store.recordCall(fourth.run, record(4), t0, { status: "answered" });
    expect(await claim(wallet, { runId })).toBe("state");
  });

  it("start only with credits left, within the day's runs and the pool's spend", async () => {
    let wallet = await open(t0, { limit: 20 });
    expect(await claim(wallet, { dailyRuns: 1 })).toMatchObject({ call: 1 });
    expect(await claim(wallet, { dailyRuns: 1 })).toBe("busy");
    await answered(20);
    wallet = await open();
    expect(await claim(wallet)).toBe("quota");
    expect(await claim(await open(t0, { accountId: bob }), { accountId: bob, poolUsd: 0.002 })).toBe("pool");
    // The next UTC day counts again.
    expect(await claim(await open(later(24 * 60), { accountId: bob }), { accountId: bob, now: later(24 * 60), poolUsd: 0.002 }))
      .toMatchObject({ call: 1 });
  });

  it("take ratings from their own account", async () => {
    const run = await answered(5);
    expect(await store.rate(run.id, alice, 1)).toBe(true);
    expect(await store.rate(run.id, bob, -1)).toBe(false);
    expect((await env.DB.prepare("SELECT rating FROM runs").first<{ rating: number }>())!.rating).toBe(1);
    await store.rate(run.id, alice, 0);
    expect((await env.DB.prepare("SELECT rating FROM runs").first<{ rating: number | null }>())!.rating).toBeNull();
  });

  it("idle out as stopped after ten minutes without a call", async () => {
    const claimed = await claim(await open());
    if (typeof claimed === "string") throw new Error(claimed);
    await sweepIdle(env.DB, later(9)).run();
    expect((await env.DB.prepare("SELECT status FROM runs").first<{ status: string }>())!.status).toBe("running");
    await sweepIdle(env.DB, later(11)).run();
    expect(await env.DB.prepare("SELECT status, error FROM runs").first()).toEqual({ status: "stopped", error: "idle" });
  });
});

describe("packs", () => {
  it("credit each once, to its owner, and take a refunded one back once", async () => {
    await open();
    await open(t0, { accountId: bob });
    expect(await store.redeemPacks(alice, alice, [pack("4000000000000001"), pack("4000000000000001")], 1000, t0)).toEqual(["4000000000000001"]);
    await store.redeemPacks(bob, bob, [pack("4000000000000001")], 1000, t0);
    expect(await open()).toMatchObject({ bonus: 1000 });
    expect(await open(t0, { accountId: bob })).toMatchObject({ bonus: 0 });
    const refunded = pack("4000000000000001", { revocationDate: later(5) });
    await store.redeemPacks(alice, alice, [refunded], 1000, later(6));
    await store.redeemPacks(alice, alice, [refunded], 1000, later(7));
    expect(await open()).toMatchObject({ bonus: 0 });
    await store.redeemPacks(alice, alice, [pack("4000000000000002", { revocationDate: t0 })], 1000, t0);
    expect(await open()).toMatchObject({ bonus: 0 });
  });

  it("give test packs up to the month's limit", async () => {
    await open();
    for (let index = 0; index < 3; index++) expect(await store.grantTestPack(alice, alice, 1000, 3, t0)).toBe(true);
    expect(await store.grantTestPack(alice, alice, 1000, 3, t0)).toBe(false);
    expect(await open()).toMatchObject({ bonus: 3000, testPacks: 3 });
    expect(await store.grantTestPack(alice, alice, 1000, 3, new Date("2026-12-01T00:00:00Z"))).toBe(true);
  });
});

describe("web searches", () => {
  it("allow the run's searches while it runs; failed ones do not count and take no credits", async () => {
    const claimed = await claim(await open(), { route: { key: "*/ask", arm: "default", model: "gpt-6.1-terra", effort: "low", searches: 2 } });
    if (typeof claimed === "string") throw new Error(claimed);
    const runId = claimed.run.id;
    const outcome = (result: "ok" | "failed") => ({
      provider: "parallel", fallback: false, outcome: result, results: 3, ms: 900, costUsd: 0.001, points: 15, error: null,
    });
    const first = await store.claimSearch(runId, alice, t0);
    if (typeof first === "string") throw new Error(first);
    await store.finishSearch(first, runId, outcome("failed"));
    for (let index = 0; index < 2; index++) {
      const search = await store.claimSearch(runId, alice, t0);
      if (typeof search === "string") throw new Error(search);
      await store.finishSearch(search, runId, outcome("ok"));
    }
    expect(await store.claimSearch(runId, alice, t0)).toBe("busy");
    expect(await store.claimSearch(runId, bob, t0)).toBe("state");
    expect(await store.claimSearch(runId, alice, later(11))).toBe("state");
    expect(await env.DB.prepare("SELECT web_searches, points FROM runs").first()).toEqual({ web_searches: 2, points: 30 });
    expect(await open()).toMatchObject({ used: 30 });
  });

  it("allow own-key searches within the day's searches and credits", async () => {
    const wallet = await open(t0, { limit: 20 });
    const input = { accountId: alice, wallet, pool: "free" as const, now: t0, daily: 2, poolUsd: 5 };
    const first = await store.claimByokSearch(input);
    if (typeof first === "string") throw new Error(first);
    await store.finishSearch(first, null, { provider: "brave", fallback: false, outcome: "ok", results: 3, ms: 900, costUsd: 0.005, points: 15, error: null });
    const second = await store.claimByokSearch(input);
    if (typeof second === "string") throw new Error(second);
    await store.finishSearch(second, null, { provider: "brave", fallback: false, outcome: "ok", results: 3, ms: 900, costUsd: 0.005, points: 15, error: null });
    expect(await store.claimByokSearch(input)).toBe("busy");
    expect(await store.claimByokSearch({ ...input, daily: 5 })).toBe("quota");
    expect(await open()).toMatchObject({ used: 30, today: 30 });
  });
});

describe("feedback", () => {
  it("keeps the day's transcripts per account", async () => {
    const input = { accountId: alice, runId: nextId(), note: null, transcript: "{}", now: t0, daily: 2 };
    expect(await store.addFeedback(input)).toBe(true);
    expect(await store.addFeedback(input)).toBe(true);
    expect(await store.addFeedback(input)).toBe(false);
    expect(await store.addFeedback({ ...input, accountId: bob })).toBe(true);
  });
});

describe("config", () => {
  it("reads every valve with its type, the current rules and the models", async () => {
    await setValve("paused", "brief");
    const config = await store.config();
    expect(config).toMatchObject({ paused: "brief", pool_free_usd: 5, promised_multiple: 10, search_provider: "parallel", search_multiplier: 1, version: BASE_VERSION });
    expect(config.policy).toMatchObject({ cycleDays: 30, pack: 1000, runMax: 200, callsMax: 16 });
    expect(config.policy.plans.free.allowance).toBe(200);
    expect(config.policy.plans.pro.allowance).toBe(2000);
    expect(config.policy.routes["*/ask"]).toEqual([{ name: "default", weight: 1, model: "gpt-6.1-terra", effort: "low", searches: 2 }]);
    expect(config.models.get("gpt-6.1-terra")).toMatchObject({ provider: "openai", input_usd: 1, multiplier: 1.5 });
  });
});
