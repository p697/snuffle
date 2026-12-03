// What the app sends, checked field by field against the limits in PROTOCOL.md. Anything unexpected is a 400
// `invalid` before any model call or bookkeeping.
import { ApiError } from "./http.ts";

export const LIMITS = {
  body: 2 * 1024 * 1024,
  jws: 16_000,
  packs: 20,
  /** Model calls per question; the last may not call tools. */
  modelCalls: 6,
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

/** The account (AppTransaction) and plan (newest Pro transaction) every ask request carries. */
export interface Signed {
  appTransaction: string | null;
  entitlement: string | null;
}

export function parseSigned(body: Record<string, unknown>): Signed {
  return { appTransaction: jws(body.appTransaction, "appTransaction"), entitlement: jws(body.entitlement, "entitlement") };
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

export interface StopRequest extends Signed {
  questionId: string;
}

export function parseStop(body: Record<string, unknown>): StopRequest {
  return { questionId: uuid(body.questionId, "questionId"), ...parseSigned(body) };
}

export type Protocol = "responses" | "messages";

export interface ModelRequest extends StopRequest {
  protocol: Protocol;
  /** The provider's request body, filtered by the relay. */
  request: Record<string, unknown>;
}

export function parseModel(body: Record<string, unknown>): ModelRequest {
  if (body.protocol !== "responses" && body.protocol !== "messages") throw invalid("protocol must be responses or messages");
  if (!isObject(body.request)) throw invalid("request must be an object");
  return { ...parseStop(body), protocol: body.protocol, request: body.request };
}

export interface SearchRequest extends StopRequest {
  query: string;
  byok: boolean;
}

export function parseSearch(body: Record<string, unknown>): SearchRequest {
  const query = text(body.query, "query", LIMITS.query)!.trim();
  if (query.length < 2) throw invalid("query must be at least 2 characters");
  if (typeof body.byok !== "boolean") throw invalid("byok must be a boolean");
  return { ...parseStop(body), query, byok: body.byok };
}

export interface FeedbackRequest extends Signed {
  questionId: string;
  note: string | null;
  /** The transcript as JSON text, as it is stored. */
  transcript: string;
}

export function parseFeedback(body: Record<string, unknown>): FeedbackRequest {
  if (!isObject(body.transcript)) throw invalid("transcript must be an object");
  const transcript = JSON.stringify(body.transcript);
  if (new TextEncoder().encode(transcript).length > LIMITS.transcript) throw invalid("transcript is too large");
  const note = text(body.note, "note", LIMITS.note, false)?.trim() || null;
  return { ...parseStop(body), note, transcript };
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
