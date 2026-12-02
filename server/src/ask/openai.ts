// One model call through the OpenAI Responses API, streamed: progress and the answer text are relayed as they
// arrive, and the finished output items and usage come back. Stateless (store: false): reasoning returns encrypted
// and travels in the question state to the next call.
import type { ModelSettings } from "../deps.ts";
import type { Citation } from "./answer.ts";
import { AnswerText } from "./answer-text.ts";
import { estimateUsage, type TokenUsage } from "./pricing.ts";
import { SYSTEM_PROMPT } from "./prompt.ts";
import { ANSWER_FORMAT, TOOLS } from "./tools.ts";

export const FIRST_BYTE_MS = 60_000;
export const IDLE_MS = 90_000;
const MAX_OUTPUT_TOKENS = 8_000;

export type Progress = { kind: "thinking" } | { kind: "searching"; query: string };

export interface CallHooks {
  progress(event: Progress): void;
  /** The next piece of the answer text. */
  delta(text: string): void;
}

export interface CallRequest {
  input: unknown[];
  /** The last allowed call: it may not call tools. */
  final: boolean;
  searchesLeft: number;
}

export interface CallResult {
  output: any[];
  usage: TokenUsage;
  webSearches: number;
  /** The final message's text (the answer JSON), if the call ended with one. */
  message: string | null;
  refusal: string | null;
  citations: Citation[];
}

export class ModelError extends Error {
  constructor(
    message: string,
    readonly retriable: boolean,
    /** What the failed call is likely to be billed, when known or estimated. */
    readonly usage: TokenUsage | null = null,
  ) {
    super(message);
  }
}

export function requestBody(settings: ModelSettings, call: CallRequest) {
  const search = !call.final && call.searchesLeft > 0;
  return {
    model: settings.model,
    instructions: SYSTEM_PROMPT,
    input: call.input,
    // The last call keeps the tool definitions (the input refers to them) but may not use them.
    tools: search ? [...TOOLS, { type: "web_search" }] : TOOLS,
    tool_choice: call.final ? "none" : "auto",
    ...(search ? { max_tool_calls: call.searchesLeft } : {}),
    text: { format: ANSWER_FORMAT },
    reasoning: { effort: settings.effort },
    max_output_tokens: MAX_OUTPUT_TOKENS,
    store: false,
    include: ["reasoning.encrypted_content"],
    stream: true,
  };
}

/** Runs the call, retrying once when the connection fails before any answer text was relayed. */
export async function callModel(
  settings: ModelSettings,
  call: CallRequest,
  hooks: CallHooks,
  signal: AbortSignal,
  fetcher: typeof fetch,
): Promise<CallResult> {
  const body = JSON.stringify(requestBody(settings, call));
  let relayed = false;
  let lost: TokenUsage | null = null;
  const relay: CallHooks = {
    progress: hooks.progress,
    delta(text) {
      relayed = true;
      hooks.delta(text);
    },
  };
  for (let attempt = 1;; attempt++) {
    try {
      const result = await attemptCall(settings, body, relay, signal, fetcher);
      // A dropped first attempt may still be billed: count its estimate with the call that succeeded.
      return lost ? { ...result, usage: addUsage(result.usage, lost) } : result;
    } catch (error) {
      const failure = error instanceof ModelError ? error : new ModelError(String(error), false);
      if (signal.aborted || attempt >= 2 || !failure.retriable || relayed) {
        throw lost ? new ModelError(failure.message, false, addUsage(failure.usage ?? zeroUsage(), lost)) : failure;
      }
      lost = failure.usage;
    }
  }
}

async function attemptCall(
  settings: ModelSettings,
  body: string,
  hooks: CallHooks,
  signal: AbortSignal,
  fetcher: typeof fetch,
): Promise<CallResult> {
  const abort = new AbortController();
  const hangUp = () => abort.abort(signal.reason);
  signal.addEventListener("abort", hangUp);
  let timer = setTimeout(() => abort.abort(new ModelError("no response within 60 s", true)), FIRST_BYTE_MS);
  const stillAlive = () => {
    clearTimeout(timer);
    timer = setTimeout(() => abort.abort(new ModelError("the stream stalled", true)), IDLE_MS);
  };
  let streamed = 0;
  let started = false;
  try {
    let response: Response;
    try {
      response = await fetcher(`${settings.baseUrl}/responses`, {
        method: "POST",
        signal: abort.signal,
        headers: { "content-type": "application/json", authorization: `Bearer ${settings.apiKey}` },
        body,
      });
    } catch (error) {
      throw abort.signal.reason instanceof ModelError ? abort.signal.reason : new ModelError(`network: ${error}`, true);
    }
    if (!response.ok || !response.body) {
      const detail = (await response.text().catch(() => "")).slice(0, 300);
      throw new ModelError(`OpenAI ${response.status}: ${detail}`, response.status >= 500);
    }
    started = true;
    stillAlive();

    const searches = new Set<string>();
    const announce = (item: any, done: boolean) => {
      const query = item.action?.query ?? item.action?.queries?.[0];
      if (searches.has(item.id) || (!query && !done)) return;
      searches.add(item.id);
      hooks.progress({ kind: "searching", query: typeof query === "string" ? query.slice(0, 200) : "" });
    };
    let answerIndex: number | null = null;
    let answerText: AnswerText | null = null;
    let finished: any = null;

    for await (const event of serverSentEvents(response.body, stillAlive, abort.signal)) {
      switch (event.type) {
        case "response.output_item.added": {
          const item = event.item ?? {};
          if (item.type === "reasoning") hooks.progress({ kind: "thinking" });
          else if (item.type === "web_search_call") announce(item, false);
          else if (item.type === "message" && item.phase !== "commentary") {
            answerIndex = event.output_index;
            answerText = new AnswerText();
          }
          break;
        }
        case "response.output_item.done":
          if (event.item?.type === "web_search_call") announce(event.item, true);
          break;
        case "response.output_text.delta":
          if (event.output_index === answerIndex && answerText && typeof event.delta === "string") {
            streamed += event.delta.length;
            const text = answerText.push(event.delta);
            if (text) hooks.delta(text);
          }
          break;
        case "response.completed":
        case "response.incomplete":
          finished = event.response;
          break;
        case "response.failed": {
          const error = event.response?.error;
          throw new ModelError(
            `failed: ${error?.code ?? ""} ${error?.message ?? ""}`.trim(),
            error?.code === "server_error",
            usageOf(event.response?.usage),
          );
        }
        case "error":
          throw new ModelError(`error: ${event.code ?? event.error?.code ?? ""} ${event.message ?? ""}`.trim(), false);
      }
    }
    if (!finished) throw new ModelError("the stream ended early", true);
    if (finished.status === "incomplete") {
      throw new ModelError(`incomplete: ${finished.incomplete_details?.reason ?? "unknown"}`, false, usageOf(finished.usage));
    }
    return resultOf(finished);
  } catch (error) {
    if (error instanceof ModelError && error.usage) throw error;
    const failure = error instanceof ModelError
      ? error
      : abort.signal.reason instanceof ModelError
      ? abort.signal.reason
      : new ModelError(signal.aborted ? "the app closed the stream" : `stream: ${error}`, !signal.aborted);
    // Once the model started, the call is billed: estimate what it used.
    const usage = started ? estimateUsage(body.length, streamed) : null;
    throw new ModelError(failure.message, failure.retriable, usage);
  } finally {
    clearTimeout(timer);
    signal.removeEventListener("abort", hangUp);
  }
}

function resultOf(response: any): CallResult {
  const output: any[] = Array.isArray(response.output) ? response.output : [];
  let message: string | null = null;
  let refusal: string | null = null;
  const citations: Citation[] = [];
  for (const item of output) {
    if (item.type !== "message" || item.phase === "commentary") continue;
    const parts: any[] = Array.isArray(item.content) ? item.content : [];
    const text = parts.filter((part) => part.type === "output_text").map((part) => part.text).join("");
    if (text) message = text;
    const refused = parts.find((part) => part.type === "refusal")?.refusal;
    if (typeof refused === "string" && refused) refusal = refused;
    for (const part of parts) {
      for (const annotation of part.annotations ?? []) {
        if (annotation.type === "url_citation") citations.push({ title: annotation.title, url: annotation.url });
      }
    }
  }
  return {
    output,
    usage: usageOf(response.usage) ?? zeroUsage(),
    webSearches: output.filter((item) => item.type === "web_search_call").length,
    message,
    refusal,
    citations,
  };
}

function usageOf(usage: any): TokenUsage | null {
  if (!usage) return null;
  return {
    input: usage.input_tokens ?? 0,
    cached: usage.input_tokens_details?.cached_tokens ?? 0,
    output: usage.output_tokens ?? 0,
    reasoning: usage.output_tokens_details?.reasoning_tokens ?? 0,
  };
}

export const zeroUsage = (): TokenUsage => ({ input: 0, cached: 0, output: 0, reasoning: 0 });

export const addUsage = (a: TokenUsage, b: TokenUsage): TokenUsage => ({
  input: a.input + b.input,
  cached: a.cached + b.cached,
  output: a.output + b.output,
  reasoning: a.reasoning + b.reasoning,
});

/** Parses a text/event-stream body into its JSON `data` payloads. */
async function* serverSentEvents(
  body: ReadableStream<Uint8Array>,
  onChunk: () => void,
  signal: AbortSignal,
): AsyncGenerator<any> {
  const reader = body.pipeThrough(new TextDecoderStream()).getReader();
  const cancel = () => {
    reader.cancel(signal.reason).catch(() => {});
  };
  signal.addEventListener("abort", cancel);
  let buffer = "";
  try {
    for (;;) {
      const { value, done } = await reader.read();
      if (signal.aborted) throw signal.reason;
      if (done) break;
      onChunk();
      buffer += value;
      for (let end = buffer.indexOf("\n\n"); end >= 0; end = buffer.indexOf("\n\n")) {
        const block = buffer.slice(0, end);
        buffer = buffer.slice(end + 2);
        const data = block.split("\n")
          .filter((line) => line.startsWith("data:"))
          .map((line) => line.slice(5).replace(/^ /, "").replace(/\r$/, ""))
          .join("\n");
        if (data && data !== "[DONE]") yield JSON.parse(data);
      }
    }
  } finally {
    signal.removeEventListener("abort", cancel);
  }
}
