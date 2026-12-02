// The conversation between steps lives with the app, not the server: gzipped JSON sealed with AES-GCM, bound to the
// question and install, so the app can only send back what the server gave it for that question.
import { type Bytes, concat, fromBase64, toBase64Url, utf8 } from "../bytes.ts";
import type { TokenUsage } from "./pricing.ts";

export interface AskState {
  v: 1;
  /** Responses API input so far: the question, then every output item (encrypted reasoning included) and result. */
  input: unknown[];
  /** Function call ids the app must answer, exactly. */
  pending: string[];
  steps: number;
  searches: number;
  usage: TokenUsage;
  costUsd: number;
  startedAt: number;
}

export class StateError extends Error {}

const VERSION = 1;

const bound = (questionId: string, installId: string) => utf8(`snuffle ask state|${questionId}|${installId}`);

async function pipe(bytes: Uint8Array, transform: CompressionStream | DecompressionStream): Promise<Bytes> {
  const stream = new Blob([bytes as Bytes]).stream().pipeThrough(transform);
  return new Uint8Array(await new Response(stream).arrayBuffer()) as Bytes;
}

export async function sealState(state: AskState, key: CryptoKey, questionId: string, installId: string): Promise<string> {
  const plain = await pipe(utf8(JSON.stringify(state)), new CompressionStream("gzip"));
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const sealed = await crypto.subtle.encrypt(
    { name: "AES-GCM", iv, additionalData: bound(questionId, installId) },
    key,
    plain,
  );
  return toBase64Url(concat(new Uint8Array([VERSION]), iv, new Uint8Array(sealed)));
}

export async function openState(token: string, key: CryptoKey, questionId: string, installId: string): Promise<AskState> {
  let bytes: Bytes;
  try {
    bytes = fromBase64(token);
  } catch {
    throw new StateError("unreadable state");
  }
  if (bytes.length < 1 + 12 + 16 || bytes[0] !== VERSION) throw new StateError("unknown state version");
  let plain: ArrayBuffer;
  try {
    plain = await crypto.subtle.decrypt(
      { name: "AES-GCM", iv: bytes.subarray(1, 13), additionalData: bound(questionId, installId) },
      key,
      bytes.subarray(13),
    );
  } catch {
    throw new StateError("state does not belong to this question");
  }
  // Authenticated above, so only the server could have compressed it.
  const state = JSON.parse(new TextDecoder().decode(await pipe(new Uint8Array(plain), new DecompressionStream("gzip"))));
  if (state?.v !== 1 || !Array.isArray(state.input) || !Array.isArray(state.pending)) {
    throw new StateError("unexpected state");
  }
  return state as AskState;
}
