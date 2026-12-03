// POST /api/v1/ask/model end to end against scripted providers: what is relayed, what is charged and booked.
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { refusalReason } from "../src/relay/handler.ts";
import { route } from "../src/routes.ts";
import {
  answerEvents,
  appTransaction,
  chunked,
  type Harness,
  harness,
  messagesEvents,
  proYearly,
  readEvents,
  resetDb,
  setConfig,
  sse,
  sseText,
  toolCallEvents,
} from "./fixtures.ts";

const INSTALL = "0f1e2d3c-4b5a-4968-8776-655443322110";
let counter = 0;
const nextId = () => `20000000-0000-4000-8000-${String(++counter).padStart(12, "0")}`;

function post(h: Harness, path: string, body: Record<string, unknown>, install = INSTALL) {
  return route(
    new Request(`https://snuffle.ai${path}`, {
      method: "POST",
      headers: { "content-type": "application/json", "x-snuffle-install": install, "x-snuffle-build": "300" },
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

async function ask(h: Harness, questionId: string, request: Record<string, unknown>, extra: Record<string, unknown> = {}) {
  return post(h, "/api/v1/ask/model", { questionId, appTransaction: null, entitlement: null, protocol: "responses", request, ...extra });
}

const question = (questionId: string) =>
  env.DB.prepare("SELECT * FROM questions WHERE question_id = ?").bind(questionId).first<any>();
const calls = (questionId: string) =>
  env.DB.prepare("SELECT * FROM model_calls WHERE question_id = ? ORDER BY call").bind(questionId).all<any>().then((result) => result.results);

beforeEach(resetDb);

describe("Responses", () => {
  it("relays the provider's stream unchanged, sets the server's fields, and charges the answer", async () => {
    const events = answerEvents('{"answer":"58 人[1]","cards":[]}');
    const h = harness(() => sse(events));
    const questionId = nextId();
    const response = await ask(h, questionId, responsesRequest({ model: "gpt-9", reasoning: { effort: "xhigh" }, max_output_tokens: 99_999, store: true, metadata: { x: 1 } }));
    expect(response.headers.get("content-type")).toContain("text/event-stream");
    const text = await response.text();
    await h.settle();

    expect(text.startsWith(sseText(events))).toBe(true);
    const done = text.slice(sseText(events).length);
    const [[name, data]] = await readEvents(new Response(done));
    expect(name).toBe("snuffle.done");
    expect(data).toMatchObject({ outcome: "answered", account: { plan: "free", trial: { used: 1, limit: 5 }, official: { protocol: "responses" } } });

    const [sent] = h.sent;
    expect(sent.url).toBe("https://api.openai.com/v1/responses");
    expect(sent.headers.authorization).toBe("Bearer test-openai");
    expect(sent.body).toEqual({
      ...responsesRequest(),
      model: "gpt-6.1-terra",
      reasoning: { effort: "low" },
      max_output_tokens: 8000,
      store: false,
      include: ["reasoning.encrypted_content"],
      stream: true,
    });

    expect(await question(questionId)).toMatchObject({
      account_id: `install:${INSTALL}`, source: "trial", status: "answered", calls: 1, input_tokens: 1000, cached_tokens: 1000,
      output_tokens: 300, reasoning_tokens: 200, build: 300, model: "gpt-6.1-terra", effort: "low",
    });
    // 1000 × $1 + 1000 × $0.05 + 300 × $5, per million tokens.
    expect((await question(questionId)).cost_usd).toBeCloseTo(0.00255, 8);
    expect(await calls(questionId)).toMatchObject([{ call: 1, outcome: "answered", estimated: 0, error: null }]);
    expect(h.logs.find((log) => log.event === "model_call")).toMatchObject({ outcome: "answered", call: 1 });
    expect(JSON.stringify(h.logs)).not.toContain("58 人");
  });

  it("holds the unit through tool calls, and forces the last call to answer", async () => {
    const h = harness((sent) =>
      sse(sent.body.tool_choice === "none" ? answerEvents('{"answer":"done"}') : toolCallEvents([{ id: "c1", name: "metric_window", arguments: {} }]))
    );
    const questionId = nextId();
    for (let call = 1; call <= 5; call++) {
      const events = await readEvents(await ask(h, questionId, responsesRequest()));
      await h.settle();
      expect(events.at(-1)).toEqual(["snuffle.done", expect.objectContaining({ outcome: "tools" })]);
      expect(events.at(-1)![1].account.trial.used).toBe(1);
    }
    const last = await readEvents(await ask(h, questionId, responsesRequest()));
    await h.settle();
    expect(h.sent.map((sent) => sent.body.tool_choice)).toEqual(["auto", "auto", "auto", "auto", "auto", "none"]);
    expect(last.at(-1)![1].outcome).toBe("answered");
    expect(await question(questionId)).toMatchObject({ status: "answered", calls: 6, tool_calls: 5, tools: "metric_window,metric_window,metric_window,metric_window,metric_window" });

    const seventh = await ask(h, questionId, responsesRequest());
    expect(seventh.status).toBe(409);
    expect(await seventh.json()).toMatchObject({ code: "state" });
  });

  it("refuses hosted tools and requests for another protocol before claiming anything", async () => {
    const h = harness();
    const questionId = nextId();
    const hosted = await ask(h, questionId, responsesRequest({ tools: [{ type: "web_search" }] }));
    expect(hosted.status).toBe(400);
    const other = await ask(h, questionId, messagesRequest(), { protocol: "messages" });
    expect(other.status).toBe(409);
    expect(await other.json()).toMatchObject({ code: "model_changed" });
    expect(await question(questionId)).toBeNull();
    expect(h.sent).toHaveLength(0);
  });

  it("retries a busy provider once, then answers 502 and gives the unit back", async () => {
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
    expect(await question(failed)).toMatchObject({ status: "failed", error: "openai_500", cost_usd: 0 });
    expect(await calls(failed)).toMatchObject([{ outcome: "failed", error: "openai_500" }]);
  });

  it("passes on why the provider refused a request the app built, without retrying", async () => {
    const h = harness(() => Response.json({ error: { message: "Invalid value for 'input[1].call_id'." } }, { status: 400 }));
    const questionId = nextId();
    const response = await ask(h, questionId, responsesRequest());
    expect(response.status).toBe(400);
    expect((await response.json<{ message: string }>()).message).toContain("input[1].call_id");
    expect(h.sent).toHaveLength(1);
    expect((await question(questionId)).status).toBe("failed");
  });

  it("tells the app when the provider does not serve the asker's region, without charging", async () => {
    const body = { error: { code: "unsupported_country_region_territory", type: "request_forbidden", message: "Country, region, or territory not supported" } };
    const h = harness(() => Response.json(body, { status: 403 }));
    const questionId = nextId();
    const response = await ask(h, questionId, responsesRequest());
    expect(response.status).toBe(451);
    expect(await response.json()).toMatchObject({ code: "region" });
    expect(h.sent).toHaveLength(1);
    expect(await question(questionId)).toMatchObject({ status: "failed" });
    expect(await calls(questionId)).toMatchObject([{ outcome: "failed", error: "openai_region" }]);
  });

  it("ends a broken stream with snuffle.error, books an estimate and gives the unit back", async () => {
    const events = answerEvents('{"answer":"half"}').slice(0, 4);
    const h = harness(() => sse(events));
    const questionId = nextId();
    const received = await readEvents(await ask(h, questionId, responsesRequest()));
    await h.settle();
    expect(received.at(-1)).toEqual(["snuffle.error", { code: "model", message: expect.any(String) }]);
    expect(await question(questionId)).toMatchObject({ status: "failed", error: "stream" });
    const [call] = await calls(questionId);
    expect(call).toMatchObject({ outcome: "failed", estimated: 1 });
    expect(call.output_tokens).toBeGreaterThan(1000);
    expect(call.cost_usd).toBeGreaterThan(0);
  });

  it("stops the question when the app closes the stream", async () => {
    const h = harness(() => new Response(new ReadableStream({
      start(controller) {
        controller.enqueue(new TextEncoder().encode(sseText(answerEvents('{"answer":"x"}').slice(0, 3))));
      },
    })));
    const questionId = nextId();
    const response = await ask(h, questionId, responsesRequest());
    const reader = response.body!.getReader();
    await reader.read();
    await reader.cancel();
    await h.settle();
    expect(await question(questionId)).toMatchObject({ status: "stopped", error: "stopped" });
    expect((await calls(questionId))[0]).toMatchObject({ outcome: "stopped", estimated: 1 });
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
  beforeEach(() => setConfig("official_model", "claude-sonnet-5-5"));

  it("sends Anthropic's fields, meters cache reads and writes, and charges the answer", async () => {
    const h = harness(() => sse(messagesEvents({ text: '{"answer":"ok"}' })));
    const questionId = nextId();
    const received = await readEvents(await ask(h, questionId, messagesRequest({ temperature: 1, thinking: { type: "enabled", budget_tokens: 9000 } }), { protocol: "messages" }));
    await h.settle();
    expect(received.at(-1)).toEqual(["snuffle.done", expect.objectContaining({ outcome: "answered" })]);
    expect(received.at(-1)![1].account.official).toEqual({ protocol: "messages" });

    const [sent] = h.sent;
    expect(sent.url).toBe("https://api.anthropic.com/v1/messages");
    expect(sent.headers).toMatchObject({ "x-api-key": "test-anthropic", "anthropic-version": "2026-10-21" });
    const { output_config, cache_control, ...rest } = messagesRequest();
    expect(sent.body).toEqual({
      ...rest,
      model: "claude-sonnet-5-5",
      max_tokens: 16000,
      stream: true,
      cache_control,
      output_config: { ...output_config, effort: "low" },
    });
    expect(await question(questionId)).toMatchObject({ status: "answered", input_tokens: 500, cached_tokens: 1500, written_tokens: 200, output_tokens: 420 });
    // 500 × $2 + 1500 × $0.1 + 200 × $2.5 + 420 × $10, per million tokens.
    expect((await question(questionId)).cost_usd).toBeCloseTo(0.00585, 8);
  });

  it("goes on after tool use, forces the last call to answer, and fails what was cut short", async () => {
    const h = harness((sent) =>
      sse(sent.body.tool_choice.type === "none"
        ? messagesEvents({ text: "partial", stop: "max_tokens" })
        : messagesEvents({ tools: [{ id: "t1", name: "metric_window", input: {} }, { id: "t2", name: "revenue", input: {} }] }))
    );
    const questionId = nextId();
    for (let call = 1; call <= 5; call++) {
      const received = await readEvents(await ask(h, questionId, messagesRequest(), { protocol: "messages" }));
      await h.settle();
      expect(received.at(-1)![1].outcome).toBe("tools");
    }
    const last = await readEvents(await ask(h, questionId, messagesRequest(), { protocol: "messages" }));
    await h.settle();
    expect(h.sent.at(-1)!.body.tool_choice).toEqual({ type: "none" });
    expect(last.at(-1)![0]).toBe("snuffle.error");
    expect(await question(questionId)).toMatchObject({ status: "failed", error: "max_tokens", tool_calls: 10 });
  });

  it("refuses server tools", async () => {
    const response = await ask(harness(), nextId(), messagesRequest({ tools: [{ type: "web_search_20260209", name: "web_search" }] }), { protocol: "messages" });
    expect(response.status).toBe(400);
  });
});

describe("accounts", () => {
  it("follow the AppTransaction across installs; without one production refuses", async () => {
    await setConfig("trial_questions", 1);
    const h = harness(() => sse(answerEvents('{"answer":"ok"}')));
    const account = await appTransaction("705000000000009");
    await (await ask(h, nextId(), responsesRequest(), { appTransaction: account })).text();
    await h.settle();
    const other = await post(h, "/api/v1/ask/model", {
      questionId: nextId(), appTransaction: account, entitlement: null, protocol: "responses", request: responsesRequest(),
    }, "0f1e2d3c-4b5a-4968-8776-000000000002");
    expect(other.status).toBe(402);
    expect(await other.json()).toMatchObject({ code: "trial_over" });

    const strict = harness(undefined, { installAccounts: false });
    const refused = await ask(strict, nextId(), responsesRequest());
    expect(refused.status).toBe(403);
    expect(await refused.json()).toMatchObject({ code: "account" });
  });

  it("take Pro questions from the purchase's month", async () => {
    const h = harness(() => sse(answerEvents('{"answer":"ok"}')));
    const received = await readEvents(await ask(h, nextId(), responsesRequest(), { entitlement: await proYearly() }));
    await h.settle();
    expect(received.at(-1)![1].account).toMatchObject({ plan: "subscription", allowance: { used: 1, limit: 50 } });
  });

  it("are unavailable without a key for the official model's provider", async () => {
    const h = harness(undefined, { providerKeys: { openai: undefined } });
    const response = await ask(h, nextId(), responsesRequest());
    expect(response.status).toBe(503);
  });
});

describe("the stream parser", () => {
  it("meters events split anywhere, CRLF included", async () => {
    const text = sseText(answerEvents('{"answer":"ok"}')).replaceAll("\n", "\r\n");
    const h = harness(() => new Response(chunked(text, 3)));
    const questionId = nextId();
    await (await ask(h, questionId, responsesRequest())).text();
    await h.settle();
    expect((await question(questionId)).status).toBe("answered");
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
