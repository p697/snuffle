// POST /api/v1/ask/model end to end against scripted providers: what is relayed, and what is charged and booked.
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { pointsFor } from "../src/policy.ts";
import { LIMITS, readBody } from "../src/request.ts";
import { estimatedInputChars } from "../src/relay/providers.ts";
import { refusalReason } from "../src/relay/handler.ts";
import { route } from "../src/routes.ts";
import {
  answerEvents,
  appTransaction,
  chunked,
  type Harness,
  BASE_VERSION,
  harness,
  messagesEvents,
  pack,
  proLifetime,
  proYearly,
  publishRules,
  trialYearly,
  readEvents,
  resetDb,
  setValve,
  sse,
  sseText,
  toolCallEvents,
} from "./fixtures.ts";

/** The model calls a run may make under the starting rules: the last is made to answer. */
const CALLS_MAX = 16;

const INSTALL = "0f1e2d3c-4b5a-4968-8776-655443322110";
let counter = 0;
const nextId = () => `20000000-0000-4000-8000-${String(++counter).padStart(12, "0")}`;

function post(h: Harness, path: string, body: Record<string, unknown>, install = INSTALL) {
  return route(
    new Request(`https://snuffle.ai${path}`, {
      method: "POST",
      headers: {
        "content-type": "application/json", "x-snuffle-install": install, "x-snuffle-build": "300",
        "cf-ipcountry": "XX", "x-forwarded-for": "192.0.2.1", "cf-connecting-ip": "192.0.2.1",
      },
      body: JSON.stringify(body),
    }),
    h.deps,
  );
}

const responsesRequest = (overrides: Record<string, unknown> = {}) => ({
  instructions: "Answer about the person's numbers.",
  input: [{ role: "user", content: "How many new users this week?" }],
  tools: [{ type: "function", name: "metric_window", description: "Distinct people", parameters: { type: "object", properties: {} }, strict: false }],
  tool_choice: "auto",
  text: { format: { type: "json_schema", name: "answer", schema: { type: "object" }, strict: true } },
  ...overrides,
});

const messagesRequest = (overrides: Record<string, unknown> = {}) => ({
  system: "Answer about the person's numbers.",
  messages: [{ role: "user", content: "How many new users this week?" }],
  tools: [{ name: "metric_window", description: "Distinct people", input_schema: { type: "object", properties: {} } }],
  tool_choice: { type: "auto" },
  output_config: { format: { type: "json_schema", schema: { type: "object" } } },
  cache_control: { type: "ephemeral" },
  ...overrides,
});

async function ask(h: Harness, runId: string, request: Record<string, unknown>, extra: Record<string, unknown> = {}) {
  return post(h, "/api/v1/ask/model", { runId, appTransaction: null, entitlement: null, protocol: "responses", request, ...extra });
}

/** Asks and reads the whole stream; returns the last event. */
async function asked(h: Harness, runId: string, request: Record<string, unknown>, extra: Record<string, unknown> = {}) {
  const received = await readEvents(await ask(h, runId, request, extra));
  await h.settle();
  return received.at(-1)!;
}

const run = (runId: string) => env.DB.prepare("SELECT * FROM runs WHERE id = ?").bind(runId).first<any>();
const calls = (runId: string) =>
  env.DB.prepare("SELECT * FROM calls WHERE run_id = ? AND kind = 'model' ORDER BY n").bind(runId).all<any>().then((result) => result.results);
const cycle = () => env.DB.prepare("SELECT * FROM periods").first<any>();
const spend = () => env.DB.prepare("SELECT pool, cost_usd FROM spend").all<any>().then((result) => result.results);
/** 1000 × $1 + 1000 × $0.05 + 300 × $5 per million tokens (the scripted usage) is $0.00255: × 1,000 × 1.5, 3.83 credits. */
const ANSWER_POINTS = 3.83;

beforeEach(resetDb);

describe("Responses", () => {
  it("relays the provider's stream unchanged, sets the server's fields, and charges what the answer cost", async () => {
    const events = answerEvents('{"answer":"58 人[1]","cards":[]}');
    const h = harness(() => sse(events));
    const runId = nextId();
    const conversationId = nextId();
    const response = await ask(h, runId, responsesRequest({ model: "gpt-9", reasoning: { effort: "xhigh" }, max_output_tokens: 99_999, store: true, metadata: { x: 1 } }), { conversationId });
    expect(response.headers.get("content-type")).toContain("text/event-stream");
    const text = await response.text();
    await h.settle();

    expect(text.startsWith(sseText(events))).toBe(true);
    const done = text.slice(sseText(events).length);
    const [[name, data]] = await readEvents(new Response(done));
    expect(name).toBe("snuffle.done");
    expect(data).toMatchObject({
      outcome: "answered",
      account: { plan: "free", credits: { left: 196, allowance: 200, today: 4, bonus: 0 }, state: "ok", features: { ask: { protocol: "responses", searches: 2 } } },
    });

    const [sent] = h.sent;
    expect(sent.url).toBe("https://api.openai.com/v1/responses");
    expect(sent.headers).toEqual({ "content-type": "application/json", authorization: "Bearer test-openai" });
    expect(sent.body).toEqual({
      ...responsesRequest(),
      model: "gpt-6.1-terra",
      reasoning: { effort: "low" },
      max_output_tokens: 8000,
      store: false,
      include: ["reasoning.encrypted_content"],
      stream: true,
    });

    expect(await run(runId)).toMatchObject({
      account_id: `install:${INSTALL}`, feature: "ask", route: "*/ask", arm: "default", plan: "free", pool: "free",
      status: "answered", calls: 1, input_tokens: 1000, cached_tokens: 1000, output_tokens: 300, reasoning_tokens: 200,
      build: 300, model: "gpt-6.1-terra", effort: "low", conversation_id: conversationId, points: ANSWER_POINTS,
      allowance: ANSWER_POINTS, bonus: 0, policy_version: BASE_VERSION,
    });
    expect((await run(runId)).cost_usd).toBeCloseTo(0.00255, 8);
    expect(await calls(runId)).toMatchObject([{ n: 1, outcome: "answered", estimated: 0, error: null, points: ANSWER_POINTS }]);
    expect(await cycle()).toMatchObject({ plan: "free", limit_points: 200, used_points: ANSWER_POINTS });
    expect(await spend()).toEqual([{ pool: "free", cost_usd: expect.closeTo(0.00255, 8) }]);
    expect(h.logs.find((log) => log.event === "model_call")).toMatchObject({ outcome: "answered", call: 1, points: ANSWER_POINTS });
    expect(JSON.stringify(h.logs)).not.toContain("58 人");
  });

  it("relays an attached JPEG without logging it or counting base64 characters as text", async () => {
    const data = "aW1n".repeat(64 * 1024);
    const url = "data:image/jpeg;base64," + data;
    const input = [{ role: "user", content: Array.from({ length: 10 }, () => ({ type: "input_image", image_url: url })) }];
    const request = responsesRequest({ input });
    const h = harness(() => sse(answerEvents('{"answer":"blue"}')));
    const id = nextId();
    await asked(h, id, request);
    expect(h.sent[0].body.input).toEqual(input);
    expect(JSON.stringify(h.logs)).not.toContain(data.slice(0, 32));
    expect(await run(id)).toMatchObject({ input_tokens: 1000, points: ANSWER_POINTS });
    expect(estimatedInputChars(request, 10 * url.length + 500)).toBe(500 + 10 * 4096 * 3);
    const messages = [{ role: "user", content: [{ type: "image", source: { type: "base64", media_type: "image/jpeg", data } }] }];
    expect(estimatedInputChars({ messages }, data.length + 500)).toBe(500 + 4096 * 3);
  });

  it("rejects a chunked model upload at the byte limit", async () => {
    const stream = new ReadableStream<Uint8Array>({
      start(controller) {
        controller.enqueue(new Uint8Array(LIMITS.modelBody));
        controller.enqueue(new Uint8Array(1));
        controller.close();
      },
    });
    const request = new Request("https://snuffle.ai/api/v1/ask/model", { method: "POST", body: stream });
    await expect(readBody(request, LIMITS.modelBody)).rejects.toThrow("body too large");
  });

  it("charges every call of a run, and forces the last call to answer", async () => {
    const h = harness((sent) =>
      sse(sent.body.tool_choice === "none" ? answerEvents('{"answer":"done"}') : toolCallEvents([{ id: "c1", name: "metric_window", arguments: {} }]))
    );
    const runId = nextId();
    for (let call = 1; call < CALLS_MAX; call++) {
      expect(await asked(h, runId, responsesRequest())).toEqual(["snuffle.done", expect.objectContaining({ outcome: "tools" })]);
    }
    const last = await asked(h, runId, responsesRequest());
    expect(h.sent.map((sent) => sent.body.tool_choice)).toEqual([...Array(CALLS_MAX - 1).fill("auto"), "none"]);
    expect(last[1].outcome).toBe("answered");
    expect(await run(runId)).toMatchObject({
      status: "answered", calls: CALLS_MAX, tool_calls: CALLS_MAX - 1, tools: Array(CALLS_MAX - 1).fill("metric_window").join(","),
      points: expect.closeTo(ANSWER_POINTS * CALLS_MAX, 8),
    });

    const past = await ask(h, runId, responsesRequest());
    expect(past.status).toBe(409);
    expect(await past.json()).toMatchObject({ code: "state" });
  });

  it("forces an answer once a run reaches the rules' most credits", async () => {
    await publishRules((rules) => {
      rules.runMax = 6;
    });
    const h = harness((sent) =>
      sse(sent.body.tool_choice === "none" ? answerEvents('{"answer":"done"}') : toolCallEvents([{ id: "c1", name: "metric_window", arguments: {} }]))
    );
    const runId = nextId();
    expect((await asked(h, runId, responsesRequest()))[1].outcome).toBe("tools");
    expect((await asked(h, runId, responsesRequest()))[1].outcome).toBe("tools");
    expect((await asked(h, runId, responsesRequest()))[1].outcome).toBe("answered");
    expect(h.sent.map((sent) => sent.body.tool_choice)).toEqual(["auto", "auto", "none"]);
  });

  it("refuses hosted tools and requests for another protocol before claiming anything", async () => {
    const h = harness();
    const runId = nextId();
    const hosted = await ask(h, runId, responsesRequest({ tools: [{ type: "web_search" }] }));
    expect(hosted.status).toBe(400);
    const other = await ask(h, runId, messagesRequest(), { protocol: "messages" });
    expect(other.status).toBe(409);
    expect(await other.json()).toMatchObject({ code: "model_changed" });
    expect(await run(runId)).toBeNull();
    expect(h.sent).toHaveLength(0);
  });

  it("retries a busy provider once, then answers 502 and charges nothing", async () => {
    let fail = 1;
    const h = harness((_sent, attempt) => attempt <= fail ? new Response("{}", { status: 500 }) : sse(answerEvents('{"answer":"ok"}')));
    const recovered = nextId();
    expect((await ask(h, recovered, responsesRequest())).status).toBe(200);
    await h.settle();
    expect(h.sent).toHaveLength(2);

    fail = 10;
    const failed = nextId();
    const response = await ask(h, failed, responsesRequest());
    expect(response.status).toBe(502);
    expect(await response.json()).toMatchObject({ code: "model" });
    expect(await run(failed)).toMatchObject({ status: "failed", error: "openai_500", cost_usd: 0, points: 0 });
    expect(await calls(failed)).toMatchObject([{ outcome: "failed", error: "openai_500" }]);
  });

  it("passes on why the provider refused a request the app built, without retrying", async () => {
    const h = harness(() => Response.json({ error: { message: "Invalid value for 'input[1].call_id'." } }, { status: 400 }));
    const runId = nextId();
    const response = await ask(h, runId, responsesRequest());
    expect(response.status).toBe(400);
    expect((await response.json<{ message: string }>()).message).toContain("input[1].call_id");
    expect(h.sent).toHaveLength(1);
    expect((await run(runId)).status).toBe("failed");
  });

  it("stops a provider redirect before sending the conversation to another endpoint", async () => {
    const h = harness(() => Response.redirect("https://other.example/path", 307));
    const runId = nextId();
    const response = await ask(h, runId, responsesRequest());
    expect(h.sent).toMatchObject([{ url: "https://api.openai.com/v1/responses", redirect: "manual" }]);
    expect(response.status).toBe(503);
    expect(await response.json()).toMatchObject({ code: "unavailable" });
    expect(await calls(runId)).toMatchObject([{ error: "openai_307", points: 0 }]);
  });

  it("keeps a 403 with a different provider code distinct from a region refusal", async () => {
    const body = { error: { code: "permission_denied", message: "See unsupported_country checks" } };
    const h = harness(() => Response.json(body, { status: 403 }));
    const response = await ask(h, nextId(), responsesRequest());
    expect(response.status).toBe(503);
    expect(await response.json()).toMatchObject({ code: "unavailable" });
  });

  it("tells the app when the provider does not serve the asker's region, without charging", async () => {
    const body = { error: { code: "unsupported_country_region_territory", type: "request_forbidden", message: "Country, region, or territory not supported" } };
    const h = harness(() => Response.json(body, { status: 403 }));
    const runId = nextId();
    const response = await ask(h, runId, responsesRequest());
    expect(response.status).toBe(451);
    expect(await response.json()).toMatchObject({ code: "region" });
    expect(h.sent).toHaveLength(1);
    expect(await run(runId)).toMatchObject({ status: "failed", points: 0 });
    expect(await calls(runId)).toMatchObject([{ outcome: "failed", error: "openai_region" }]);
  });

  it("ends a broken stream with snuffle.error and gives the whole run back, keeping the cost on the books", async () => {
    let broken = false;
    const h = harness(() => sse(broken ? answerEvents('{"answer":"half"}').slice(0, 4) : toolCallEvents([{ id: "c1", name: "events", arguments: {} }])));
    const runId = nextId();
    await asked(h, runId, responsesRequest());
    broken = true;
    expect(await asked(h, runId, responsesRequest())).toEqual(["snuffle.error", { code: "model", message: expect.any(String) }]);
    expect(await run(runId)).toMatchObject({ status: "failed", error: "stream", points: 0, allowance: 0, bonus: 0 });
    const [, call] = await calls(runId);
    expect(call).toMatchObject({ outcome: "failed", estimated: 1 });
    expect(call.output_tokens).toBeGreaterThan(1000);
    expect(call.cost_usd).toBeGreaterThan(0);
    expect(await cycle()).toMatchObject({ used_points: 0 });
    expect((await spend())[0].cost_usd).toBeGreaterThan(0.00255);
    const refund = await env.DB.prepare("SELECT * FROM adjust WHERE run_id = ?").bind(runId).first<any>();
    expect(refund).toMatchObject({ kind: "refund" });
    expect(refund.allowance).toBeLessThan(-ANSWER_POINTS);

    // The app may try the run again: it goes on, and pays for what comes after.
    broken = false;
    await asked(h, runId, responsesRequest());
    expect(await run(runId)).toMatchObject({ status: "running", calls: 3, points: ANSWER_POINTS });
  });

  it("stops the run when the app closes the stream, charging what it used", async () => {
    const h = harness(() => new Response(new ReadableStream({
      start(controller) {
        controller.enqueue(new TextEncoder().encode(sseText(answerEvents('{"answer":"x"}').slice(0, 3))));
      },
    })));
    const runId = nextId();
    const response = await ask(h, runId, responsesRequest());
    const reader = response.body!.getReader();
    await reader.read();
    await reader.cancel();
    await h.settle();
    expect(await run(runId)).toMatchObject({ status: "stopped", error: "stopped" });
    expect((await calls(runId))[0]).toMatchObject({ outcome: "stopped", estimated: 1 });
    expect((await run(runId)).points).toBeGreaterThan(0);
  });

  it("keeps a quiet stream alive with comments between events", async () => {
    const [first, ...rest] = answerEvents('{"answer":"slow"}');
    const h = harness(() => new Response(new ReadableStream({
      async start(controller) {
        controller.enqueue(new TextEncoder().encode(sseText([first])));
        await new Promise((resolve) => setTimeout(resolve, 60));
        controller.enqueue(new TextEncoder().encode(sseText(rest)));
        controller.close();
      },
    })), { keepaliveMs: 20 });
    const received = await readEvents(await ask(h, nextId(), responsesRequest()));
    await h.settle();
    expect(received[0][0]).toBe("response.created");
    expect(received[1]).toEqual([":", "keepalive"]);
    expect(received.at(-1)![0]).toBe("snuffle.done");
  });
});

describe("Messages", () => {
  beforeEach(() =>
    publishRules((rules) => {
      rules.routes["*/ask"][0].model = "claude-sonnet-5-6";
    })
  );

  it("sends Anthropic's fields, meters cache reads and writes, and charges the answer", async () => {
    const h = harness(() => sse(messagesEvents({ text: '{"answer":"ok"}' })));
    const runId = nextId();
    const done = await asked(h, runId, messagesRequest({ temperature: 1, thinking: { type: "enabled", budget_tokens: 9000 } }), { protocol: "messages" });
    expect(done).toEqual(["snuffle.done", expect.objectContaining({ outcome: "answered" })]);
    expect(done[1].account.features.ask).toMatchObject({ protocol: "messages" });

    const [sent] = h.sent;
    expect(sent.url).toBe("https://api.anthropic.com/v1/messages");
    expect(sent.headers).toEqual({ "content-type": "application/json", "x-api-key": "test-anthropic", "anthropic-version": "2026-10-21" });
    const { output_config, cache_control, ...rest } = messagesRequest();
    expect(sent.body).toEqual({
      ...rest,
      model: "claude-sonnet-5-6",
      max_tokens: 16000,
      stream: true,
      cache_control,
      output_config: { ...output_config, effort: "low" },
    });
    expect(await run(runId)).toMatchObject({ status: "answered", input_tokens: 500, cached_tokens: 1500, written_tokens: 200, output_tokens: 420 });
    // 500 × $2 + 1500 × $0.1 + 200 × $2.5 + 420 × $10, per million tokens.
    expect((await run(runId)).cost_usd).toBeCloseTo(0.00585, 8);
    expect((await run(runId)).points).toBeCloseTo(8.78, 8);
  });

  it("ends the run when the model answers through the answer tool", async () => {
    const h = harness(() => sse(messagesEvents({ tools: [{ id: "t1", name: "answer", input: { answer: "ok" } }] })));
    const runId = nextId();
    const done = await asked(h, runId, messagesRequest(), { protocol: "messages" });
    expect(done).toEqual(["snuffle.done", expect.objectContaining({ outcome: "answered" })]);
    expect(await run(runId)).toMatchObject({ status: "answered", calls: 1, tool_calls: 0 });
    expect(await calls(runId)).toMatchObject([{ n: 1, outcome: "answered", tools: null }]);
  });

  it("takes one more call after an answer, to ask for it again, and none after a second", async () => {
    const h = harness(() => sse(messagesEvents({ tools: [{ id: "t1", name: "answer", input: { answer: "placeholder" } }] })));
    const runId = nextId();
    expect((await asked(h, runId, messagesRequest(), { protocol: "messages" }))[1].outcome).toBe("answered");
    expect((await asked(h, runId, messagesRequest(), { protocol: "messages" }))[1].outcome).toBe("answered");
    expect(await run(runId)).toMatchObject({ status: "answered", calls: 2 });
    expect(await calls(runId)).toMatchObject([{ n: 1, outcome: "answered" }, { n: 2, outcome: "answered" }]);
    const third = await ask(h, runId, messagesRequest(), { protocol: "messages" });
    expect(third.status).toBe(409);
    expect(await third.json()).toMatchObject({ code: "state" });
  });

  it("goes on after tool use, forces the last call to answer, and fails what was cut short", async () => {
    const h = harness((sent) =>
      sse(sent.body.tool_choice.type === "none"
        ? messagesEvents({ text: "partial", stop: "max_tokens" })
        : messagesEvents({ tools: [{ id: "t1", name: "metric_window", input: {} }, { id: "t2", name: "revenue", input: {} }] }))
    );
    const runId = nextId();
    const messages = { protocol: "messages" };
    for (let call = 1; call < CALLS_MAX; call++) expect((await asked(h, runId, messagesRequest(), messages))[1].outcome).toBe("tools");
    const last = await asked(h, runId, messagesRequest(), messages);
    expect(h.sent.at(-1)!.body.tool_choice).toEqual({ type: "none" });
    expect(last[0]).toBe("snuffle.error");
    expect(await run(runId)).toMatchObject({ status: "failed", error: "max_tokens", tool_calls: 2 * (CALLS_MAX - 1), points: 0 });
  });

  it("refuses server tools", async () => {
    const response = await ask(harness(), nextId(), messagesRequest({ tools: [{ type: "web_search_20260209", name: "web_search" }] }), { protocol: "messages" });
    expect(response.status).toBe(400);
  });
});

describe("the cycle", () => {
  it("follows the AppTransaction across installs; without one production refuses", async () => {
    await publishRules((rules) => {
      rules.plans.free.allowance = 3;
    });
    const h = harness(() => sse(answerEvents('{"answer":"ok"}')));
    const account = await appTransaction("705000000000009");
    await asked(h, nextId(), responsesRequest(), { appTransaction: account });
    const other = await post(h, "/api/v1/ask/model", {
      runId: nextId(), appTransaction: account, entitlement: null, protocol: "responses", request: responsesRequest(),
    }, "0f1e2d3c-4b5a-4968-8776-000000000002");
    expect(other.status).toBe(402);
    const body = await other.json<any>();
    expect(body).toMatchObject({ code: "quota" });
    expect(Date.parse(body.resetsAt) - Date.parse((await env.DB.prepare("SELECT created_at FROM wallets").first<any>()).created_at))
      .toBeCloseTo(30 * 86_400_000, -4);

    const strict = harness(undefined, { installAccounts: false });
    const refused = await ask(strict, nextId(), responsesRequest());
    expect(refused.status).toBe(403);
    expect(await refused.json()).toMatchObject({ code: "account" });
  });

  it("lets a run under way finish past the limit, then starts nothing new", async () => {
    await publishRules((rules) => {
      rules.plans.free.allowance = 5;
    });
    const h = harness((sent) =>
      sse(sent.body.tool_choice === "none" ? answerEvents('{"answer":"done"}') : toolCallEvents([{ id: "c1", name: "events", arguments: {} }]))
    );
    const runId = nextId();
    await asked(h, runId, responsesRequest());
    const second = await asked(h, runId, responsesRequest());
    expect(second[1].account).toMatchObject({ credits: { left: 0 }, state: "out" });
    expect(await cycle()).toMatchObject({ used_points: ANSWER_POINTS * 2 });
    const refused = await ask(h, nextId(), responsesRequest());
    expect(await refused.json()).toMatchObject({ code: "quota" });
  });

  it("takes credits past the cycle from packs, and gives Pro the bigger allowance at once", async () => {
    await publishRules((rules) => {
      rules.plans.free.allowance = 2;
    });
    const h = harness(() => sse(answerEvents('{"answer":"ok"}')));
    await post(h, "/api/v1/ask/account", { appTransaction: await appTransaction(), entitlement: null, packs: [await pack("4000000000000001")] });
    const runId = nextId();
    const done = await asked(h, runId, responsesRequest(), { appTransaction: await appTransaction() });
    expect(await run(runId)).toMatchObject({ points: ANSWER_POINTS, allowance: 2, bonus: expect.closeTo(ANSWER_POINTS - 2, 8) });
    expect(done[1].account).toMatchObject({ credits: { left: 0, bonus: 998 }, state: "ok" });

    const pro = await asked(h, nextId(), responsesRequest(), { appTransaction: await appTransaction(), entitlement: await proYearly() });
    expect(pro[1].account).toMatchObject({ plan: "pro", credits: { left: 1994, allowance: 2000 } });
    expect(await cycle()).toMatchObject({ plan: "pro", limit_points: 2000 });
    const lifetime = await asked(h, nextId(), responsesRequest(), { appTransaction: await appTransaction(), entitlement: await proLifetime() });
    expect(lifetime[1].account.plan).toBe("lifetime");
  });

  it("counts a free trial as its own plan", async () => {
    const h = harness(() => sse(answerEvents('{"answer":"ok"}')));
    const done = await asked(h, nextId(), responsesRequest(), { appTransaction: await appTransaction(), entitlement: await trialYearly() });
    expect(done[1].account).toMatchObject({ plan: "trial", tasks: 10, byok: true });
  });

  it("starts at most the plan's runs a UTC day, one at a time under parallel requests", async () => {
    await publishRules((rules) => {
      rules.plans.free.dailyRuns = 2;
    });
    const h = harness(() => sse(answerEvents('{"answer":"ok"}')));
    const responses = await Promise.all([1, 2, 3].map(() => ask(h, nextId(), responsesRequest())));
    await Promise.all(responses.map((response) => response.text()));
    await h.settle();
    expect(responses.map((response) => response.status).sort()).toEqual([200, 200, 429]);
  });
});

describe("routes and valves", () => {
  it("routes an approved sample like Ask without searches or a change of billing mode", async () => {
    const h = harness(() => sse(answerEvents('{"answer":"ok"}')));
    const id = nextId();
    await asked(h, id, responsesRequest(), { feature: "sample_ask" });
    expect(await run(id)).toMatchObject({ feature: "sample_ask", route: "*/ask", searches_max: 0, points: ANSWER_POINTS });
    expect((await ask(h, id, responsesRequest())).status).not.toBe(200);
  });

  it("prices every feature by its model's multiplier, read on every call, and keeps features to the plans that have them", async () => {
    const h = harness(() => sse(answerEvents('{"answer":"ok"}')));
    const free = await ask(h, nextId(), responsesRequest(), { feature: "task_ask" });
    expect(free.status).toBe(402);
    expect(await free.json()).toMatchObject({ code: "plan" });
    expect((await ask(h, nextId(), responsesRequest(), { feature: "nope" })).status).toBe(400);

    const runId = nextId();
    await asked(h, runId, responsesRequest(), { feature: "task_ask", appTransaction: await appTransaction(), entitlement: await proYearly() });
    expect(await run(runId)).toMatchObject({ feature: "task_ask", route: "*/task_ask", points: ANSWER_POINTS });
    // A new multiplier prices the next call.
    await env.DB.prepare("UPDATE models SET multiplier = 0.5 WHERE id = 'gpt-6.1-terra'").run();
    const cheaper = nextId();
    await asked(h, cheaper, responsesRequest(), { appTransaction: await appTransaction(), entitlement: await proYearly() });
    expect((await run(cheaper)).points).toBe(pointsFor(0.00255, 0.5));
  });

  it("splits a route's arms by wallet, the same arm every time", async () => {
    await publishRules((rules) => {
      rules.routes["free/ask"] = [
        { name: "terra", weight: 1, model: "gpt-6.1-terra", effort: "low", searches: 2 },
        { name: "luna", weight: 1, model: "gpt-6-luna", effort: "medium", searches: 1 },
      ];
    });
    const h = harness(() => sse(answerEvents('{"answer":"ok"}')));
    const arms = new Set<string>();
    for (let index = 0; index < 12; index++) {
      const account = await appTransaction(`70500000000${String(index).padStart(4, "0")}`);
      const runId = nextId();
      await asked(h, runId, responsesRequest(), { appTransaction: account });
      await asked(h, nextId(), responsesRequest(), { appTransaction: account });
      const row = await run(runId);
      expect(row.route).toBe("free/ask");
      expect(h.sent.at(-1)!.body.model).toBe(row.model);
      expect(h.sent.at(-2)!.body.model).toBe(row.model);
      arms.add(row.arm);
    }
    expect(arms).toEqual(new Set(["terra", "luna"]));
  });

  it("pauses features, blocked accounts and full pools for new runs only", async () => {
    const h = harness((sent) => sse(sent.body.tool_choice === "none" ? answerEvents("{}") : toolCallEvents([{ id: "c1", name: "events", arguments: {} }])));
    const runId = nextId();
    await asked(h, runId, responsesRequest());

    await setValve("paused", "brief, ask");
    const paused = await ask(h, nextId(), responsesRequest());
    expect(paused.status).toBe(503);
    expect(await paused.json()).toMatchObject({ code: "paused" });
    expect((await asked(h, runId, responsesRequest()))[0]).toBe("snuffle.done");
    await setValve("paused", "");

    await env.DB.prepare("UPDATE accounts SET blocked_at = '2026-12-03T00:00:00Z'").run();
    const blocked = await ask(h, nextId(), responsesRequest());
    expect(blocked.status).toBe(403);
    expect(await blocked.json()).toMatchObject({ code: "blocked" });
    await env.DB.prepare("UPDATE accounts SET blocked_at = NULL").run();

    await setValve("pool_free_usd", 0.001);
    const full = await ask(h, nextId(), responsesRequest());
    expect(full.status).toBe(503);
    expect(await full.json()).toMatchObject({ code: "paused" });
    expect((await asked(h, nextId(), responsesRequest(), { appTransaction: await appTransaction(), entitlement: await proYearly() }))[0]).toBe("snuffle.done");
  });

  it("is unavailable without a key for the route's provider", async () => {
    const h = harness(undefined, { providerKeys: { openai: undefined } });
    const response = await ask(h, nextId(), responsesRequest());
    expect(response.status).toBe(503);
  });
});

describe("the stream parser", () => {
  it("meters events split anywhere, CRLF included", async () => {
    const text = sseText(answerEvents('{"answer":"ok"}')).replaceAll("\n", "\r\n");
    const h = harness(() => new Response(chunked(text, 3)));
    const runId = nextId();
    await (await ask(h, runId, responsesRequest())).text();
    await h.settle();
    expect((await run(runId)).status).toBe("answered");
  });
});

describe("refusal reasons", () => {
  it("names the provider's error code, or an edge page's title", () => {
    const json = JSON.stringify({ error: { code: "unsupported_country_region_territory", type: "request_forbidden", message: "Country, region, or territory not supported" } });
    expect(refusalReason(json)).toBe("unsupported_country_region_territory · request_forbidden · Country, region, or territory not supported");
    expect(refusalReason("<html><head><title>Attention Required! | Cloudflare</title></head><body>blocked</body></html>")).toBe("Attention Required! | Cloudflare");
    expect(refusalReason("")).toBe("");
  });
});
