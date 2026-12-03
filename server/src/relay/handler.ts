// POST /api/v1/ask/model: one official model call. The server checks the question can take it, sends the app's
// request to the provider with its own key, model and effort, and relays the provider's event stream unchanged,
// metering it on the way; then it books the call and ends with `snuffle.done` or `snuffle.error`.
import { type Asker, currentAccount, identify } from "../account.ts";
import type { Deps } from "../deps.ts";
import { ApiError, type ErrorCode } from "../http.ts";
import { type Caller, type ModelRequest, parseJson, parseModel } from "../request.ts";
import { type CallRecord, type Claim, type ClaimRefusal, type Config, type Finish, MAX_CALLS, type Plan } from "../store.ts";
import {
  bookedTokens,
  costUsd,
  meterFor,
  type Metered,
  type Official,
  PROTOCOL_OF,
  type Upstream,
  upstreamRequest,
} from "./providers.ts";
import { SseParser, sseEvent } from "./sse.ts";

/** Until the provider answers with headers. */
export const FIRST_BYTE_MS = 60_000;
/** Between chunks of the provider's stream. */
export const STALL_MS = 90_000;
const RETRY_MS = 1_000;

export async function handleModel(caller: Caller, body: Uint8Array, config: Config, deps: Deps): Promise<Response> {
  const request = parseModel(parseJson(body));
  const model = config.model;
  const apiKey = model ? deps.providerKeys[model.provider] : undefined;
  if (!model || !apiKey) throw new ApiError("unavailable", "questions are not available now");
  const protocol = PROTOCOL_OF[model.provider];
  if (request.protocol !== protocol) throw new ApiError("model_changed", `official questions now use ${protocol}`);
  const official: Official = { model, effort: config.official_effort, apiKey };
  // Checked before anything is claimed; the last call's tool choice is set once the claim says which call it is.
  upstreamRequest(protocol, request.request, official, false);

  const asker = await identify(request, caller, deps);
  const claim = await deps.store.claimCall({
    questionId: request.questionId,
    accountId: asker.accountId,
    installId: caller.installId,
    plan: asker.plan,
    now: deps.now(),
    build: caller.build,
    model: model.id,
    effort: official.effort,
  });
  if (typeof claim === "string") throw refusal(claim, asker.plan);

  const call: Call = {
    deps,
    config,
    request,
    asker,
    claim,
    official,
    upstream: upstreamRequest(protocol, request.request, official, claim.call >= MAX_CALLS),
    startedAt: deps.now(),
    started: Date.now(),
  };
  const opened = await openUpstream(call, caller.signal);
  if ("code" in opened) {
    await book(call, { finished: false, outcome: "failed", tools: [], tokens: null, error: opened.error }, {
      status: opened.error === "stopped" ? "stopped" : "failed",
      firstByteMs: null,
      tokens: { input: 0, cached: 0, written: 0, output: 0, reasoning: 0 },
      estimated: false,
    });
    throw new ApiError(opened.code, opened.message);
  }
  return relay(call, opened, caller.signal);
}

function refusal(reason: ClaimRefusal, plan: Plan): ApiError {
  switch (reason) {
    case "state":
      return new ApiError("state", "this question cannot take another model call");
    case "busy":
      return new ApiError("busy", "too many questions today");
    case "ceiling":
      return new ApiError("unavailable", "questions are paused for today");
    case "out":
      return plan.kind === "free"
        ? new ApiError("trial_over", "the free questions are used up")
        : new ApiError("quota", "no questions left");
  }
}

interface Call {
  deps: Deps;
  config: Config;
  request: ModelRequest;
  asker: Asker;
  claim: Claim;
  official: Official;
  upstream: Upstream;
  startedAt: Date;
  started: number;
}

interface Opened {
  response: Response & { body: ReadableStream<Uint8Array> };
  abort: AbortController;
  firstByteMs: number;
}

interface Refused {
  code: ErrorCode;
  message: string;
  /** For the books: e.g. `openai_429`, `network`, `stopped`. */
  error: string;
}

/** Sends the call, once more after a network error, 429 or 5xx, before anything reached the app. */
async function openUpstream(call: Call, disconnect: AbortSignal): Promise<Opened | Refused> {
  const { deps, upstream } = call;
  const provider = call.official.model.provider;
  for (let attempt = 1;; attempt++) {
    const abort = new AbortController();
    const hangUp = () => abort.abort(new Error("stopped"));
    disconnect.addEventListener("abort", hangUp);
    const timer = setTimeout(() => abort.abort(new Error("first_byte_timeout")), FIRST_BYTE_MS);
    let failure: Refused;
    let retryAfterMs = RETRY_MS;
    try {
      const response = await deps.fetch(upstream.url, { method: "POST", headers: upstream.headers, body: upstream.body, signal: abort.signal });
      if (response.ok && response.body) {
        disconnect.removeEventListener("abort", hangUp);
        return { response: response as Opened["response"], abort, firstByteMs: Date.now() - call.started };
      }
      failure = await refusedBy(provider, response);
      const after = Number(response.headers.get("retry-after"));
      if (after > 0) retryAfterMs = after * 1000;
    } catch (error) {
      if (disconnect.aborted) return { code: "model", message: "the app closed the request", error: "stopped" };
      const reason = abort.signal.reason instanceof Error ? abort.signal.reason.message : "network";
      failure = { code: "model", message: "the model provider did not answer; try again", error: abort.signal.aborted ? reason : "network" };
      deps.log({ event: "upstream", provider, result: "network", detail: String(error).slice(0, 200) });
    } finally {
      clearTimeout(timer);
    }
    disconnect.removeEventListener("abort", hangUp);
    if (failure.code !== "model" || attempt >= 2 || retryAfterMs > 5_000 || disconnect.aborted) return failure;
    await new Promise((resolve) => setTimeout(resolve, retryAfterMs));
  }
}

/** A short reason from a refusal body: the provider's error code and message, or an edge block page's title. */
export function refusalReason(detail: string): string {
  try {
    const error = JSON.parse(detail)?.error;
    if (error && typeof error === "object") {
      return [error.code, error.type, error.message].filter((part) => typeof part === "string" && part).join(" · ").slice(0, 200);
    }
  } catch {
    // not JSON: an HTML page from the provider's edge
  }
  const title = /<title>([^<]*)<\/title>/i.exec(detail)?.[1];
  return (title ?? detail.replace(/<[^>]*>/g, " ")).replace(/\s+/g, " ").trim().slice(0, 200);
}

async function refusedBy(provider: string, response: Response): Promise<Refused> {
  const status = response.status;
  const error = `${provider}_${status}`;
  const detail = await response.text().catch(() => "");
  if (status === 429 || status >= 500) return { code: "model", message: "the model provider is busy; try again", error };
  if (status === 403 && /unsupported_country/.test(detail)) {
    // The provider does not serve the asker's country (its edge sees where the request to us came from). Nothing to
    // fix on our side, and not to be worked around.
    return { code: "region", message: "questions are not available in your region", error: `${provider}_region` };
  }
  if (status === 401 || status === 403) {
    // The provider's own reason (a bad key, an edge block) decides the fix. It describes our request to the
    // provider, never the question.
    console.error(`relay: ${provider} refused the key (${status}): ${refusalReason(detail)}`);
    return { code: "unavailable", message: "questions are not available now", error };
  }
  // The request the app built (its conversation): the provider's reason helps fix it and holds nothing of ours.
  let message = "";
  try {
    message = String(JSON.parse(detail)?.error?.message ?? "");
  } catch {
    // not JSON
  }
  return { code: "invalid", message: `the provider refused the request (${status}): ${message.slice(0, 300)}`, error };
}

/** The provider's stream, byte for byte, with keepalive comments while it is quiet and the server's last event. */
function relay(call: Call, opened: Opened, disconnect: AbortSignal): Response {
  const { deps } = call;
  const meter = meterFor(call.request.protocol);
  const parser = new SseParser((event, data) => {
    try {
      meter.observe(event, JSON.parse(data));
    } catch {
      // Not JSON: nothing to meter.
    }
  });
  let controller!: ReadableStreamDefaultController<Uint8Array>;
  let open = true;
  let appClosed = false;
  const hangUp = () => {
    appClosed = true;
    open = false;
    opened.abort.abort(new Error("stopped"));
  };
  disconnect.addEventListener("abort", hangUp, { once: true });
  if (disconnect.aborted) hangUp();
  const stream = new ReadableStream<Uint8Array>({
    start(c) {
      controller = c;
    },
    cancel: hangUp,
  });
  const send = (bytes: Uint8Array) => {
    if (!open) return;
    try {
      controller.enqueue(bytes);
    } catch {
      open = false;
    }
  };

  const pump = async () => {
    const reader = opened.response.body.getReader();
    opened.abort.signal.addEventListener("abort", () => {
      reader.cancel().catch(() => {});
    }, { once: true });
    let stall: ReturnType<typeof setTimeout> | null = null;
    let quiet: ReturnType<typeof setTimeout> | null = null;
    const clear = () => {
      if (stall) clearTimeout(stall);
      if (quiet) clearTimeout(quiet);
    };
    const keepalive = () => {
      if (parser.atBoundary) send(new TextEncoder().encode(": keepalive\n\n"));
      quiet = setTimeout(keepalive, deps.keepaliveMs);
    };
    const arm = () => {
      clear();
      stall = setTimeout(() => opened.abort.abort(new Error("stalled")), STALL_MS);
      quiet = setTimeout(keepalive, deps.keepaliveMs);
    };
    try {
      arm();
      for (;;) {
        const { value, done } = await reader.read();
        if (done || opened.abort.signal.aborted) break;
        parser.push(value);
        send(value);
        arm();
      }
    } catch {
      // Judged below from what was metered and why the stream ended.
    } finally {
      clear();
    }

    const metered = meter.result();
    let status: Finish | null = null;
    if (!metered.finished) {
      metered.error = appClosed ? "stopped" : opened.abort.signal.aborted ? "stalled" : "stream";
      status = appClosed ? "stopped" : "failed";
    } else if (metered.outcome !== "tools") {
      status = metered.outcome === "answered" ? "answered" : "failed";
    }
    const { tokens, estimated } = bookedTokens(metered, call.upstream.body.length, meter.streamed);
    try {
      await book(call, metered, { status, firstByteMs: opened.firstByteMs, tokens, estimated });
      if (!parser.atBoundary) send(new TextEncoder().encode("\n\n"));
      if (metered.outcome === "failed") {
        send(sseEvent("snuffle.error", { code: "model", message: "the model call failed; try again" }));
      } else {
        const account = await currentAccount(call.asker, call.config, deps);
        send(sseEvent("snuffle.done", { outcome: metered.outcome, account }));
      }
    } catch (error) {
      console.error(`relay bookkeeping: ${error instanceof Error ? error.stack : error}`);
      send(sseEvent("snuffle.error", { code: "unavailable", message: "something went wrong; try again later" }));
    }
  };

  deps.waitUntil(
    pump()
      .catch((error) => console.error(`relay: ${error}`))
      .finally(() => {
        disconnect.removeEventListener("abort", hangUp);
        if (!open) return;
        open = false;
        controller.close();
      }),
  );
  return new Response(stream, {
    headers: { "content-type": "text/event-stream; charset=utf-8", "cache-control": "no-store" },
  });
}

/** Books the call (and ends the question unless it goes on with tools), and logs it. */
async function book(
  call: Call,
  metered: Metered,
  ending: { status: Finish | null; firstByteMs: number | null; tokens: CallRecord["tokens"]; estimated: boolean },
) {
  const { deps, claim, official } = call;
  const cost = costUsd(official.model, ending.tokens);
  const record: CallRecord = {
    call: claim.call,
    startedAt: call.startedAt,
    ms: Date.now() - call.started,
    firstByteMs: ending.firstByteMs,
    outcome: ending.status ?? "tools",
    tools: metered.tools,
    tokens: ending.tokens,
    estimated: ending.estimated,
    costUsd: cost,
    error: metered.error,
  };
  await deps.store.recordCall(
    call.request.questionId,
    record,
    deps.now(),
    ending.status ? { status: ending.status, error: metered.error } : undefined,
  );
  deps.log({
    event: "model_call",
    question: call.request.questionId,
    call: claim.call,
    source: claim.source,
    model: official.model.id,
    effort: official.effort,
    outcome: record.outcome,
    error: record.error,
    tools: record.tools.length,
    ms: record.ms,
    firstByteMs: record.firstByteMs,
    ...ending.tokens,
    estimated: ending.estimated,
    costUsd: Number(cost.toFixed(6)),
  });
}
