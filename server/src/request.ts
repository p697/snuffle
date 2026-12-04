// What the app sends, checked field by field against the limits in PROTOCOL.md. Anything unexpected is a 400
// `invalid` before any model call or bookkeeping.
import { ApiError } from "./http.ts";

export const LIMITS = {
  body: 2 * 1024 * 1024,
  modelBody: 4 * 1024 * 1024,
  jws: 16_000,
  packs: 20,
  query: 300,
  note: 1_000,
  /** A feedback transcript, as JSON bytes. */
  transcript: 256 * 1024,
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
export async function readBody(request: Request, limit: number = LIMITS.body): Promise<Uint8Array> {
  const declared = Number(request.headers.get("content-length") ?? 0);
  if (declared > limit) throw invalid("body too large");
  const reader = request.body?.getReader();
  if (!reader) return new Uint8Array();
  const chunks: Uint8Array[] = [];
  let size = 0;
  for (;;) {
    const { value, done } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > limit) {
      await reader.cancel();
      throw invalid("body too large");
    }
    chunks.push(value);
  }
  if (chunks.length === 1) return chunks[0];
  const body = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) {
    body.set(chunk, offset);
    offset += chunk.length;
  }
  return body;
}

export function parseJson(bytes: Uint8Array): Record<string, unknown> {
  let value: unknown;
  try {
    value = JSON.parse(new TextDecoder().decode(bytes));
  } catch {
    throw invalid("body is not JSON");
  }
  if (!isObject(value)) throw invalid("body must be a JSON object");
  return value;
}

export const isObject = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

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

/**
 * What every ask request carries: the account (AppTransaction), the plan (newest Pro transaction), and when the
 * person's day began, for what they used today.
 */
export interface Signed {
  appTransaction: string | null;
  entitlement: string | null;
  /** Local midnight as the phone has it; null when absent or not within the last 36 hours. */
  dayStart: Date | null;
}

export function parseSigned(body: Record<string, unknown>): Signed {
  let dayStart: Date | null = null;
  if (body.dayStart != null) {
    const text = String(body.dayStart);
    const date = new Date(text);
    if (typeof body.dayStart !== "string" || text.length > 40 || Number.isNaN(date.getTime())) throw invalid("dayStart must be an ISO date");
    dayStart = date;
  }
  return { appTransaction: jws(body.appTransaction, "appTransaction"), entitlement: jws(body.entitlement, "entitlement"), dayStart };
}

export interface AccountRequest extends Signed {
  packs: string[];
}

export function parseAccount(body: Record<string, unknown>): AccountRequest {
  const packs = body.packs ?? [];
  if (!Array.isArray(packs) || packs.length > LIMITS.packs) throw invalid(`packs must be a list of at most ${LIMITS.packs}`);
  return {
    ...parseSigned(body),
    packs: packs.map((pack, index) => jws(pack, `packs[${index}]`) ?? "").filter(Boolean),
  };
}

export interface RunRequest extends Signed {
  runId: string;
}

export function parseRun(body: Record<string, unknown>): RunRequest {
  return { runId: uuid(body.runId, "runId"), ...parseSigned(body) };
}

export type Protocol = "responses" | "messages";

export interface ModelRequest extends RunRequest {
  /** What the run is for: `ask` unless the app says otherwise. A name of the rules' features. */
  feature: string;
  /** Runs of one conversation share it, so follow-ups can be counted. */
  conversationId: string | null;
  protocol: Protocol;
  /** The provider's request body, filtered by the relay. */
  request: Record<string, unknown>;
}

export function parseModel(body: Record<string, unknown>): ModelRequest {
  if (body.protocol !== "responses" && body.protocol !== "messages") throw invalid("protocol must be responses or messages");
  if (!isObject(body.request)) throw invalid("request must be an object");
  const feature = body.feature ?? "ask";
  if (typeof feature !== "string" || !/^[a-z][a-z0-9_]{0,23}$/.test(feature)) throw invalid("feature must be a feature name");
  return {
    ...parseRun(body),
    feature,
    conversationId: body.conversationId == null ? null : uuid(body.conversationId, "conversationId"),
    protocol: body.protocol,
    request: body.request,
  };
}

export interface SearchRequest extends Signed {
  /** The run the search is for; questions asked with the person's own key have none on the server. */
  runId: string | null;
  query: string;
  byok: boolean;
}

export function parseSearch(body: Record<string, unknown>): SearchRequest {
  const query = text(body.query, "query", LIMITS.query)!.trim();
  if (query.length < 2) throw invalid("query must be at least 2 characters");
  if (typeof body.byok !== "boolean") throw invalid("byok must be a boolean");
  const runId = body.byok && body.runId == null ? null : uuid(body.runId, "runId");
  return { ...parseSigned(body), runId, query, byok: body.byok };
}

export interface RateRequest extends RunRequest {
  /** 1 👍, -1 👎, 0 takes the rating back. */
  rating: -1 | 0 | 1;
}

export function parseRate(body: Record<string, unknown>): RateRequest {
  if (body.rating !== 1 && body.rating !== -1 && body.rating !== 0) throw invalid("rating must be 1, -1 or 0");
  return { ...parseRun(body), rating: body.rating };
}

export interface FeedbackRequest extends RunRequest {
  note: string | null;
  /** The transcript as JSON text, as it is stored. */
  transcript: string;
}

export function parseFeedback(body: Record<string, unknown>): FeedbackRequest {
  if (!isObject(body.transcript)) throw invalid("transcript must be an object");
  const transcript = JSON.stringify(body.transcript);
  if (new TextEncoder().encode(transcript).length > LIMITS.transcript) throw invalid("transcript is too large");
  const note = text(body.note, "note", LIMITS.note, false)?.trim() || null;
  return { ...parseRun(body), note, transcript };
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
