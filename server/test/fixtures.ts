// Test doubles: certificate chains shaped like Apple's (StoreKit and App Attest), signed transactions, attestations
// and assertions, a tiny CBOR encoder, and Deps wired to the local D1 with scripted providers.
import { env } from "cloudflare:test";
import * as x509 from "@peculiar/x509";
import { concat, sha256, toBase64, utf8 } from "../src/bytes.ts";
import { type Deps, liveDeps } from "../src/deps.ts";
import { parsePolicy } from "../src/policy.ts";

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

export const purchaseOwner = "705000000000003";

export const yearly = {
  appTransactionId: purchaseOwner,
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
/** A yearly subscription in its free trial. */
export const trialYearly = () => proYearly({ offerType: 1, offerDiscountType: "FREE_TRIAL" });
export const proLifetime = (overrides: Record<string, unknown> = {}) =>
  xcode({
    appTransactionId: purchaseOwner,
    productId: "ai.snuffle.pro.lifetime",
    originalTransactionId: "3000000001",
    transactionId: "3000000001",
    purchaseDate: Date.parse("2026-10-01T00:00:00Z"),
    ...overrides,
  });
/** The AppTransaction of an Apple Account: its id is the account. */
export const appTransaction = (appTransactionId = purchaseOwner) =>
  xcode({ appTransactionId, receiptType: "Xcode", originalApplicationVersion: "1" });
export const pack = (transactionId: string, overrides: Record<string, unknown> = {}) =>
  xcode({
    appTransactionId: purchaseOwner,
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
// Deps and scripted providers

export interface Sent {
  url: string;
  redirect?: RequestInit["redirect"];
  headers: Record<string, string>;
  body: any;
}

export interface Harness {
  deps: Deps;
  /** Requests sent to providers, parsed. */
  sent: Sent[];
  /** Waits for stream work the handler left running (bookkeeping after the response). */
  settle(): Promise<void>;
  logs: Record<string, unknown>[];
}

export type Script = (sent: Sent, attempt: number) => Response | Promise<Response>;

export function harness(script: Script = () => new Response("{}", { status: 500 }), overrides: Partial<Deps> = {}): Harness {
  const pending: Promise<unknown>[] = [];
  const sent: Sent[] = [];
  const logs: Record<string, unknown>[] = [];
  const ctx = { waitUntil: (promise: Promise<unknown>) => pending.push(promise), passThroughOnException() {} };
  const base = liveDeps(env, ctx as unknown as ExecutionContext);
  const deps: Deps = {
    ...base,
    requireAttest: false,
    providerKeys: { openai: "test-openai", anthropic: "test-anthropic", parallel: "test-parallel", brave: "test-brave" },
    fetch: async (input, init) => {
      const request = { url: String(input), redirect: init?.redirect, headers: Object.fromEntries(new Headers(init?.headers).entries()), body: JSON.parse(String(init?.body)) };
      sent.push(request);
      return script(request, sent.length);
    },
    log: (event) => logs.push(event),
    keepaliveMs: 60_000,
    ...overrides,
  };
  return {
    deps,
    sent,
    logs,
    async settle() {
      while (pending.length) await Promise.allSettled(pending.splice(0));
    },
  };
}

/** A text/event-stream response that delivers its bytes in small pieces, to exercise every parser boundary. */
export function sse(events: Record<string, unknown>[], piece = 7): Response {
  return new Response(chunked(sseText(events), piece), { headers: { "content-type": "text/event-stream" } });
}

export const sseText = (events: Record<string, unknown>[]) =>
  events.map((event) => `event: ${event.type}\ndata: ${JSON.stringify(event)}\n\n`).join("");

export function chunked(text: string, piece = 7): ReadableStream<Uint8Array> {
  const bytes = utf8(text);
  let offset = 0;
  return new ReadableStream<Uint8Array>({
    pull(controller) {
      if (offset >= bytes.length) return controller.close();
      controller.enqueue(bytes.slice(offset, offset + piece));
      offset += piece;
    },
  });
}

// OpenAI Responses

export const usage = { input_tokens: 2000, input_tokens_details: { cached_tokens: 1000 }, output_tokens: 300, output_tokens_details: { reasoning_tokens: 200 } };

const reasoning = (id: string) => ({ type: "reasoning", id, summary: [], encrypted_content: `enc-${id}` });

/** A Responses call that asks for tools. */
export function toolCallEvents(calls: { id: string; name: string; arguments: Record<string, unknown> }[]) {
  const items = [reasoning("rs_tools"), ...calls.map((call, index) => ({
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

/** A Responses call that answers with `text`, streamed in pieces. */
export function answerEvents(text: string) {
  const message = { type: "message", id: "msg_1", role: "assistant", status: "completed", content: [{ type: "output_text", text, annotations: [] }] };
  return [
    { type: "response.created", response: { status: "in_progress" } },
    { type: "response.output_item.added", output_index: 0, item: { ...message, status: "in_progress", content: [] } },
    ...pieces(text, 5).map((delta) => ({ type: "response.output_text.delta", output_index: 0, content_index: 0, item_id: "msg_1", delta })),
    { type: "response.output_item.done", output_index: 0, item: message },
    { type: "response.completed", response: { status: "completed", output: [reasoning("rs_answer"), message], usage } },
  ];
}

// Anthropic Messages

export const messagesUsage = { input_tokens: 500, cache_read_input_tokens: 1500, cache_creation_input_tokens: 200, output_tokens: 1 };

/** A Messages call that thinks, then calls tools (`stop` tool_use) or answers with `text` (`stop` end_turn). */
export function messagesEvents(options: { tools?: { id: string; name: string; input: Record<string, unknown> }[]; text?: string; stop?: string }) {
  const blocks: Record<string, unknown>[][] = [[
    { type: "content_block_start", content_block: { type: "thinking", thinking: "", signature: "" } },
    { type: "content_block_delta", delta: { type: "thinking_delta", thinking: "Looking at the numbers." } },
    { type: "content_block_delta", delta: { type: "signature_delta", signature: "sig" } },
  ]];
  if (options.text) {
    blocks.push([
      { type: "content_block_start", content_block: { type: "text", text: "" } },
      ...pieces(options.text, 5).map((text) => ({ type: "content_block_delta", delta: { type: "text_delta", text } })),
    ]);
  }
  for (const tool of options.tools ?? []) {
    blocks.push([
      { type: "content_block_start", content_block: { type: "tool_use", id: tool.id, name: tool.name, input: {} } },
      { type: "content_block_delta", delta: { type: "input_json_delta", partial_json: JSON.stringify(tool.input) } },
    ]);
  }
  return [
    { type: "message_start", message: { id: "msg_1", type: "message", role: "assistant", content: [], usage: messagesUsage } },
    ...blocks.flatMap((events, index) => [
      ...events.map((event) => ({ ...event, index })),
      { type: "content_block_stop", index },
    ]),
    { type: "ping" },
    { type: "message_delta", delta: { stop_reason: options.stop ?? (options.tools ? "tool_use" : "end_turn") }, usage: { output_tokens: 420 } },
    { type: "message_stop" },
  ];
}

function pieces(text: string, size: number): string[] {
  const out: string[] = [];
  for (let index = 0; index < text.length; index += size) out.push(text.slice(index, index + size));
  return out;
}

/** Reads a whole event stream into [name, data] pairs; comments come back as [":", text]. */
export async function readEvents(response: Response): Promise<[string, any][]> {
  const text = await response.text();
  return text.split("\n\n").filter(Boolean).map((block) => {
    if (block.startsWith(":")) return [":", block.slice(1).trim()];
    const name = /^event: (.*)$/m.exec(block)?.[1] ?? "";
    const data = /^data: (.*)$/m.exec(block)?.[1] ?? "null";
    return [name, JSON.parse(data)];
  });
}

const TABLES = [
  "runs", "calls", "adjust", "periods", "wallets", "accounts", "feedback", "spend", "packs", "storekit_refunds", "purchases", "installs",
  "admin_changes", "admin_links", "alerts", "policy_draft",
];

export async function resetDb() {
  await env.DB.batch([
    ...TABLES.map((table) => env.DB.prepare(`DELETE FROM ${table}`)),
    env.DB.prepare(`DELETE FROM policies WHERE version > ${BASE_VERSION}`),
    env.DB.prepare("DELETE FROM models WHERE id LIKE 'test-%'"),
    env.DB.prepare("UPDATE models SET multiplier = 1.5"),
    env.DB.prepare(
      `UPDATE valves SET value = CASE key
         WHEN 'paused' THEN '' WHEN 'pool_free_usd' THEN 5 WHEN 'pool_paid_usd' THEN 20 WHEN 'promised_multiple' THEN 10
         WHEN 'search_provider' THEN 'parallel' WHEN 'search_usd_parallel' THEN 0.001 WHEN 'search_usd_brave' THEN 0.005
         WHEN 'search_multiplier' THEN 1 WHEN 'byok_daily_searches' THEN 30 WHEN 'feedback_daily' THEN 20
         WHEN 'test_packs_per_month' THEN 3 WHEN 'min_build' THEN 1 END`,
    ),
  ]);
}

export async function setValve(key: string, value: number | string) {
  await env.DB.prepare("UPDATE valves SET value = ?2 WHERE key = ?1").bind(key, value).run();
}

/** The policy version the migrations leave current, which every test starts from. */
export const BASE_VERSION = 3;

/** The starting rules (`BASE_VERSION`), as JSON to edit. */
export async function startingRules(): Promise<any> {
  const row = await env.DB.prepare("SELECT body FROM policies WHERE version = ?1").bind(BASE_VERSION).first<{ body: string }>();
  return JSON.parse(row!.body);
}

// Versions are cached per isolate once read, so every test publishes under a version no other test used.
let nextVersion = BASE_VERSION + 1 + Math.floor(Math.random() * 1_000) * 1_000;

/** Publishes the starting rules changed by `edit` as the current version; returns the version. */
export async function publishRules(edit: (rules: any) => void): Promise<number> {
  const rules = await startingRules();
  edit(rules);
  const body = JSON.stringify(parsePolicy(rules));
  const version = nextVersion++;
  await env.DB.prepare("INSERT INTO policies (version, body, published_at) VALUES (?1, ?2, ?3)").bind(version, body, new Date().toISOString()).run();
  return version;
}
