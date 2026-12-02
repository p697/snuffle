// The ask flow end to end through the router, with the local D1 and a scripted OpenAI stream.
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { utf8 } from "../src/bytes.ts";
import { route } from "../src/routes.ts";
import {
  answerEvents,
  assertion,
  attest,
  b64,
  harness,
  makeAttestChain,
  pack,
  proYearly,
  readEvents,
  resetDb,
  setConfig,
  sse,
  toolCallEvents,
} from "./fixtures.ts";

const install = "0f1e2d3c-4b5a-4968-8776-655443322110";
const questionId = "6b2b6e8a-0b4e-4f7a-9c1d-5e0b6b5d1a01";
const context = JSON.stringify({
  now: "2026-11-20T12:00:00Z",
  projects: [{
    id: "5f2c9a1e",
    name: "Demo",
    timeZone: "Asia/Shanghai",
    currency: "USD",
    sources: ["posthog"],
    notConnected: ["revenueCat"],
    numbers: [{ metric: "new_users_7d", label: "7 日新增", value: 58, previous: 94, against: "previous 7 days" }],
  }],
});
const startBody = {
  questionId,
  entitlement: null,
  toolset: 1,
  question: "Demo 7 日新增为什么跌了？",
  history: [{ question: "上周怎么样？", answer: "还行。" }],
  context,
  locale: "zh-Hans",
  timeZone: "Asia/Shanghai",
};
const answer = {
  answer: '主要是 Android 少了。\n\n- Android 7 日新增 12[1]，上 7 天 41\n- "iOS" 持平 \\ 😀',
  cards: [{
    label: "Android 7 日新增", value: 12, format: "count", currency: null, previous: 41, previousLabel: "上 7 天",
    note: null, source: "posthog", callId: "call_1",
  }],
  followUps: ["iOS 正常吗？"],
  links: [],
};
const windowCall = {
  id: "call_1",
  name: "metric_window",
  arguments: {
    project: "5f2c9a1e", metric: "new_users", event: null, count: null, window: "last_7_days", from: null, to: null,
    breakdown: "platform", platform: null,
  },
};

function post(path: string, body: unknown, headers: Record<string, string> = {}) {
  return new Request(`https://snuffle.ai${path}`, {
    method: "POST",
    headers: { "content-type": "application/json", "x-snuffle-install": install, "x-snuffle-build": "10", ...headers },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

const question = () => env.DB.prepare("SELECT * FROM questions WHERE question_id = ?").bind(questionId).first<any>();
const deltas = (events: [string, any][]) => events.filter(([name]) => name === "delta").map(([, data]) => data.text).join("");
const names = (events: [string, any][]) => [...new Set(events.map(([name]) => name))];

beforeEach(resetDb);

describe("asking", () => {
  it("runs tools on the phone, then streams the answer and charges once", async () => {
    const test = harness((_body, attempt) => sse(attempt === 1 ? toolCallEvents([windowCall]) : answerEvents(answer)));

    const first = await route(post("/api/v1/ask", startBody), test.deps);
    expect(first.status).toBe(200);
    expect(first.headers.get("content-type")).toContain("text/event-stream");
    const started = await readEvents(first);
    await test.settle();
    expect(names(started)).toEqual(["progress", "tools"]);
    const tools = started.at(-1)![1];
    expect(tools.calls).toEqual([{
      id: "call_1",
      name: "metric_window",
      arguments: { project: "5f2c9a1e", metric: "new_users", window: "last_7_days", breakdown: "platform" },
    }]);

    const request = test.calls[0];
    expect(request).toMatchObject({
      model: "gpt-6.1-terra",
      reasoning: { effort: "low" },
      store: false,
      stream: true,
      include: ["reasoning.encrypted_content"],
      tool_choice: "auto",
      max_tool_calls: 2,
      text: { format: { type: "json_schema", name: "answer", strict: true } },
    });
    expect(request.tools.map((tool: any) => tool.name ?? tool.type)).toEqual([
      "events", "metric_daily", "metric_window", "retention", "funnel", "traffic_sources", "revenue", "reviews", "web_search",
    ]);
    expect(request.input.slice(0, 2)).toEqual([{ role: "user", content: "上周怎么样？" }, { role: "assistant", content: "还行。" }]);
    expect(request.input[2].content[0].text).toBe(`<context>\n${context}\n</context>`);
    expect(request.input[2].content.at(-1).text).toBe(startBody.question);
    expect(await question()).toMatchObject({ status: "running", steps: 1, tool_calls: 1, source: "trial", locale: "zh-Hans" });

    const output = JSON.stringify({ total: { current: 58, previous: 94 }, rows: [{ value: "android", current: 12, previous: 41 }] });
    const second = await route(post("/api/v1/ask", {
      questionId, entitlement: null, toolset: 1, state: tools.state, outputs: [{ callId: "call_1", output }],
    }), test.deps);
    const finished = await readEvents(second);
    await test.settle();
    expect(names(finished)).toEqual(["progress", "delta", "answer", "done"]);
    expect(deltas(finished)).toBe(answer.answer);
    expect(finished.find(([name]) => name === "answer")![1]).toEqual(answer);
    expect(finished.at(-1)![1].account).toMatchObject({ plan: "free", trial: { used: 1, limit: 5 }, state: "ok", level: 0.8 });

    // The second call carries the first call's encrypted reasoning, its function call and the phone's output.
    const input = test.calls[1].input;
    expect(input).toContainEqual(expect.objectContaining({ type: "reasoning", encrypted_content: "enc-rs_tools" }));
    expect(input).toContainEqual(expect.objectContaining({ type: "function_call", call_id: "call_1" }));
    expect(input.at(-1)).toEqual({ type: "function_call_output", call_id: "call_1", output });

    const row = await question();
    expect(row).toMatchObject({ status: "answered", steps: 2, input_tokens: 4000, cached_tokens: 2000, output_tokens: 600 });
    // 2 × (1,000 uncached × $1 + 1,000 cached × $0.05 + 300 output × $5) per million
    expect(row.cost_usd).toBeCloseTo(0.0051, 6);
    expect(row.latency_ms).toBeGreaterThanOrEqual(0);
    const spend = await env.DB.prepare("SELECT cost_usd FROM daily_spend").first<{ cost_usd: number }>();
    expect(spend?.cost_usd).toBeCloseTo(0.0051, 6);
    expect(JSON.stringify(row)).not.toContain("Android"); // no text is stored

    const again = await route(post("/api/v1/ask", {
      questionId, entitlement: null, toolset: 1, state: tools.state, outputs: [{ callId: "call_1", output }],
    }), test.deps);
    expect(again.status).toBe(409);
    expect(await again.json()).toMatchObject({ code: "state" });
  });

  it("answers from the context alone when it can", async () => {
    const test = harness(() => sse(answerEvents(answer, { piece: 3 }), 11));
    const events = await readEvents(await route(post("/api/v1/ask", startBody), test.deps));
    await test.settle();
    expect(names(events)).toEqual(["progress", "delta", "answer", "done"]);
    expect(deltas(events)).toBe(answer.answer);
    expect(events.at(-1)![1].account.trial).toEqual({ used: 1, limit: 5 });
    expect(test.calls).toHaveLength(1);
  });

  it("repeats the last progress only while nothing else was sent for a while", async () => {
    const chunks = answerEvents(answer).map((event) => utf8(`event: ${event.type}\ndata: ${JSON.stringify(event)}\n\n`));
    const test = harness(() =>
      new Response(
        new ReadableStream({
          async start(controller) {
            await new Promise((resolve) => setTimeout(resolve, 150)); // the model thinks in silence
            for (const chunk of chunks) controller.enqueue(chunk);
            controller.close();
          },
        }),
        { headers: { "content-type": "text/event-stream" } },
      ), { keepaliveMs: 30 });
    const events = await readEvents(await route(post("/api/v1/ask", startBody), test.deps));
    await test.settle();
    const firstDelta = events.findIndex(([name]) => name === "delta");
    expect(firstDelta).toBeGreaterThanOrEqual(3);
    expect(events.slice(0, firstDelta).every(([name, data]) => name === "progress" && data.kind === "thinking")).toBe(true);
    expect(names(events.slice(firstDelta))).toEqual(["delta", "answer", "done"]);
  });

  it("relays web searches as progress, caps them, and cites their pages", async () => {
    const search = { type: "web_search_call", id: "ws_1", status: "completed", action: { type: "search", query: "indie app D7 retention" } };
    const test = harness((_body, attempt) =>
      sse(attempt === 1
        ? toolCallEvents([windowCall], [search])
        : answerEvents(answer, { annotations: [{ type: "url_citation", url: "https://example.com/report", title: "Report" }] }))
    );
    const started = await readEvents(await route(post("/api/v1/ask", startBody), test.deps));
    expect(started).toContainEqual(["progress", { kind: "searching", query: "indie app D7 retention" }]);
    await test.settle();
    // One more search is allowed; then the tool is gone. The sixth call may not use tools at all.
    await env.DB.prepare("UPDATE questions SET web_searches = 2, steps = 5").run();
    const tools = started.at(-1)![1];
    const finished = await readEvents(await route(post("/api/v1/ask", {
      questionId, entitlement: null, toolset: 1, state: tools.state, outputs: [{ callId: "call_1", output: "{}" }],
    }), test.deps));
    await test.settle();
    expect(test.calls[0].max_tool_calls).toBe(2);
    expect(test.calls[1]).toMatchObject({ tool_choice: "none" });
    expect(test.calls[1].max_tool_calls).toBeUndefined();
    expect(test.calls[1].tools.some((tool: any) => tool.type === "web_search")).toBe(false);
    expect(finished.find(([name]) => name === "answer")![1].links).toEqual([{ title: "Report", url: "https://example.com/report" }]);
    expect((await question()).cost_usd).toBeCloseTo(0.0051 + 0.01, 6);
  });

  it("hands at most 8 calls to the phone and answers the rest itself", async () => {
    const calls = Array.from({ length: 10 }, (_, index) => ({ ...windowCall, id: `call_${index}` }));
    const test = harness((_body, attempt) => sse(attempt === 1 ? toolCallEvents(calls) : answerEvents(answer)));
    const tools = (await readEvents(await route(post("/api/v1/ask", startBody), test.deps))).at(-1)![1];
    await test.settle();
    expect(tools.calls.map((call: any) => call.id)).toEqual(calls.slice(0, 8).map((call) => call.id));
    const outputs = tools.calls.map((call: any) => ({ callId: call.id, output: "{}" }));
    const wrong = await route(post("/api/v1/ask", { questionId, entitlement: null, toolset: 1, state: tools.state, outputs: outputs.slice(1) }), test.deps);
    expect(await wrong.json()).toMatchObject({ code: "state" });
    const events = await readEvents(await route(post("/api/v1/ask", { questionId, entitlement: null, toolset: 1, state: tools.state, outputs }), test.deps));
    await test.settle();
    expect(names(events)).toContain("done");
    expect(test.calls[1].input.filter((item: any) => item.type === "function_call_output")).toHaveLength(10);
  });
});

describe("failures", () => {
  it("retries once when the connection drops before any answer text", async () => {
    const test = harness((_body, attempt) => {
      if (attempt === 1) throw new TypeError("network connection lost");
      return sse(answerEvents(answer));
    });
    const events = await readEvents(await route(post("/api/v1/ask", startBody), test.deps));
    await test.settle();
    expect(names(events)).toContain("done");
    expect(test.calls).toHaveLength(2);
  });

  it("reports a failed model call, gives the unit back, and a retry continues the question", async () => {
    let healthy = false;
    const test = harness(() => {
      if (!healthy) return new Response("upstream down", { status: 503 });
      return sse(answerEvents(answer));
    });
    const failed = await readEvents(await route(post("/api/v1/ask", startBody), test.deps));
    await test.settle();
    expect(failed.at(-1)).toEqual(["error", { code: "model", message: "the model call failed; try again" }]);
    expect(test.calls).toHaveLength(2); // one retry on a 5xx
    expect(await question()).toMatchObject({ status: "failed", error: "model", steps: 1 });
    const account = await route(post("/api/v1/ask/account", { entitlement: null, packs: [] }), test.deps);
    expect((await account.json<any>()).trial.used).toBe(0);

    healthy = true;
    const retried = await readEvents(await route(post("/api/v1/ask", startBody), test.deps));
    await test.settle();
    expect(retried.at(-1)![1].account.trial.used).toBe(1);
    expect(await question()).toMatchObject({ status: "answered", steps: 2, error: null });
  });

  it("does not retry once answer text was relayed", async () => {
    const events = answerEvents(answer);
    const test = harness(() => sse(events.slice(0, events.length - 3))); // cut before completion
    const result = await readEvents(await route(post("/api/v1/ask", startBody), test.deps));
    await test.settle();
    expect(names(result)).toEqual(["progress", "delta", "error"]);
    expect(test.calls).toHaveLength(1);
    expect((await question()).cost_usd).toBeGreaterThan(0); // the estimate of what the call used
  });

  it("an answer that is not the agreed JSON is a model error", async () => {
    const test = harness(() =>
      sse([{ type: "response.completed", response: { status: "completed", output: [{ type: "message", content: [{ type: "output_text", text: "plain text" }] }], usage: {} } }])
    );
    const events = await readEvents(await route(post("/api/v1/ask", startBody), test.deps));
    await test.settle();
    expect(events.at(-1)![0]).toBe("error");
  });

  it("stops without charging when the app closes the stream", async () => {
    const test = harness(() =>
      new Response(
        new ReadableStream({
          start(controller) {
            const item = { type: "reasoning", id: "rs_1" };
            controller.enqueue(utf8(`data: ${JSON.stringify({ type: "response.output_item.added", output_index: 0, item })}\n\n`));
          },
          // …and then the model thinks forever.
        }),
        { headers: { "content-type": "text/event-stream" } },
      )
    );
    const response = await route(post("/api/v1/ask", startBody), test.deps);
    const reader = response.body!.getReader();
    await reader.read();
    await reader.cancel();
    await test.settle();
    const row = await question();
    expect(row).toMatchObject({ status: "stopped", error: "stopped" });
    expect(row.cost_usd).toBeGreaterThan(0);
    const account = await route(post("/api/v1/ask/account", { entitlement: null }), test.deps);
    expect((await account.json<any>()).trial.used).toBe(0);
  });

  it("stops between steps when the app says so, only for its own running question", async () => {
    const test = harness(() => sse(toolCallEvents([windowCall])));
    await readEvents(await route(post("/api/v1/ask", startBody), test.deps));
    await test.settle();
    const stop = (headers: Record<string, string> = {}) =>
      route(post("/api/v1/ask/stop", { questionId, entitlement: null }, headers), test.deps);

    // Another install cannot stop it; the question still holds its unit.
    const elsewhere = await stop({ "x-snuffle-install": "00000000-0000-4000-8000-00000000000b" });
    expect(elsewhere.status).toBe(200);
    expect(await question()).toMatchObject({ status: "running" });

    const stopped = await stop();
    expect(await stopped.json()).toMatchObject({ plan: "free", trial: { used: 0, limit: 5 } });
    expect(await question()).toMatchObject({ status: "stopped", error: "stopped" });
    expect((await stop()).status).toBe(200); // again: nothing changes
    expect((await route(post("/api/v1/ask/stop", { questionId: "nope" }), test.deps)).status).toBe(400);
  });
});

describe("test packs", () => {
  it("credits a free pack that the next question uses, within the monthly limit", async () => {
    const test = harness(() => sse(answerEvents(answer)));
    const take = () => route(post("/api/v1/ask/test-pack", { entitlement: null }), test.deps);
    const first = await take();
    expect(first.status).toBe(200);
    expect(await first.json()).toMatchObject({ plan: "free", packs: { left: 100 }, testPacks: { left: 2 } });
    await take();
    await take();
    const over = await take();
    expect([over.status, (await over.json<any>()).code]).toEqual([429, "busy"]);
    const account = await route(post("/api/v1/ask/account", { entitlement: null, packs: [] }), test.deps);
    expect(await account.json()).toMatchObject({ packs: { left: 300 }, testPacks: { left: 0 } });
    expect(test.logs.filter((log) => log.event === "test_pack").map((log) => log.result))
      .toEqual(["granted", "granted", "granted", "limit"]);

    await setConfig("test_packs_per_month", 0);
    const off = await take();
    expect([off.status, (await off.json<any>()).code]).toEqual([404, "not_found"]);
    const offAccount = await route(post("/api/v1/ask/account", { entitlement: null, packs: [] }), test.deps);
    expect(await offAccount.json()).toMatchObject({ packs: { left: 300 }, testPacks: null });
  });
});

describe("refusals before the stream", () => {
  const status = async (request: Request, deps = harness().deps) => {
    const response = await route(request, deps);
    return [response.status, (await response.json<any>()).code];
  };

  it("checks every field and limit", async () => {
    expect(await status(post("/api/v1/ask", "not json"))).toEqual([400, "invalid"]);
    expect(await status(post("/api/v1/ask", { ...startBody, question: "x".repeat(801) }))).toEqual([400, "invalid"]);
    // Characters count as the app counts them: 800 emoji are 800 characters.
    const emoji = harness(() => sse(answerEvents(answer)));
    expect((await route(post("/api/v1/ask", { ...startBody, question: "😀".repeat(800) }), emoji.deps)).status).toBe(200);
    await emoji.settle();
    expect(await status(post("/api/v1/ask", { ...startBody, context: "[1]" }))).toEqual([400, "invalid"]);
    expect(await status(post("/api/v1/ask", { ...startBody, context: `{"a":"${"x".repeat(40_000)}"}` }))).toEqual([400, "invalid"]);
    expect(await status(post("/api/v1/ask", { ...startBody, history: Array(5).fill({ question: "q", answer: "a" }) })))
      .toEqual([400, "invalid"]);
    expect(await status(post("/api/v1/ask", { ...startBody, questionId: "nope" }))).toEqual([400, "invalid"]);
    expect(await status(post("/api/v1/ask", { questionId, toolset: 1, state: "abc", outputs: [{ callId: "c", output: "x".repeat(24_001) }] })))
      .toEqual([400, "invalid"]);
    expect(await status(post("/api/v1/ask", startBody, { "x-snuffle-install": "me" }))).toEqual([400, "invalid"]);
    expect(await status(post("/api/v1/ask", startBody, { "x-snuffle-build": "" }))).toEqual([400, "invalid"]);
  });

  it("asks old apps to update", async () => {
    expect(await status(post("/api/v1/ask", { ...startBody, toolset: 2 }))).toEqual([426, "upgrade"]);
    await setConfig("min_build", 11);
    expect(await status(post("/api/v1/ask/account", {}))).toEqual([426, "upgrade"]);
  });

  it("explains why a question is not admitted", async () => {
    const test = harness(() => sse(answerEvents(answer)));
    await readEvents(await route(post("/api/v1/ask", startBody), test.deps));
    await test.settle();
    expect(await status(post("/api/v1/ask", startBody), test.deps)).toEqual([409, "duplicate"]);

    const another = { ...startBody, questionId: "6b2b6e8a-0b4e-4f7a-9c1d-5e0b6b5d1a02" };
    await setConfig("trial_questions", 1);
    expect(await status(post("/api/v1/ask", another), test.deps)).toEqual([402, "trial_over"]);
    await setConfig("monthly_questions", 0);
    expect(await status(post("/api/v1/ask", { ...another, entitlement: await proYearly() }), test.deps)).toEqual([402, "quota"]);
    await setConfig("install_daily_questions", 1);
    expect(await status(post("/api/v1/ask", another), test.deps)).toEqual([429, "busy"]);
    await setConfig("install_daily_questions", 60);
    await setConfig("trial_questions", 5);
    await setConfig("daily_usd_ceiling", 0);
    expect(await status(post("/api/v1/ask", another), test.deps)).toEqual([503, "unavailable"]);
    await setConfig("daily_usd_ceiling", 10);
    expect(await status(post("/api/v1/ask", another), harness(undefined, { model: null }).deps)).toEqual([503, "unavailable"]);
    expect(await status(post("/api/v1/ask", another), harness(undefined, { keys: async () => null }).deps))
      .toEqual([503, "unavailable"]);
    const unpriced = harness(undefined, { model: { apiKey: "k", model: "gpt-unknown", effort: "low", baseUrl: "https://openai.test/v1" } });
    expect(await status(post("/api/v1/ask", another), unpriced.deps)).toEqual([503, "unavailable"]);
  });

  it("refuses a state that is not this question's", async () => {
    const test = harness(() => sse(toolCallEvents([windowCall])));
    const tools = (await readEvents(await route(post("/api/v1/ask", startBody), test.deps))).at(-1)![1];
    await test.settle();
    const outputs = [{ callId: "call_1", output: "{}" }];
    const other = "6b2b6e8a-0b4e-4f7a-9c1d-5e0b6b5d1a02";
    expect(await status(post("/api/v1/ask", { questionId: other, toolset: 1, state: tools.state, outputs }), test.deps))
      .toEqual([409, "state"]);
    const tampered = tools.state.slice(0, -4) + (tools.state.endsWith("AAAA") ? "BBBB" : "AAAA");
    expect(await status(post("/api/v1/ask", { questionId, toolset: 1, state: tampered, outputs }), test.deps)).toEqual([409, "state"]);
    expect(await status(post("/api/v1/ask", { questionId, toolset: 1, state: tools.state, outputs: [{ callId: "call_9", output: "{}" }] }), test.deps))
      .toEqual([409, "state"]);
    expect(await status(
      post("/api/v1/ask", { questionId, toolset: 1, state: tools.state, outputs }, { "x-snuffle-install": "00000000-0000-4000-8000-000000000000" }),
      test.deps,
    )).toEqual([409, "state"]);
  });
});

describe("account", () => {
  it("shows the subscription month and redeems packs once", async () => {
    const test = harness();
    const entitlement = await proYearly({ purchaseDate: Date.parse("2026-11-28T03:12:00Z"), expiresDate: Date.parse("2099-01-01T00:00:00Z") });
    const p1 = await pack("2000000123456789");
    const first = await (await route(post("/api/v1/ask/account", { entitlement, packs: [p1, p1, "a.b.c"] }), test.deps)).json<any>();
    expect(first).toMatchObject({
      plan: "subscription",
      allowance: { used: 0, limit: 50 },
      packs: { left: 100 },
      state: "ok",
      level: 1,
      redeemed: ["2000000123456789"],
    });
    expect(first.allowance.resetsAt).toMatch(/^\d{4}-\d{2}-28T03:12:00Z$/);
    // The same pack from another install is recorded (so it can be finished) but credited once.
    const elsewhere = await route(
      post("/api/v1/ask/account", { entitlement: null, packs: [p1] }, { "x-snuffle-install": "00000000-0000-4000-8000-00000000000b" }),
      test.deps,
    );
    expect(await elsewhere.json()).toMatchObject({ plan: "free", packs: { left: 0 }, redeemed: ["2000000123456789"] });
  });

  it("treats an unusable entitlement as the free plan", async () => {
    const test = harness();
    const expired = await proYearly({ expiresDate: Date.parse("2026-01-01T00:00:00Z") });
    for (const entitlement of [expired, "aaa.bbb.ccc"]) {
      const response = await route(post("/api/v1/ask/account", { entitlement }), test.deps);
      expect(await response.json()).toMatchObject({ plan: "free", allowance: null, trial: { used: 0, limit: 5 } });
    }
  });
});

describe("App Attest", () => {
  it("attests a key, then requires a fresh assertion over each body", async () => {
    const chain = await makeAttestChain();
    const test = harness(undefined, { requireAttest: true, attestRoot: chain.root, now: () => new Date("2026-11-20T12:00:00Z") });
    const unattested = await route(post("/api/v1/ask/account", { entitlement: null }), test.deps);
    expect(unattested.status).toBe(403);
    expect(await unattested.json()).toMatchObject({ code: "attest" });
    // A free pack needs an attested app as much as a question does.
    expect((await route(post("/api/v1/ask/test-pack", { entitlement: null }), test.deps)).status).toBe(403);

    const { challenge } = await (await route(post("/api/v1/attest/challenge", {}), test.deps)).json<{ challenge: string }>();
    const { attestation, keyId, credential } = await attest(chain, { challenge });
    const wrong = await attest(chain, { challenge: "not-the-challenge" });
    const refused = await route(post("/api/v1/attest", { keyId: b64(wrong.keyId), attestation: b64(wrong.attestation), challenge: "AAAA" }), test.deps);
    expect(refused.status).toBe(403);
    const accepted = await route(post("/api/v1/attest", { keyId: b64(keyId), attestation: b64(attestation), challenge }), test.deps);
    expect(accepted.status).toBe(204);
    expect(await env.DB.prepare("SELECT environment, counter FROM installs").first()).toEqual({ environment: "development", counter: 0 });

    const body = JSON.stringify({ entitlement: null, packs: [] });
    const signed = async (counter: number, payload = body) => ({
      "x-snuffle-key-id": b64(keyId),
      "x-snuffle-assertion": b64(await assertion(credential, utf8(payload), counter)),
    });
    const first = await signed(1);
    expect((await route(post("/api/v1/ask/account", body, first), test.deps)).status).toBe(200);
    expect((await route(post("/api/v1/ask/account", body, first), test.deps)).status).toBe(403); // replayed
    expect((await route(post("/api/v1/ask/account", body, await signed(2, "{}")), test.deps)).status).toBe(403); // other body
    expect((await route(post("/api/v1/ask/account", body, await signed(5)), test.deps)).status).toBe(200);
    expect((await route(post("/api/v1/ask/account", body, { ...(await signed(6)), "x-snuffle-key-id": b64(wrong.keyId) }), test.deps)).status)
      .toBe(403);
  });
});
