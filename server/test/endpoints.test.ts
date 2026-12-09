// The account, test-pack, stop, search and feedback endpoints against the local D1 and scripted search providers.
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { route } from "../src/routes.ts";
import { normalize } from "../src/search.ts";
import {
  answerEvents,
  appTransaction,
  type Harness,
  harness,
  pack,
  proLifetime,
  publishRules,
  readEvents,
  resetDb,
  setValve,
  sse,
  toolCallEvents,
} from "./fixtures.ts";

const INSTALL = "0f1e2d3c-4b5a-4968-8776-655443322110";
let counter = 0;
const nextId = () => `30000000-0000-4000-8000-${String(++counter).padStart(12, "0")}`;

function post(h: Harness, path: string, body: Record<string, unknown>) {
  return route(
    new Request(`https://snuffle.ai${path}`, {
      method: "POST",
      headers: { "content-type": "application/json", "x-snuffle-install": INSTALL, "x-snuffle-build": "300" },
      body: JSON.stringify(body),
    }),
    h.deps,
  );
}

const parallelReply = {
  results: [
    { url: "https://example.com/a", title: "A", excerpts: ["Alpha", "more"] },
    { url: "https://example.com/a", title: "A again", excerpts: ["dup"] },
    { url: "http://127.0.0.1/admin", title: "local", excerpts: ["no"] },
    { url: "https://example.org/b", title: "B", excerpts: ["x".repeat(5000)] },
  ],
};
const braveReply = { grounding: { generic: [{ url: "https://brave.example/c", title: "C", snippets: ["Gamma"] }] } };

/** Providers: OpenAI asks for a web search; Parallel and Brave answer as `search` says. */
function providers(search: { parallel?: number; brave?: number } = {}) {
  return harness((sent) => {
    if (sent.url.includes("parallel.ai")) return Response.json(parallelReply, { status: search.parallel ?? 200 });
    if (sent.url.includes("brave.com")) return Response.json(braveReply, { status: search.brave ?? 200 });
    return sse(toolCallEvents([{ id: "c1", name: "web_search", arguments: { query: "benchmarks" } }]));
  });
}

/** A run with a model call behind it, so its searches are official. */
async function running(h: Harness) {
  const runId = nextId();
  const response = await post(h, "/api/v1/ask/model", {
    runId, appTransaction: null, entitlement: null, protocol: "responses",
    request: { input: [{ role: "user", content: "How do we compare?" }] },
  });
  await response.text();
  await h.settle();
  return runId;
}

const searches = () => env.DB.prepare("SELECT * FROM calls WHERE kind = 'search' ORDER BY id").all<any>().then((result) => result.results);
const signed = { appTransaction: null, entitlement: null };

beforeEach(resetDb);

describe("account", () => {
  it("notes the Pro purchase, redeems packs and reports the cycle in credits", async () => {
    const h = harness(undefined, { now: () => new Date("2026-11-20T12:00:00Z") });
    const response = await post(h, "/api/v1/ask/account", {
      appTransaction: await appTransaction("705000000000003"),
      entitlement: await proLifetime(),
      packs: [await pack("4000000001"), "a.b.c"],
      dayStart: "2026-11-20T08:00:00+08:00",
    });
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({
      plan: "lifetime",
      credits: { left: 2000, allowance: 2000, today: 0, bonus: 1000, pack: 1000 },
      resetsAt: "2026-12-20T12:00:00Z",
      cycleDays: 30,
      state: "ok",
      proMultiple: 10,
      freeAllowance: 200,
      proAllowance: 2000,
      features: {
        ask: { protocol: "responses", arm: "default", searches: 2 },
        brief: { protocol: expect.toBeOneOf(["responses", null]), arm: expect.toBeOneOf(["rules", "luna"]), searches: 0 },
        weekly: { protocol: "responses", arm: "default", searches: 0 },
        watch: { protocol: null, arm: "rules", searches: 0 },
        task_ask: { protocol: "responses", arm: "default", searches: 2 },
      },
      tasks: 10,
      freeTasks: 1,
      proTasks: 10,
      byok: true,
      testPacks: { left: 3 },
      redeemed: ["4000000001"],
    });
    expect(await env.DB.prepare("SELECT environment FROM accounts").first("environment")).toBe("Xcode");
    const purchase = await env.DB.prepare("SELECT account_id, product_id FROM purchases").first();
    expect(purchase).toEqual({ account_id: "705000000000003", product_id: "ai.snuffle.pro.lifetime" });
  });

  it("gives the free plan its features only, and what the paywall promises", async () => {
    await setValve("promised_multiple", 12);
    const account = await (await post(harness(), "/api/v1/ask/account", signed)).json<any>();
    expect(account).toMatchObject({ plan: "free", proMultiple: 12, tasks: 1, freeTasks: 1, proTasks: 10, byok: false, state: "ok" });
    expect(Object.keys(account.features).sort()).toEqual(["ask", "brief"]);
  });

  it("follows the admin's override of the allowance", async () => {
    const h = harness();
    await post(h, "/api/v1/ask/account", signed);
    await env.DB.prepare("UPDATE accounts SET allowance_override = 0").run();
    expect(await (await post(h, "/api/v1/ask/account", signed)).json()).toMatchObject({ credits: { left: 0, allowance: 0 }, state: "out" });
    expect(await env.DB.prepare("SELECT limit_points FROM periods").first()).toEqual({ limit_points: 0 });
  });

  it("hands out test packs within the month's limit, and 404s while they are off", async () => {
    const h = harness();
    await setValve("test_packs_per_month", 1);
    const first = await post(h, "/api/v1/ask/test-pack", signed);
    expect(await first.json()).toMatchObject({ credits: { bonus: 1000 }, testPacks: { left: 0 } });
    expect((await post(h, "/api/v1/ask/test-pack", signed)).status).toBe(429);
    await setValve("test_packs_per_month", 0);
    expect((await post(h, "/api/v1/ask/test-pack", signed)).status).toBe(404);
  });

  it("stops a run, which keeps what it used", async () => {
    const h = providers();
    const runId = await running(h);
    const response = await post(h, "/api/v1/ask/stop", { runId, ...signed });
    expect(await response.json()).toMatchObject({ credits: { left: 196 } });
    expect(await env.DB.prepare("SELECT status FROM runs").first()).toEqual({ status: "stopped" });
  });

  it("takes 👍 and 👎 on the account's own runs", async () => {
    const h = providers();
    const runId = await running(h);
    expect((await post(h, "/api/v1/ask/rate", { runId, rating: -1, ...signed })).status).toBe(204);
    expect(await env.DB.prepare("SELECT rating FROM runs").first()).toEqual({ rating: -1 });
    expect((await post(h, "/api/v1/ask/rate", { runId: nextId(), rating: 1, ...signed })).status).toBe(404);
    expect((await post(h, "/api/v1/ask/rate", { runId, rating: 2, ...signed })).status).toBe(400);
  });
});

describe("web search", () => {
  it("answers official searches from Parallel, normalized, and charges them on the run", async () => {
    const h = providers();
    const runId = await running(h);
    const response = await post(h, "/api/v1/ask/search", { runId, ...signed, query: "  saas benchmarks ", byok: false });
    expect(response.status).toBe(200);
    const { results } = await response.json<{ results: any[] }>();
    expect(results).toEqual([
      { title: "A", url: "https://example.com/a", text: "Alpha\nmore" },
      { title: "B", url: "https://example.org/b", text: "x".repeat(4000) },
    ]);
    const sent = h.sent.find((request) => request.url.includes("parallel.ai"))!;
    expect(sent.headers["x-api-key"]).toBe("test-parallel");
    expect(sent.body).toMatchObject({ mode: "fast", objective: "saas benchmarks", search_queries: ["saas benchmarks"] });
    expect(await searches()).toMatchObject([{ run_id: runId, model: "parallel", fallback: 0, outcome: "ok", results: 2, cost_usd: 0.001, points: 1 }]);
    const run = await env.DB.prepare("SELECT web_searches, points FROM runs WHERE id = ?").bind(runId).first<any>();
    expect(run).toEqual({ web_searches: 1, points: expect.closeTo(3.83 + 1, 8) });
    expect(JSON.stringify(h.logs)).not.toContain("saas");
  });

  it("falls back to Brave once, at Brave's price, and is unavailable when both fail, taking no credits", async () => {
    const h = providers({ parallel: 500 });
    const runId = await running(h);
    const response = await post(h, "/api/v1/ask/search", { runId, ...signed, query: "benchmarks", byok: false });
    expect(await response.json()).toEqual({ results: [{ title: "C", url: "https://brave.example/c", text: "Gamma" }] });

    const down = providers({ parallel: 500, brave: 502 });
    const other = await running(down);
    const failed = await post(down, "/api/v1/ask/search", { runId: other, ...signed, query: "benchmarks", byok: false });
    expect(failed.status).toBe(503);
    expect((await searches()).map((row) => [row.model, row.fallback, row.outcome, row.error, row.points])).toEqual([
      ["brave", 1, "ok", "parallel_500", 5],
      ["brave", 0, "failed", "parallel_500,brave_502", 0],
    ]);
  });

  it("uses Brave alone when it is the search provider, at the search multiplier", async () => {
    await setValve("search_provider", "brave");
    await setValve("search_multiplier", 2);
    const h = providers();
    const runId = await running(h);
    await post(h, "/api/v1/ask/search", { runId, ...signed, query: "benchmarks", byok: false });
    expect(h.sent.some((request) => request.url.includes("parallel.ai"))).toBe(false);
    expect((await searches())[0]).toMatchObject({ model: "brave", cost_usd: 0.005, points: 10 });
  });

  it("allows the route's searches per run", async () => {
    await publishRules((rules) => {
      rules.routes["*/ask"][0].searches = 1;
    });
    const h = providers();
    const runId = await running(h);
    expect((await post(h, "/api/v1/ask/search", { runId, ...signed, query: "benchmarks", byok: false })).status).toBe(200);
    expect((await post(h, "/api/v1/ask/search", { runId, ...signed, query: "benchmarks", byok: false })).status).toBe(429);
  });

  it("refuses official searches outside a running run, and own-key searches on plans without them", async () => {
    const h = providers();
    const notRunning = await post(h, "/api/v1/ask/search", { runId: nextId(), ...signed, query: "benchmarks", byok: false });
    expect(notRunning.status).toBe(409);
    const free = await post(h, "/api/v1/ask/search", { ...signed, query: "benchmarks", byok: true });
    expect(free.status).toBe(402);
    expect(await free.json()).toMatchObject({ code: "plan" });
    const pro = await post(h, "/api/v1/ask/search", { appTransaction: await appTransaction(), entitlement: await proLifetime(), query: "benchmarks", byok: true });
    expect(pro.status).toBe(200);
    expect((await searches()).at(-1)).toMatchObject({ run_id: null, points: 1, pool: "paid" });
  });

  it("keeps public http(s) pages only", () => {
    expect(normalize([
      { url: "ftp://example.com/x", title: "", text: "t" },
      { url: "https://user:pass@example.com/", title: "", text: "t" },
      { url: "https://localhost/", title: "", text: "t" },
      { url: "https://[::1]/", title: "", text: "t" },
      { url: "https://example.com/ok", title: null, text: " t " },
    ])).toEqual([{ title: "example.com", url: "https://example.com/ok", text: "t" }]);
  });
});

describe("feedback", () => {
  it("keeps the transcript the person sent, within the daily limit and size", async () => {
    await setValve("feedback_daily", 1);
    const h = harness();
    const transcript = { question: "为什么新增少了？", context: "{}", model: "official", steps: [], answer: "Android 少了。" };
    const body = { appTransaction: null, runId: nextId(), note: "  数字不对 ", transcript };
    expect((await post(h, "/api/v1/ask/feedback", body)).status).toBe(204);
    expect(await env.DB.prepare("SELECT note, transcript FROM feedback").first()).toEqual({ note: "数字不对", transcript: JSON.stringify(transcript) });
    expect((await post(h, "/api/v1/ask/feedback", body)).status).toBe(429);
    expect(JSON.stringify(h.logs)).not.toContain("新增");

    const large = await post(h, "/api/v1/ask/feedback", { ...body, transcript: { answer: "x".repeat(300_000) } });
    expect(large.status).toBe(400);
  });
});

describe("requests", () => {
  it("are logged as metadata, one line each", async () => {
    const h = harness();
    await post(h, "/api/v1/ask/account", { appTransaction: null, entitlement: null });
    expect(h.logs.filter((log) => log.event === "request")).toEqual([
      { event: "request", path: "/api/v1/ask/account", status: 200, ms: expect.any(Number), build: 300 },
    ]);
  });

  it("answer old builds with 426", async () => {
    await setValve("min_build", 301);
    const response = await post(harness(), "/api/v1/ask/account", { appTransaction: null, entitlement: null });
    expect(response.status).toBe(426);
  });
});

it("an answered run reports the account in snuffle.done", async () => {
  const h = harness(() => sse(answerEvents('{"answer":"ok"}')));
  const response = await post(h, "/api/v1/ask/model", {
    runId: nextId(), ...signed, protocol: "responses", request: { input: [] },
  });
  const events = await readEvents(response);
  await h.settle();
  expect(events.at(-1)![1].account.credits.left).toBe(196);
});
