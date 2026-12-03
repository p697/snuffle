// Test doubles: certificate chains shaped like Apple's (StoreKit and App Attest), signed transactions, attestations
// and assertions, a tiny CBOR encoder, and Deps wired to the local D1 with a scripted OpenAI.
import { env } from "cloudflare:test";
import * as x509 from "@peculiar/x509";
import { concat, sha256, toBase64, utf8 } from "../src/bytes.ts";
import { type Deps, liveDeps } from "../src/deps.ts";

x509.cryptoProvider.set(crypto);
export const alg = { name: "ECDSA", namedCurve: "P-256", hash: "SHA-256" } as const;
const alg384 = { name: "ECDSA", namedCurve: "P-384", hash: "SHA-384" } as const;
export const now = new Date("2026-11-20T12:00:00Z");
const notBefore = new Date("2026-01-01T00:00:00Z");
const notAfter = new Date("2030-01-01T00:00:00Z");
export const APP_ID = "C8TM82D73W.ai.snuffle.app";

export function b64url(bytes: Uint8Array | ArrayBuffer): string {
  const array = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
  return btoa(String.fromCharCode(...array)).replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");
}

async function keys(algorithm: typeof alg | typeof alg384 = alg) {
  return (await crypto.subtle.generateKey(algorithm, true, ["sign", "verify"])) as CryptoKeyPair;
}

// ---------------------------------------------------------------------------------------------------------------
// StoreKit

/** A chain shaped like Apple's: root → intermediate (WWDR marker) → leaf (App Store marker). */
export async function makeChain(markers = true) {
  const rootKeys = await keys();
  const root = await x509.X509CertificateGenerator.createSelfSigned({
    serialNumber: "01",
    name: "CN=Test Root",
    notBefore,
    notAfter,
    keys: rootKeys,
    signingAlgorithm: alg,
    extensions: [new x509.BasicConstraintsExtension(true, 2, true)],
  });
  const interKeys = await keys();
  const intermediate = await x509.X509CertificateGenerator.create({
    serialNumber: "02",
    subject: "CN=Test WWDR",
    issuer: root.subject,
    notBefore,
    notAfter,
    signingKey: rootKeys.privateKey,
    publicKey: interKeys.publicKey,
    signingAlgorithm: alg,
    extensions: [
      new x509.BasicConstraintsExtension(true, 0, true),
      ...(markers ? [new x509.Extension("1.2.840.113635.100.6.2.1", false, new Uint8Array([5, 0]))] : []),
    ],
  });
  const leafKeys = await keys();
  const leaf = await x509.X509CertificateGenerator.create({
    serialNumber: "03",
    subject: "CN=Test App Store",
    issuer: intermediate.subject,
    notBefore,
    notAfter,
    signingKey: interKeys.privateKey,
    publicKey: leafKeys.publicKey,
    signingAlgorithm: alg,
    extensions: markers ? [new x509.Extension("1.2.840.113635.100.6.11.1", false, new Uint8Array([5, 0]))] : [],
  });
  return { root, intermediate, leaf, leafKeys };
}

export async function sign(payload: Record<string, unknown>, chain: Awaited<ReturnType<typeof makeChain>>): Promise<string> {
  const header = {
    alg: "ES256",
    x5c: [chain.leaf, chain.intermediate, chain.root].map((cert) => cert.toString("base64")),
  };
  const signingInput = `${b64url(utf8(JSON.stringify(header)))}.${b64url(utf8(JSON.stringify(payload)))}`;
  const signature = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, chain.leafKeys.privateKey, utf8(signingInput));
  return `${signingInput}.${b64url(signature)}`;
}

export const yearly = {
  bundleId: "ai.snuffle.app",
  productId: "ai.snuffle.pro.yearly",
  originalTransactionId: "2000000123",
  transactionId: "2000000456",
  environment: "Production",
  purchaseDate: Date.parse("2026-11-01T00:00:00Z"),
  expiresDate: Date.parse("2027-11-01T00:00:00Z"),
};

let xcodeChain: Promise<Awaited<ReturnType<typeof makeChain>>> | null = null;

/** A transaction signed the way local StoreKit testing does; accepted only where Xcode transactions are allowed. */
export async function xcode(payload: Record<string, unknown>): Promise<string> {
  xcodeChain ??= makeChain(false);
  return sign({ environment: "Xcode", bundleId: "ai.snuffle.app", ...payload }, await xcodeChain);
}

export const proYearly = (overrides: Record<string, unknown> = {}) => xcode({ ...yearly, environment: "Xcode", ...overrides });
export const proLifetime = (overrides: Record<string, unknown> = {}) =>
  xcode({
    productId: "ai.snuffle.pro.lifetime",
    originalTransactionId: "3000000001",
    transactionId: "3000000001",
    purchaseDate: Date.parse("2026-10-01T00:00:00Z"),
    ...overrides,
  });
export const pack = (transactionId: string, overrides: Record<string, unknown> = {}) =>
  xcode({
    productId: "ai.snuffle.ask.pack",
    originalTransactionId: transactionId,
    transactionId,
    purchaseDate: Date.parse("2026-11-10T00:00:00Z"),
    ...overrides,
  });

// ---------------------------------------------------------------------------------------------------------------
// App Attest

/** Encodes the CBOR subset App Attest uses: maps, arrays, byte and text strings, integers. */
export function cbor(value: unknown): Uint8Array {
  const out: number[] = [];
  const head = (major: number, n: number) => {
    if (n < 24) out.push((major << 5) | n);
    else if (n < 0x100) out.push((major << 5) | 24, n);
    else if (n < 0x10000) out.push((major << 5) | 25, n >> 8, n & 0xff);
    else out.push((major << 5) | 26, (n >>> 24) & 0xff, (n >> 16) & 0xff, (n >> 8) & 0xff, n & 0xff);
  };
  const write = (item: unknown) => {
    if (typeof item === "number") item >= 0 ? head(0, item) : head(1, -1 - item);
    else if (typeof item === "string") {
      const bytes = utf8(item);
      head(3, bytes.length);
      out.push(...bytes);
    } else if (item instanceof Uint8Array) {
      head(2, item.length);
      out.push(...item);
    } else if (Array.isArray(item)) {
      head(4, item.length);
      item.forEach(write);
    } else if (item instanceof Map) {
      head(5, item.size);
      for (const [key, entry] of item) {
        write(key);
        write(entry);
      }
    } else {
      const entries = Object.entries(item as object);
      head(5, entries.length);
      for (const [key, entry] of entries) {
        write(key);
        write(entry);
      }
    }
  };
  write(value);
  return new Uint8Array(out);
}

/** Root (P-384, like Apple's) → intermediate, for credential certificates. */
export async function makeAttestChain() {
  const rootKeys = await keys(alg384);
  const root = await x509.X509CertificateGenerator.createSelfSigned({
    serialNumber: "11",
    name: "CN=Test App Attestation Root CA",
    notBefore,
    notAfter,
    keys: rootKeys,
    signingAlgorithm: alg384,
    extensions: [new x509.BasicConstraintsExtension(true, 1, true)],
  });
  const interKeys = await keys(alg384);
  const intermediate = await x509.X509CertificateGenerator.create({
    serialNumber: "12",
    subject: "CN=Test App Attestation CA 1",
    issuer: root.subject,
    notBefore,
    notAfter,
    signingKey: rootKeys.privateKey,
    publicKey: interKeys.publicKey,
    signingAlgorithm: alg384,
    extensions: [new x509.BasicConstraintsExtension(true, 0, true)],
  });
  return { root, intermediate, interKeys };
}

function authenticatorData(rpIdHash: Uint8Array, counter: number, attested?: { aaguid: Uint8Array; credentialId: Uint8Array }) {
  const fixed = new Uint8Array(37);
  fixed.set(rpIdHash, 0);
  fixed[32] = attested ? 0x41 : 0xc0;
  new DataView(fixed.buffer).setUint32(33, counter);
  // An assertion as an iOS 27 device sends it: the attested-data and extensions flags set, and an extensions map.
  if (!attested) return concat(fixed, cbor({ apple_bundle_version_01: "280.44", apple_validation_category_01: new Uint8Array([3, 0, 0, 0]) }));
  const length = new Uint8Array([attested.credentialId.length >> 8, attested.credentialId.length & 0xff]);
  // The COSE key is not read by the server (the certificate carries the key); any well-formed map will do.
  return concat(fixed, attested.aaguid, length, attested.credentialId, cbor(new Map([[1, 2], [3, -7]])));
}

export interface AttestOptions {
  challenge: string;
  appId?: string;
  counter?: number;
  aaguid?: string;
  /** Tamper: sign a different challenge into the certificate. */
  nonceChallenge?: string;
}

export async function attest(chain: Awaited<ReturnType<typeof makeAttestChain>>, options: AttestOptions) {
  const credential = await keys();
  const raw = new Uint8Array(await crypto.subtle.exportKey("raw", credential.publicKey) as ArrayBuffer);
  const keyId = await sha256(raw);
  const aaguid = utf8(options.aaguid ?? "appattestdevelop").slice(0, 16);
  const authData = authenticatorData(await sha256(utf8(options.appId ?? APP_ID)), options.counter ?? 0, {
    aaguid: aaguid.length === 16 ? aaguid : concat(aaguid, new Uint8Array(16 - aaguid.length)),
    credentialId: keyId,
  });
  const nonce = await sha256(concat(authData, await sha256(utf8(options.nonceChallenge ?? options.challenge))));
  // SEQUENCE { [1] EXPLICIT OCTET STRING nonce }
  const extension = concat(new Uint8Array([0x30, 0x24, 0xa1, 0x22, 0x04, 0x20]), nonce);
  const leaf = await x509.X509CertificateGenerator.create({
    serialNumber: "13",
    subject: "CN=credential",
    issuer: chain.intermediate.subject,
    notBefore,
    notAfter,
    signingKey: chain.interKeys.privateKey,
    publicKey: credential.publicKey,
    signingAlgorithm: { name: "ECDSA", hash: "SHA-384" },
    extensions: [new x509.Extension("1.2.840.113635.100.8.2", false, extension)],
  });
  const attestation = cbor({
    fmt: "apple-appattest",
    attStmt: { x5c: [new Uint8Array(leaf.rawData), new Uint8Array(chain.intermediate.rawData)], receipt: new Uint8Array([1, 2, 3]) },
    authData,
  });
  return { attestation, keyId, credential };
}

/** An assertion over `body` with the attested key, DER-encoded like the device's. */
export async function assertion(credential: CryptoKeyPair, body: Uint8Array, counter: number, appId = APP_ID) {
  const authData = authenticatorData(await sha256(utf8(appId)), counter);
  const nonce = await sha256(concat(authData, await sha256(body)));
  const raw = new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, credential.privateKey, nonce));
  const integer = (bytes: Uint8Array) => {
    let value = bytes;
    while (value.length > 1 && value[0] === 0 && value[1] < 0x80) value = value.subarray(1);
    if (value[0] >= 0x80) value = concat(new Uint8Array([0]), value);
    return concat(new Uint8Array([0x02, value.length]), value);
  };
  const r = integer(raw.subarray(0, 32));
  const s = integer(raw.subarray(32));
  const der = concat(new Uint8Array([0x30, r.length + s.length]), r, s);
  return cbor({ signature: der, authenticatorData: authData });
}

export const b64 = (bytes: Uint8Array) => toBase64(bytes);

// ---------------------------------------------------------------------------------------------------------------
// Deps and a scripted OpenAI

export interface Harness {
  deps: Deps;
  /** Request bodies sent to OpenAI, parsed. */
  calls: any[];
  /** Waits for stream work the handler left running (bookkeeping after the response). */
  settle(): Promise<void>;
  logs: Record<string, unknown>[];
}

export type Script = (body: any, attempt: number) => Response | Promise<Response>;

export function harness(script: Script = () => sse([]), overrides: Partial<Deps> = {}): Harness {
  const pending: Promise<unknown>[] = [];
  const calls: any[] = [];
  const logs: Record<string, unknown>[] = [];
  const ctx = { waitUntil: (promise: Promise<unknown>) => pending.push(promise), passThroughOnException() {} };
  const base = liveDeps(env, ctx as unknown as ExecutionContext);
  const deps: Deps = {
    ...base,
    requireAttest: false,
    model: { apiKey: "test-key", model: "gpt-6.1-terra", effort: "low", baseUrl: "https://openai.test/v1" },
    fetch: async (_input, init) => {
      const body = JSON.parse(String(init?.body));
      calls.push(body);
      return script(body, calls.length);
    },
    log: (event) => logs.push(event),
    keepaliveMs: 60_000,
    ...overrides,
  };
  return {
    deps,
    calls,
    logs,
    async settle() {
      while (pending.length) await Promise.allSettled(pending.splice(0));
    },
  };
}

/** A text/event-stream response that delivers its bytes in small pieces, to exercise every parser boundary. */
export function sse(events: Record<string, unknown>[], piece = 7): Response {
  const bytes = utf8(events.map((event) => `event: ${event.type}\ndata: ${JSON.stringify(event)}\n\n`).join(""));
  let offset = 0;
  const stream = new ReadableStream<Uint8Array>({
    pull(controller) {
      if (offset >= bytes.length) return controller.close();
      controller.enqueue(bytes.slice(offset, offset + piece));
      offset += piece;
    },
  });
  return new Response(stream, { headers: { "content-type": "text/event-stream" } });
}

export const usage = { input_tokens: 2000, input_tokens_details: { cached_tokens: 1000 }, output_tokens: 300, output_tokens_details: { reasoning_tokens: 200 } };

const reasoning = (id: string) => ({ type: "reasoning", id, summary: [], encrypted_content: `enc-${id}` });

/** A model call that asks for tools. */
export function toolCallEvents(calls: { id: string; name: string; arguments: Record<string, unknown> }[], extra: any[] = []) {
  const items = [reasoning("rs_tools"), ...extra, ...calls.map((call, index) => ({
    type: "function_call",
    id: `fc_${index}`,
    call_id: call.id,
    name: call.name,
    arguments: JSON.stringify(call.arguments),
    status: "completed",
  }))];
  return [
    { type: "response.created", response: { status: "in_progress" } },
    ...items.flatMap((item, index) => [
      { type: "response.output_item.added", output_index: index, item: { ...item, arguments: "", encrypted_content: undefined } },
      { type: "response.output_item.done", output_index: index, item },
    ]),
    { type: "response.completed", response: { status: "completed", output: items, usage } },
  ];
}

/** A model call that answers: the JSON streamed in `chunks` (split anywhere), then completed. */
export function answerEvents(answer: Record<string, unknown>, options: { piece?: number; extra?: any[]; annotations?: any[] } = {}) {
  const text = JSON.stringify(answer);
  const piece = options.piece ?? 5;
  const chunks: string[] = [];
  for (let index = 0; index < text.length; index += piece) chunks.push(text.slice(index, index + piece));
  const before = [reasoning("rs_answer"), ...(options.extra ?? [])];
  const message = {
    type: "message",
    id: "msg_1",
    role: "assistant",
    status: "completed",
    content: [{ type: "output_text", text, annotations: options.annotations ?? [] }],
  };
  const index = before.length;
  return [
    { type: "response.created", response: { status: "in_progress" } },
    ...before.flatMap((item, at) => [
      { type: "response.output_item.added", output_index: at, item },
      { type: "response.output_item.done", output_index: at, item },
    ]),
    { type: "response.output_item.added", output_index: index, item: { ...message, status: "in_progress", content: [] } },
    ...chunks.map((delta) => ({ type: "response.output_text.delta", output_index: index, content_index: 0, item_id: "msg_1", delta })),
    { type: "response.output_item.done", output_index: index, item: message },
    { type: "response.completed", response: { status: "completed", output: [...before, message], usage } },
  ];
}

/** Reads a whole event stream into [name, data] pairs. */
export async function readEvents(response: Response): Promise<[string, any][]> {
  const text = await response.text();
  return text.split("\n\n").filter(Boolean).map((block) => {
    const name = /^event: (.*)$/m.exec(block)?.[1] ?? "";
    const data = /^data: (.*)$/m.exec(block)?.[1] ?? "null";
    return [name, JSON.parse(data)];
  });
}

export async function resetDb() {
  await env.DB.batch([
    env.DB.prepare("DELETE FROM questions"),
    env.DB.prepare("DELETE FROM daily_spend"),
    env.DB.prepare("DELETE FROM packs"),
    env.DB.prepare("DELETE FROM purchase_installs"),
    env.DB.prepare("DELETE FROM purchases"),
    env.DB.prepare("DELETE FROM installs"),
    env.DB.prepare(
      `UPDATE app_config SET value = CASE key
         WHEN 'daily_usd_ceiling' THEN 10 WHEN 'trial_questions' THEN 5 WHEN 'monthly_questions' THEN 50
         WHEN 'lifetime_grant' THEN 100 WHEN 'pack_questions' THEN 100 WHEN 'max_installs_per_purchase' THEN 3
         WHEN 'install_daily_questions' THEN 60 WHEN 'min_build' THEN 1 WHEN 'test_packs_per_month' THEN 3 END`,
    ),
  ]);
}

export async function setConfig(key: string, value: number) {
  await env.DB.prepare("UPDATE app_config SET value = ?2 WHERE key = ?1").bind(key, value).run();
}
