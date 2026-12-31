// POST /api/v1/ask/model: one official model call of a run. The first call of a new run id starts the run on the
// route the rules give the plan and feature; later calls go on with the run's model. The server checks the run can
// take the call, sends the app's request to the provider with its own key, model and effort, and relays the
// provider's event stream unchanged, metering it on the way; then it books the call's cost and points and ends with
// `snuffle.done` or `snuffle.error`.
import { type Asker, currentAccount, identify, openWallet } from "../account.ts";
import type { Deps } from "../deps.ts";
import { ApiError, type ErrorCode } from "../http.ts";
import { FEATURES, pointsFor, type Route, routeFor } from "../policy.ts";
import { type Caller, type ModelRequest, parseJson, parseModel } from "../request.ts";
import type { CallRecord, Claim, ClaimRefusal, Config, Finish, WalletState } from "../store.ts";
import {
  bookedTokens,
  costUsd,
  estimatedInputChars,
  meterFor,
  type Metered,
  type Official,
  PROTOCOL_OF,
  type Upstream,
  prepareUpstream,
} from "./providers.ts";
import { SseParser, sseEvent } from "./sse.ts";

/** Until the provider answers with headers. */
export const FIRST_BYTE_MS = 60_000;
/** Between chunks of the provider's stream. */
export const STALL_MS = 90_000;
const RETRY_MS = 1_000;

/** Whether the `paused` valve stops new runs of a feature. */
export const isPaused = (paused: string, feature: string) =>
  paused.split(",").map((name) => name.trim()).some((name) => name === "*" || name === feature);

export async function handleModel(caller: Caller, body: Uint8Array, config: Config, deps: Deps): Promise<Response> {
  const request = parseModel(parseJson(body));
  const sample = request.feature === "sample_ask";
  const policyFeature = sample ? "ask" : request.feature;
  if (!(FEATURES as readonly string[]).includes(policyFeature)) throw new ApiError("invalid", `no feature ${request.feature}`);
  const asker = await identify(request, caller, deps);
  const wallet = await openWallet(asker, request, config, deps, request.runId);
  const { state, policy } = wallet;
  const existing = state.run;
  if (existing && existing.account_id !== asker.accountId) throw new ApiError("state", "this run is another account's");
  if (existing && (existing.feature === "sample_ask") !== sample) throw new ApiError("state", "sample mode changed");
  let route: Route | null = null;
  if (!existing) {
    if (state.blocked) throw new ApiError("blocked", "this account cannot start new runs");
    if (isPaused(config.paused, policyFeature)) throw new ApiError("paused", "this feature is paused");
    route = routeFor(policy, asker.plan, policyFeature, state.walletId);
    if (!route) throw new ApiError("plan", `${request.feature} is not part of this plan`);
  }
  const modelId = existing ? existing.model : route!.arm.model;
  const effort = existing ? existing.effort : route!.arm.effort;
  if (!modelId || !effort) throw new ApiError("state", "this run does not call a model");
  const model = config.models.get(modelId);
  const apiKey = model ? deps.providerKeys[model.provider] : undefined;
  if (!model || !apiKey) throw new ApiError("unavailable", "questions are not available now");
  const protocol = PROTOCOL_OF[model.provider];
  if (request.protocol !== protocol) throw new ApiError("model_changed", `this run now uses ${protocol}`);
  const official: Official = { model, effort, apiKey };
  // Checked before anything is claimed; the last call's tool choice is set once the claim says which call it is.
  const upstream = prepareUpstream(protocol, request.request, official);

  const claim = await deps.store.claimCall({
    runId: request.runId,
    accountId: asker.accountId,
    installId: caller.installId,
    wallet: state,
    limit: wallet.changed ? { plan: asker.plan, points: wallet.limit } : null,
    plan: asker.plan,
    feature: request.feature,
    route: { key: route?.key ?? "", arm: route?.arm.name ?? "", model: modelId, effort, searches: sample ? 0 : route?.arm.searches ?? 0 },
    conversationId: request.conversationId,
    build: caller.build,
    now: deps.now(),
    version: config.version,
    callsMax: policy.callsMax,
    dailyRuns: policy.plans[asker.plan].dailyRuns,
    poolUsd: asker.plan === "free" ? config.pool_free_usd : config.pool_paid_usd,
  });
  if (typeof claim === "string") throw refusal(claim, state);

  const final = claim.call >= policy.callsMax || claim.run.points >= policy.runMax;
  const call: Call = {
    deps,
    config,
    request,
    asker,
    claim,
    official,
    upstream: upstream(final),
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

function refusal(reason: ClaimRefusal, wallet: WalletState): ApiError {
  switch (reason) {
    case "state":
      return new ApiError("state", "this run cannot take another model call");
    case "busy":
      return new ApiError("busy", "too many runs today");
    case "quota":
      return new ApiError("quota", "no credits left this cycle", { resetsAt: new Date(wallet.endMs).toISOString().replace(/\.\d{3}Z$/, "Z") });
    case "pool":
      return new ApiError("paused", "questions are paused for today");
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
      const response = await deps.fetch(upstream.url, {
        method: "POST", headers: upstream.headers, body: upstream.body, signal: abort.signal, redirect: "manual",
      });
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
  if (status >= 300 && status < 400) {
    // Only the configured endpoint may receive the provider key and conversation.
    await response.body?.cancel();
    return { code: "unavailable", message: "questions are not available now", error };
  }
  const detail = await response.text().catch(() => "");
  if (status === 429 || status >= 500) return { code: "model", message: "the model provider is busy; try again", error };
  let providerError;
  try {
    providerError = JSON.parse(detail)?.error;
  } catch {
    // The provider's edge can return an HTML block page.
  }
  if (status === 403 && providerError?.code === "unsupported_country_region_territory") {
    return { code: "region", message: "questions are not available in your region", error: `${provider}_region` };
  }
  if (status === 401 || status === 403) {
    // The provider's own reason (a bad key, an edge block) decides the fix. It describes our request to the
    // provider, never the question.
    console.error(`relay: ${provider} refused the key (${status}): ${refusalReason(detail)}`);
    return { code: "unavailable", message: "questions are not available now", error };
  }
  // The request the app built (its conversation): the provider's reason helps fix it and holds nothing of ours.
  const message = String(providerError?.message ?? "");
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
    const bodyChars = call.upstream.body.length;
    const inputChars = metered.tokens?.input === undefined ? estimatedInputChars(call.request.request, bodyChars) : bodyChars;
    const { tokens, estimated } = bookedTokens(metered, inputChars, meter.streamed);
    try {
      await book(call, metered, { status, firstByteMs: opened.firstByteMs, tokens, estimated });
      if (!parser.atBoundary) send(new TextEncoder().encode("\n\n"));
      if (metered.outcome === "failed") {
        send(sseEvent("snuffle.error", { code: "model", message: "the model call failed; try again" }));
      } else {
        const account = await currentAccount(call.asker, call.request, call.config, deps);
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

/** Books the call (and ends the run unless it goes on with tools), and logs it. */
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
    points: pointsFor(cost, official.model.multiplier),
    error: metered.error,
  };
  await deps.store.recordCall(claim.run, record, deps.now(), ending.status ? { status: ending.status, error: metered.error } : undefined);
  deps.log({
    event: "model_call",
    run: claim.run.id,
    call: claim.call,
    feature: claim.run.feature,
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
    points: record.points,
  });
}
