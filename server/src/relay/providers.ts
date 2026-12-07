// The two official protocols: which fields of the app's request body are relayed, what the server sets, and how a
// streamed call is metered (outcome, tools, tokens) from the provider's own events. See "Official model calls" in
// PROTOCOL.md.
import { ApiError } from "../http.ts";
import { isObject, type Protocol } from "../request.ts";
import type { ModelRow, Tokens } from "../store.ts";

export const PROTOCOL_OF: Record<ModelRow["provider"], Protocol> = { openai: "responses", anthropic: "messages" };

const ANTHROPIC_VERSION = "2026-10-21";

export interface Official {
  model: ModelRow;
  effort: string;
  apiKey: string;
}

export interface Upstream {
  url: string;
  headers: Record<string, string>;
  body: string;
}

const invalid = (message: string) => new ApiError("invalid", message);

function list(value: unknown, field: string): unknown[] {
  if (!Array.isArray(value)) throw invalid(`request.${field} must be a list`);
  return value;
}

function object(value: unknown, field: string): Record<string, unknown> {
  if (!isObject(value)) throw invalid(`request.${field} must be an object`);
  return value;
}

/**
 * The body sent to the provider: the app's fields the protocol keeps (checked), and the server's own. A question's
 * last call (`final`) may not call tools.
 */
export function prepareUpstream(protocol: Protocol, request: Record<string, unknown>, official: Official): (final: boolean) => Upstream {
  const body = protocol === "responses" ? responsesBody(request, official) : messagesBody(request, official);
  const headers: Record<string, string> = protocol === "responses"
    ? { "content-type": "application/json", authorization: `Bearer ${official.apiKey}` }
    : { "content-type": "application/json", "x-api-key": official.apiKey, "anthropic-version": ANTHROPIC_VERSION };
  const url = protocol === "responses" ? "https://api.openai.com/v1/responses" : "https://api.anthropic.com/v1/messages";
  return (final) => {
    if (final && "tool_choice" in body) body.tool_choice = protocol === "responses" ? "none" : { type: "none" };
    return { url, headers, body: JSON.stringify(body) };
  };
}

function responsesBody(request: Record<string, unknown>, official: Official) {
  const body: Record<string, unknown> = { input: list(request.input, "input") };
  if (request.instructions != null) {
    if (typeof request.instructions !== "string") throw invalid("request.instructions must be a string");
    body.instructions = request.instructions;
  }
  const tools = request.tools == null ? [] : list(request.tools, "tools");
  // Hosted tools (web search, code interpreter…) would bill the server beyond the metered tokens.
  if (!tools.every((tool) => isObject(tool) && tool.type === "function")) throw invalid("request.tools may hold function tools only");
  if (tools.length > 0) {
    body.tools = tools;
    body.tool_choice = choice(request.tool_choice, (value) => value === "auto" || value === "none") ?? "auto";
    if (typeof request.parallel_tool_calls === "boolean") body.parallel_tool_calls = request.parallel_tool_calls;
  }
  if (request.text != null) body.text = object(request.text, "text");
  if (typeof request.prompt_cache_key === "string" && request.prompt_cache_key.length <= 64) {
    body.prompt_cache_key = request.prompt_cache_key;
  }
  return {
    ...body,
    model: official.model.id,
    reasoning: { effort: official.effort },
    max_output_tokens: 8_000,
    store: false,
    include: ["reasoning.encrypted_content"],
    stream: true,
  };
}

function messagesBody(request: Record<string, unknown>, official: Official) {
  const body: Record<string, unknown> = { messages: list(request.messages, "messages") };
  if (request.system != null) {
    if (typeof request.system !== "string" && !Array.isArray(request.system)) throw invalid("request.system must be text or blocks");
    body.system = request.system;
  }
  const tools = request.tools == null ? [] : list(request.tools, "tools");
  // Server tools (web search, code execution…) would bill the server beyond the metered tokens.
  if (!tools.every((tool) => isObject(tool) && (tool.type === undefined || tool.type === "custom"))) {
    throw invalid("request.tools may hold custom tools only");
  }
  if (tools.length > 0) {
    body.tools = tools;
    const asked = choice(request.tool_choice, (value) => isObject(value) && (value.type === "auto" || value.type === "none"));
    body.tool_choice = asked ? { type: (asked as { type: string }).type } : { type: "auto" };
  }
  const format = isObject(request.output_config) ? request.output_config.format : undefined;
  if (request.cache_control != null) body.cache_control = object(request.cache_control, "cache_control");
  return {
    model: official.model.id,
    max_tokens: 16_000,
    stream: true,
    ...body,
    output_config: { ...(format != null ? { format: object(format, "output_config.format") } : {}), effort: official.effort },
  };
}

function choice(value: unknown, allowed: (value: unknown) => boolean): unknown {
  if (value == null) return null;
  if (!allowed(value)) throw invalid("request.tool_choice must be auto or none");
  return value;
}

// ---------------------------------------------------------------------------------------------------------------
// Metering

/** The tool Anthropic models give their answer through (`AskDialect.answerTool` in the app). */
const ANSWER_TOOL = "answer";

export interface Metered {
  /** The provider finished the call (it sent its last event), whatever the outcome. */
  finished: boolean;
  outcome: "tools" | "answered" | "failed";
  tools: string[];
  /** As the provider reported them; partial or null when the stream broke first. */
  tokens: Partial<Tokens> | null;
  error: string | null;
}

export interface Meter {
  observe(event: string, data: any): void;
  result(): Metered;
  /** Characters of text, tool arguments and thinking streamed so far, for an estimate when usage is missing. */
  readonly streamed: number;
}

export function meterFor(protocol: Protocol): Meter {
  return protocol === "responses" ? new ResponsesMeter() : new MessagesMeter();
}

class ResponsesMeter implements Meter {
  streamed = 0;
  private terminal: Metered | null = null;

  observe(event: string, data: any): void {
    switch (data?.type ?? event) {
      case "response.output_text.delta":
      case "response.function_call_arguments.delta":
      case "response.refusal.delta":
        if (typeof data.delta === "string") this.streamed += data.delta.length;
        break;
      case "response.completed": {
        const output: any[] = Array.isArray(data.response?.output) ? data.response.output : [];
        const tools = output.filter((item) => item?.type === "function_call").map((item) => String(item.name));
        this.end(tools.length > 0 ? "tools" : "answered", null, data.response?.usage, tools);
        break;
      }
      case "response.incomplete":
        this.end("failed", `incomplete:${data.response?.incomplete_details?.reason ?? "unknown"}`, data.response?.usage);
        break;
      case "response.failed":
        this.end("failed", `failed:${data.response?.error?.code ?? "unknown"}`, data.response?.usage);
        break;
      case "error":
        this.end("failed", `error:${data.code ?? data.error?.code ?? "unknown"}`, null);
        break;
    }
  }

  private end(outcome: Metered["outcome"], error: string | null, usage: any, tools: string[] = []) {
    if (this.terminal) return;
    const tokens = usage
      ? {
        input: (usage.input_tokens ?? 0) - (usage.input_tokens_details?.cached_tokens ?? 0),
        cached: usage.input_tokens_details?.cached_tokens ?? 0,
        written: 0,
        output: usage.output_tokens ?? 0,
        reasoning: usage.output_tokens_details?.reasoning_tokens ?? 0,
      }
      : null;
    this.terminal = { finished: true, outcome, tools, tokens, error };
  }

  result(): Metered {
    return this.terminal ?? { finished: false, outcome: "failed", tools: [], tokens: null, error: "stream" };
  }
}

class MessagesMeter implements Meter {
  streamed = 0;
  private tokens: Partial<Tokens> | null = null;
  private readonly tools: string[] = [];
  private stopReason: string | null = null;
  private stopped = false;
  private error: string | null = null;

  observe(event: string, data: any): void {
    switch (data?.type ?? event) {
      case "message_start":
        this.count(data.message?.usage);
        break;
      case "content_block_start":
        if (data.content_block?.type === "tool_use") this.tools.push(String(data.content_block.name));
        break;
      case "content_block_delta": {
        const delta = data.delta ?? {};
        const text = delta.text ?? delta.partial_json ?? delta.thinking ?? "";
        if (typeof text === "string") this.streamed += text.length;
        break;
      }
      case "message_delta":
        if (typeof data.delta?.stop_reason === "string") this.stopReason = data.delta.stop_reason;
        this.count(data.usage);
        break;
      case "message_stop":
        this.stopped = true;
        break;
      case "error":
        this.error ??= `error:${data.error?.type ?? "unknown"}`;
        break;
    }
  }

  /** message_start carries the input; message_delta the cumulative output (and, in newer versions, all counts). */
  private count(usage: any) {
    if (!usage) return;
    const next = { ...this.tokens };
    if (typeof usage.input_tokens === "number") next.input = usage.input_tokens;
    if (typeof usage.cache_read_input_tokens === "number") next.cached = usage.cache_read_input_tokens;
    if (typeof usage.cache_creation_input_tokens === "number") next.written = usage.cache_creation_input_tokens;
    if (typeof usage.output_tokens === "number") next.output = usage.output_tokens;
    this.tokens = next;
  }

  result(): Metered {
    const failed = (error: string, finished: boolean): Metered => ({ finished, outcome: "failed", tools: this.tools, tokens: this.tokens, error });
    if (this.error) return failed(this.error, true);
    if (!this.stopped) return failed("stream", false);
    switch (this.stopReason) {
      case "tool_use":
        // The app's `answer` tool carries the answer itself (streamed as it is written): calling it ends the run,
        // and it runs nothing on the phone.
        if (this.tools.includes(ANSWER_TOOL)) return { finished: true, outcome: "answered", tools: [], tokens: this.tokens, error: null };
        return { finished: true, outcome: "tools", tools: this.tools, tokens: this.tokens, error: null };
      case "end_turn":
      case "stop_sequence":
        return { finished: true, outcome: "answered", tools: [], tokens: this.tokens, error: null };
      default:
        return failed(this.stopReason ?? "no_stop_reason", true);
    }
  }
}

/** Only for streams missing input usage. Reserve 4,096 tokens per inline JPEG in place of its base64
 * text; the phone resizes to 1,600 px. The request envelope bounds the traversal to 4 MiB. */
export function estimatedInputChars(request: Record<string, unknown>, bodyChars: number): number {
  const messages = request.input ?? request.messages;
  if (!Array.isArray(messages)) return bodyChars;
  for (const message of messages) {
    if (!isObject(message) || message.role !== "user" || !Array.isArray(message.content)) continue;
    for (const part of message.content) {
      if (!isObject(part)) continue;
      let length = 0;
      if (part.type === "input_image" && typeof part.image_url === "string" && part.image_url.startsWith("data:image/jpeg;base64,")) {
        length = part.image_url.length;
      } else if (part.type === "image" && isObject(part.source) && part.source.type === "base64"
        && part.source.media_type === "image/jpeg" && typeof part.source.data === "string") {
        length = part.source.data.length;
      }
      if (length) bodyChars += 3 * 4096 - length;
    }
  }
  return bodyChars;
}

/**
 * The tokens to book: as reported, with what is missing estimated (input at about three characters a token, output
 * from what streamed plus an allowance for unstreamed reasoning). Errs high.
 */
export function bookedTokens(metered: Metered, bodyChars: number, streamed: number): { tokens: Tokens; estimated: boolean } {
  const known = metered.tokens ?? {};
  const complete = metered.finished && known.input !== undefined && known.output !== undefined;
  const tokens: Tokens = {
    input: known.input ?? Math.ceil(bodyChars / 3),
    cached: known.cached ?? 0,
    written: known.written ?? 0,
    output: complete ? known.output! : Math.max(known.output ?? 0, Math.ceil(streamed / 3) + 1_000),
    reasoning: known.reasoning ?? 0,
  };
  return { tokens, estimated: !complete };
}

export function costUsd(model: ModelRow, tokens: Tokens): number {
  return (tokens.input * model.input_usd + tokens.cached * model.cached_usd + tokens.written * model.written_usd
    + tokens.output * model.output_usd) / 1e6;
}
