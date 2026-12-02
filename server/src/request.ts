// What the app sends, checked field by field against the limits in PROTOCOL.md. Anything unexpected is a 400
// `invalid` before any model call or bookkeeping.
import { ApiError } from "./http.ts";

export const LIMITS = {
  /** Whole request body, bytes: a full Continue (state + 8 outputs + entitlement) stays well under it. */
  body: 2 * 1024 * 1024,
  question: 800,
  historyTurns: 4,
  historyAnswer: 2_000,
  context: 40_000,
  toolOutput: 24_000,
  /** The encrypted state, in base64url characters (400 KB). */
  state: 400 * 1024,
  jws: 16_000,
  packs: 20,
  callsPerStep: 8,
  modelCalls: 6,
  webSearches: 2,
} as const;

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const invalid = (message: string) => new ApiError("invalid", message);

/** The headers every request carries. */
export interface Caller {
  installId: string;
  build: number;
  keyId: string | null;
  assertion: string | null;
  /** Aborts when the app disconnects (compatibility flag enable_request_signal). */
  signal: AbortSignal;
}

export function readCaller(request: Request): Caller {
  const installId = request.headers.get("x-snuffle-install") ?? "";
  if (!UUID.test(installId)) throw invalid("X-Snuffle-Install must be a UUID");
  const build = request.headers.get("x-snuffle-build") ?? "";
  if (!/^\d{1,9}$/.test(build)) throw invalid("X-Snuffle-Build must be an integer");
  return {
    installId: installId.toLowerCase(),
    build: Number(build),
    keyId: request.headers.get("x-snuffle-key-id"),
    assertion: request.headers.get("x-snuffle-assertion"),
    signal: request.signal,
  };
}

/** Reads the body as bytes (App Attest signs the exact bytes) within the size limit. */
export async function readBody(request: Request): Promise<Uint8Array> {
  const declared = Number(request.headers.get("content-length") ?? 0);
  if (declared > LIMITS.body) throw invalid("body too large");
  const bytes = new Uint8Array(await request.arrayBuffer());
  if (bytes.length > LIMITS.body) throw invalid("body too large");
  return bytes;
}

export function parseJson(bytes: Uint8Array): Record<string, unknown> {
  let value: unknown;
  try {
    value = JSON.parse(new TextDecoder().decode(bytes));
  } catch {
    throw invalid("body is not JSON");
  }
  if (typeof value !== "object" || value === null || Array.isArray(value)) throw invalid("body must be a JSON object");
  return value as Record<string, unknown>;
}

// Lengths count characters as Swift's String.count does (grapheme clusters), so text the app trimmed to a limit
// always passes. Most text is far below the limit in UTF-16 units already, which never undercounts.
const graphemes = typeof Intl.Segmenter === "function" ? new Intl.Segmenter(undefined, { granularity: "grapheme" }) : null;

function characters(text: string, max: number): number {
  if (text.length <= max) return text.length;
  if (!graphemes) return [...text].length;
  let count = 0;
  for (const _ of graphemes.segment(text)) count++;
  return count;
}

function text(value: unknown, field: string, max: number, required = true): string | null {
  if (value === undefined || value === null) {
    if (required) throw invalid(`${field} is required`);
    return null;
  }
  if (typeof value !== "string") throw invalid(`${field} must be a string`);
  if (characters(value, max) > max) throw invalid(`${field} is longer than ${max} characters`);
  return value;
}

function uuid(value: unknown, field: string): string {
  if (typeof value !== "string" || !UUID.test(value)) throw invalid(`${field} must be a UUID`);
  return value.toLowerCase();
}

function jws(value: unknown, field: string): string | null {
  const token = text(value, field, LIMITS.jws, false);
  if (token === null || token === "") return null;
  if (!/^[\w-]+\.[\w-]+\.[\w-]+$/.test(token)) throw invalid(`${field} is not a JWS`);
  return token;
}

export interface AccountRequest {
  entitlement: string | null;
  packs: string[];
}

export function parseAccount(body: Record<string, unknown>): AccountRequest {
  const packs = body.packs ?? [];
  if (!Array.isArray(packs) || packs.length > LIMITS.packs) throw invalid(`packs must be a list of at most ${LIMITS.packs}`);
  return {
    entitlement: jws(body.entitlement, "entitlement"),
    packs: packs.map((pack, index) => jws(pack, `packs[${index}]`) ?? "").filter(Boolean),
  };
}

/** A request that carries only the Pro entitlement, for the account it answers with. */
export interface EntitlementRequest {
  entitlement: string | null;
}

export function parseEntitlement(body: Record<string, unknown>): EntitlementRequest {
  return { entitlement: jws(body.entitlement, "entitlement") };
}

export interface StopRequest extends EntitlementRequest {
  questionId: string;
}

export function parseStop(body: Record<string, unknown>): StopRequest {
  return { questionId: uuid(body.questionId, "questionId"), ...parseEntitlement(body) };
}

export interface AttestRequest {
  keyId: string;
  attestation: string;
  challenge: string;
}

export function parseAttest(body: Record<string, unknown>): AttestRequest {
  return {
    keyId: text(body.keyId, "keyId", 100)!,
    attestation: text(body.attestation, "attestation", 20_000)!,
    challenge: text(body.challenge, "challenge", 100)!,
  };
}

export interface HistoryTurn {
  question: string;
  answer: string;
}

export interface StartRequest {
  kind: "start";
  questionId: string;
  entitlement: string | null;
  toolset: number;
  question: string;
  history: HistoryTurn[];
  context: string;
  locale: string | null;
  timeZone: string | null;
}

export interface ToolOutput {
  callId: string;
  output: string;
}

export interface ContinueRequest {
  kind: "continue";
  questionId: string;
  entitlement: string | null;
  toolset: number;
  state: string;
  outputs: ToolOutput[];
}

export type AskRequest = StartRequest | ContinueRequest;

export function parseAsk(body: Record<string, unknown>): AskRequest {
  const questionId = uuid(body.questionId, "questionId");
  const entitlement = jws(body.entitlement, "entitlement");
  const toolset = body.toolset;
  if (typeof toolset !== "number" || !Number.isInteger(toolset)) throw invalid("toolset must be an integer");

  if (body.state !== undefined) {
    const state = text(body.state, "state", LIMITS.state)!;
    if (!/^[\w-]+$/.test(state)) throw invalid("state is not base64url");
    const outputs = body.outputs;
    if (!Array.isArray(outputs) || outputs.length === 0 || outputs.length > LIMITS.callsPerStep) {
      throw invalid(`outputs must hold 1 to ${LIMITS.callsPerStep} items`);
    }
    return {
      kind: "continue",
      questionId,
      entitlement,
      toolset,
      state,
      outputs: outputs.map((item, index) => {
        if (typeof item !== "object" || item === null) throw invalid(`outputs[${index}] must be an object`);
        const { callId, output } = item as Record<string, unknown>;
        return {
          callId: text(callId, `outputs[${index}].callId`, 100)!,
          output: text(output, `outputs[${index}].output`, LIMITS.toolOutput)!,
        };
      }),
    };
  }

  const question = text(body.question, "question", LIMITS.question)!.trim();
  if (!question) throw invalid("question is required");
  const history = body.history ?? [];
  if (!Array.isArray(history) || history.length > LIMITS.historyTurns) {
    throw invalid(`history must hold at most ${LIMITS.historyTurns} turns`);
  }
  const context = text(body.context, "context", LIMITS.context)!;
  try {
    const parsed = JSON.parse(context);
    if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) throw new Error();
  } catch {
    throw invalid("context must be a JSON object");
  }
  const locale = text(body.locale, "locale", 35, false);
  if (locale !== null && !/^[A-Za-z0-9_-]+$/.test(locale)) throw invalid("locale is not a locale identifier");
  const timeZone = text(body.timeZone, "timeZone", 64, false);
  if (timeZone !== null && !/^[A-Za-z0-9_+\-/]+$/.test(timeZone)) throw invalid("timeZone is not a time zone");
  return {
    kind: "start",
    questionId,
    entitlement,
    toolset,
    question,
    history: history.map((turn, index) => {
      if (typeof turn !== "object" || turn === null) throw invalid(`history[${index}] must be an object`);
      const { question, answer } = turn as Record<string, unknown>;
      return {
        question: text(question, `history[${index}].question`, LIMITS.question)!,
        answer: text(answer, `history[${index}].answer`, LIMITS.historyAnswer)!,
      };
    }),
    context,
    locale,
    timeZone,
  };
}
