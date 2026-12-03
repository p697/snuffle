// The account, test-pack, stop, search and feedback endpoints against the local D1 and scripted search providers.
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { route } from "../src/routes.ts";
import { normalize } from "../src/search.ts";
import { answerEvents, appTransaction, type Harness, harness, pack, proLifetime, readEvents, resetDb, setConfig, sse, toolCallEvents } from "./fixtures.ts";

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

/** A question with a model call behind it, so its searches are official. */
async function running(h: Harness) {
  const questionId = nextId();
  const response = await post(h, "/api/v1/ask/model", {
    questionId, appTransaction: null, entitlement: null, protocol: "responses",
    request: { input: [{ role: "user", content: "How do we compare?" }] },
  });
  await response.text();
  await h.settle();
  return questionId;
}

const searches = () => env.DB.prepare("SELECT * FROM searches ORDER BY id").all<any>().then((result) => result.results);

beforeEach(resetDb);

describe("account", () => {
  it("notes the Pro purchase with the account, redeems packs and reports the month", async () => {
    const h = harness(undefined, { now: () => new Date("2026-11-20T12:00:00Z") });
    const response = await post(h, "/api/v1/ask/account", {
      appTransaction: await appTransaction("705000000000003"),
      entitlement: await proLifetime(),
      packs: [await pack("4000000001"), "a.b.c"],
    });
    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({
      plan: "lifetime",
      allowance: { used: 0, limit: 50, resetsAt: "2026-12-01T00:00:00Z" },
      packs: { left: 20 },
      redeemed: ["4000000001"],
      official: { protocol: "responses" },
    });
    const purchase = await env.DB.prepare("SELECT account_id, product_id FROM purchases").first();
    expect(purchase).toEqual({ account_id: "705000000000003", product_id: "ai.snuffle.pro.lifetime" });
  });

  it("hands out test packs within the month's limit, and 404s while they are off", async () => {
    const h = harness();
    await setConfig("test_packs_per_month", 1);
    const first = await post(h, "/api/v1/ask/test-pack", { appTransaction: null, entitlement: null });
    expect(await first.json()).toMatchObject({ packs: { left: 20 }, testPacks: { left: 0 } });
    expect((await post(h, "/api/v1/ask/test-pack", { appTransaction: null, entitlement: null })).status).toBe(429);
    await setConfig("test_packs_per_month", 0);
    expect((await post(h, "/api/v1/ask/test-pack", { appTransaction: null, entitlement: null })).status).toBe(404);
  });

  it("gives a stopped question's unit back", async () => {
    const h = providers();
    const questionId = await running(h);
    const response = await post(h, "/api/v1/ask/stop", { questionId, appTransaction: null, entitlement: null });
    expect(await response.json()).toMatchObject({ trial: { used: 0 } });
  });
});

describe("web search", () => {
  it("answers official searches from Parallel, normalized, and books them on the question", async () => {
    const h = providers();
    const questionId = await running(h);
    const response = await post(h, "/api/v1/ask/search", { questionId, appTransaction: null, entitlement: null, query: "  saas benchmarks ", byok: false });
    expect(response.status).toBe(200);
    const { results } = await response.json<{ results: any[] }>();
    expect(results).toEqual([
      { title: "A", url: "https://example.com/a", text: "Alpha\nmore" },
      { title: "B", url: "https://example.org/b", text: "x".repeat(4000) },
    ]);
    const sent = h.sent.find((request) => request.url.includes("parallel.ai"))!;
    expect(sent.headers["x-api-key"]).toBe("test-parallel");
    expect(sent.body).toMatchObject({ mode: "fast", objective: "saas benchmarks", search_queries: ["saas benchmarks"] });
    expect(await searches()).toMatchObject([{ question_id: questionId, byok: 0, provider: "parallel", fallback: 0, outcome: "ok", results: 2, cost_usd: 0.001 }]);
    const question = await env.DB.prepare("SELECT web_searches, cost_usd FROM questions WHERE question_id = ?").bind(questionId).first<any>();
    expect(question.web_searches).toBe(1);
    expect(JSON.stringify(h.logs)).not.toContain("saas");
  });

  it("falls back to Brave once, and is unavailable when both fail", async () => {
    const h = providers({ parallel: 500 });
    const questionId = await running(h);
    const response = await post(h, "/api/v1/ask/search", { questionId, appTransaction: null, entitlement: null, query: "benchmarks", byok: false });
    expect(await response.json()).toEqual({ results: [{ title: "C", url: "https://brave.example/c", text: "Gamma" }] });

    const down = providers({ parallel: 500, brave: 502 });
    const other = await running(down);
    const failed = await post(down, "/api/v1/ask/search", { questionId: other, appTransaction: null, entitlement: null, query: "benchmarks", byok: false });
    expect(failed.status).toBe(503);
    expect((await searches()).map((row) => [row.provider, row.fallback, row.outcome, row.error])).toEqual([
      ["brave", 1, "ok", "parallel_500"],
      ["brave", 0, "failed", "parallel_500,brave_502"],
    ]);
  });

  it("uses Brave alone when it is the search provider", async () => {
    await setConfig("search_provider", "brave");
    const h = providers();
    const questionId = await running(h);
    await post(h, "/api/v1/ask/search", { questionId, appTransaction: null, entitlement: null, query: "benchmarks", byok: false });
    expect(h.sent.some((request) => request.url.includes("parallel.ai"))).toBe(false);
    expect((await searches())[0]).toMatchObject({ provider: "brave", cost_usd: 0.005 });
  });

  it("refuses official searches outside a running question, and own-key searches without Pro", async () => {
    const h = providers();
    const notRunning = await post(h, "/api/v1/ask/search", { questionId: nextId(), appTransaction: null, entitlement: null, query: "benchmarks", byok: false });
    expect(notRunning.status).toBe(409);
    const free = await post(h, "/api/v1/ask/search", { questionId: nextId(), appTransaction: null, entitlement: null, query: "benchmarks", byok: true });
    expect(free.status).toBe(402);
    expect(await free.json()).toMatchObject({ code: "pro" });
    const pro = await post(h, "/api/v1/ask/search", { questionId: nextId(), appTransaction: null, entitlement: await proLifetime(), query: "benchmarks", byok: true });
    expect(pro.status).toBe(200);
    expect((await searches()).at(-1)).toMatchObject({ byok: 1, question_id: null });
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
    await setConfig("feedback_daily", 1);
    const h = harness();
    const transcript = { question: "为什么新增少了？", context: "{}", model: "official", steps: [], answer: "Android 少了。" };
    const body = { appTransaction: null, questionId: nextId(), note: "  数字不对 ", transcript };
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
    await setConfig("min_build", 301);
    const response = await post(harness(), "/api/v1/ask/account", { appTransaction: null, entitlement: null });
    expect(response.status).toBe(426);
  });
});

it("an answered question reports the account in snuffle.done", async () => {
  const h = harness(() => sse(answerEvents('{"answer":"ok"}')));
  const response = await post(h, "/api/v1/ask/model", {
    questionId: nextId(), appTransaction: null, entitlement: null, protocol: "responses", request: { input: [] },
  });
  const events = await readEvents(response);
  await h.settle();
  expect(events.at(-1)![1].account.trial.used).toBe(1);
});
