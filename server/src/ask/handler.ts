// POST /api/v1/ask: admit the question (or claim its next step), then one model call streamed back as events.
// The data tools run on the phone, so a question that needs them spans several requests, each one model call:
// the stream ends with `tools` and the encrypted state, and the app continues with the outputs.
import { accountOf, resolvePlan } from "../account.ts";
import type { Deps } from "../deps.ts";
import { ApiError } from "../http.ts";
import { type AskRequest, type Caller, LIMITS, parseAsk, parseJson, type StopRequest } from "../request.ts";
import type { Claim, ClaimRefusal, Config, Plan } from "../store.ts";
import { type Answer, parseAnswer } from "./answer.ts";
import { addUsage, callModel, type CallResult, ModelError, type Progress, zeroUsage } from "./openai.ts";
import { costUsd, estimateUsage, PRICES, type TokenUsage } from "./pricing.ts";
import { firstInput } from "./prompt.ts";
import { type AskState, openState, sealState } from "./state.ts";
import { TOOL_NAMES } from "./tools.ts";

export const TOOLSET = 1;
/** Beyond this much input, the next call must answer: it bounds a call's cost and keeps the state under 400 KB. */
const MAX_INPUT_CHARS = 300_000;

type Send = (event: string, data: unknown) => boolean;

export async function handleAsk(caller: Caller, body: Uint8Array, config: Config, deps: Deps): Promise<Response> {
  const request = parseAsk(parseJson(body));
  if (request.toolset !== TOOLSET) throw new ApiError("upgrade", `toolset ${request.toolset} is not supported`);
  const keys = await deps.keys();
  const settings = deps.model;
  if (!keys || !settings || !PRICES[settings.model]) throw new ApiError("unavailable", "questions are not available now");
  const now = deps.now();
  const plan = await resolvePlan(request.entitlement, caller.installId, deps);

  let state: AskState;
  let input: unknown[];
  if (request.kind === "continue") {
    try {
      state = await openState(request.state, keys.state, request.questionId, caller.installId);
    } catch {
      throw new ApiError("state", "the state does not belong to this question");
    }
    const ids = request.outputs.map((output) => output.callId);
    if (new Set(ids).size !== ids.length || ids.length !== state.pending.length || !ids.every((id) => state.pending.includes(id))) {
      throw new ApiError("state", "outputs must answer exactly the pending tool calls");
    }
    input = [
      ...state.input,
      ...request.outputs.map((output) => ({ type: "function_call_output", call_id: output.callId, output: output.output })),
    ];
  } else {
    state = { v: 1, input: [], pending: [], steps: 0, searches: 0, usage: zeroUsage(), costUsd: 0, startedAt: now.getTime() };
    input = firstInput(request);
  }

  const question = { questionId: request.questionId, installId: caller.installId, plan, now, maxSteps: LIMITS.modelCalls };
  const claim = request.kind === "start"
    ? await deps.store.start({
      ...question,
      toolset: request.toolset,
      locale: request.locale,
      model: settings.model,
      effort: settings.effort,
    })
    : await deps.store.continue(question);
  if (typeof claim === "string") throw refusal(claim, plan);

  const step: Step = { deps, request, caller, config, plan, claim, state, input, keys: keys.state };
  return eventStream(deps, caller.signal, (send, signal) => runStep(step, send, signal));
}

/**
 * POST /api/v1/ask/stop: the person stopped a question. Between steps (the phone running tools) no stream is open
 * for the server to see close, so the app says so, and the unit comes back now rather than after 10 idle minutes.
 */
export async function handleStop(installId: string, request: StopRequest, config: Config, deps: Deps) {
  const plan = await resolvePlan(request.entitlement, installId, deps);
  const now = deps.now();
  await deps.store.stop(request.questionId, installId, now);
  return accountOf(plan, await deps.store.usage(installId, plan, now), config);
}

function refusal(reason: ClaimRefusal, plan: Plan): ApiError {
  switch (reason) {
    case "duplicate":
      return new ApiError("duplicate", "this question id was already used");
    case "state":
      return new ApiError("state", "this question cannot be continued");
    case "busy":
      return new ApiError("busy", "too many questions from this install today");
    case "ceiling":
      return new ApiError("unavailable", "questions are paused for today");
    case "out":
      return plan.kind === "free"
        ? new ApiError("trial_over", "the free questions are used up")
        : new ApiError("quota", "no questions left");
  }
}

interface Step {
  deps: Deps;
  request: AskRequest;
  caller: Caller;
  config: Config;
  plan: Plan;
  claim: Claim;
  state: AskState;
  input: unknown[];
  keys: CryptoKey;
}

async function runStep(step: Step, send: Send, signal: AbortSignal): Promise<void> {
  const { deps, request, caller, claim, state, input } = step;
  const settings = deps.model!;
  const { questionId } = request;
  const final = claim.steps >= LIMITS.modelCalls || JSON.stringify(input).length > MAX_INPUT_CHARS;
  const searchesLeft = Math.max(0, LIMITS.webSearches - claim.webSearches);
  const started = Date.now();

  const progress = (event: Progress) => send("progress", event);
  progress({ kind: "thinking" });

  let booked = false;
  const book = async (usage: TokenUsage, webSearches: number, toolCalls: number) => {
    if (booked) return 0;
    booked = true;
    const cost = costUsd(settings.model, usage, webSearches);
    await deps.store.recordStep(questionId, {
      inputTokens: usage.input,
      cachedTokens: usage.cached,
      outputTokens: usage.output,
      reasoningTokens: usage.reasoning,
      webSearches,
      toolCalls,
      costUsd: cost,
    });
    return cost;
  };
  const log = (outcome: string, extra: Record<string, unknown>) =>
    deps.log({
      event: "ask",
      question: questionId,
      step: claim.steps,
      source: claim.source,
      model: settings.model,
      outcome,
      ms: Date.now() - started,
      ...extra,
    });

  let streamed = 0;
  try {
    const result = await callModel(settings, { input, final, searchesLeft }, {
      progress,
      delta(text) {
        streamed += text.length;
        send("delta", { text });
      },
    }, signal, deps.fetch);
    const calls = final ? [] : result.output.filter((item) => item.type === "function_call");

    if (calls.length > 0) {
      const { sendable, answered } = triage(calls);
      const cost = await book(result.usage, result.webSearches, sendable.length);
      if (sendable.length === 0) throw new ModelError("no usable tool calls", false);
      const next: AskState = {
        v: 1,
        input: [...input, ...result.output, ...answered],
        pending: sendable.map((call) => call.id),
        steps: claim.steps,
        searches: claim.webSearches + result.webSearches,
        usage: addUsage(state.usage, result.usage),
        costUsd: state.costUsd + cost,
        startedAt: state.startedAt,
      };
      const sealed = await sealState(next, step.keys, questionId, caller.installId);
      if (sealed.length > LIMITS.state) throw new ModelError("the state grew too large", false);
      if (signal.aborted) throw signal.reason;
      send("tools", { calls: sendable, state: sealed });
      log("tools", { calls: sendable.length, ...usageLog(result, cost) });
      return;
    }

    const cost = await book(result.usage, result.webSearches, 0);
    const answer = answerOf(result);
    if (signal.aborted) throw signal.reason;
    const now = deps.now();
    await deps.store.finish(questionId, "answered", now, { latencyMs: now.getTime() - state.startedAt });
    const account = accountOf(step.plan, await deps.store.usage(caller.installId, step.plan, now), step.config);
    send("answer", answer);
    send("done", { account });
    log("answered", usageLog(result, cost));
  } catch (error) {
    const failure = error instanceof ModelError ? error : null;
    const usage = failure?.usage ?? (signal.aborted ? estimateUsage(JSON.stringify(input).length, streamed) : null);
    const cost = usage ? await book(usage, 0, 0) : 0;
    const now = deps.now();
    if (signal.aborted) {
      // The app stopped the question: it is not charged.
      await deps.store.finish(questionId, "stopped", now, { error: "stopped" });
      log("stopped", { costUsd: cost });
      return;
    }
    await deps.store.finish(questionId, "failed", now, { error: "model" });
    send("error", { code: "model", message: "the model call failed; try again" });
    log("failed", { costUsd: cost, error: failure?.message ?? String(error) });
  }
}

function answerOf(result: CallResult): Answer {
  if (result.refusal && !result.message) return { answer: result.refusal, cards: [], followUps: [], links: [] };
  try {
    return parseAnswer(result.message ?? "", result.citations);
  } catch (error) {
    throw new ModelError(`unusable answer: ${(error as Error).message}`, false);
  }
}

const usageLog = (result: CallResult, costUsd: number) => ({
  input: result.usage.input,
  cached: result.usage.cached,
  output: result.usage.output,
  reasoning: result.usage.reasoning,
  searches: result.webSearches,
  costUsd: Number(costUsd.toFixed(6)),
});

/**
 * Splits the model's function calls into those the phone runs (known tools with object arguments, at most
 * LIMITS.callsPerStep) and the rest, which the server answers with an error output right away.
 */
function triage(calls: any[]) {
  const sendable: { id: string; name: string; arguments: Record<string, unknown> }[] = [];
  const answered: unknown[] = [];
  for (const call of calls) {
    let args: unknown = null;
    try {
      args = JSON.parse(call.arguments ?? "");
    } catch {
      // answered below
    }
    const usable = TOOL_NAMES.has(call.name) && typeof args === "object" && args !== null && !Array.isArray(args);
    if (usable && sendable.length < LIMITS.callsPerStep) {
      sendable.push({ id: call.call_id, name: call.name, arguments: withoutNulls(args as Record<string, unknown>) });
    } else {
      const detail = usable ? `At most ${LIMITS.callsPerStep} calls per step.` : "Unknown function or invalid arguments.";
      answered.push({ type: "function_call_output", call_id: call.call_id, output: JSON.stringify({ error: "failed", detail }) });
    }
  }
  return { sendable, answered };
}

/** Strict schemas send optional arguments as null; the phone gets them absent and applies its defaults. */
function withoutNulls(args: Record<string, unknown>): Record<string, unknown> {
  return Object.fromEntries(Object.entries(args).filter(([, value]) => value !== null));
}

/**
 * A text/event-stream response fed by `run`; the app disconnecting or cancelling the body aborts `signal`.
 * After `keepaliveMs` without an event it repeats the last `progress`, so the connection (and the app's request
 * timeout) stays alive while the model thinks in silence.
 */
function eventStream(deps: Deps, disconnect: AbortSignal, run: (send: Send, signal: AbortSignal) => Promise<void>): Response {
  const encoder = new TextEncoder();
  const hangUp = new AbortController();
  let open = true;
  let lastProgress: unknown = { kind: "thinking" };
  let quiet: ReturnType<typeof setTimeout> | null = null;
  disconnect.addEventListener("abort", () => {
    open = false;
    hangUp.abort(new Error("the app disconnected"));
  });
  let controller!: ReadableStreamDefaultController<Uint8Array>;
  const stream = new ReadableStream<Uint8Array>({
    start(c) {
      controller = c;
    },
    cancel() {
      open = false;
      hangUp.abort(new Error("the app closed the stream"));
    },
  });
  const send: Send = (event, data) => {
    if (quiet) clearTimeout(quiet);
    if (!open) return false;
    if (event === "progress") lastProgress = data;
    try {
      controller.enqueue(encoder.encode(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`));
    } catch {
      open = false;
      return false;
    }
    quiet = setTimeout(() => send("progress", lastProgress), deps.keepaliveMs);
    return true;
  };
  deps.waitUntil(
    run(send, hangUp.signal)
      .catch((error) => console.error(`ask stream: ${error}`))
      .finally(() => {
        if (quiet) clearTimeout(quiet);
        if (!open) return;
        open = false;
        controller.close();
      }),
  );
  return new Response(stream, {
    headers: { "content-type": "text/event-stream; charset=utf-8", "cache-control": "no-store" },
  });
}
