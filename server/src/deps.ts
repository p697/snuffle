// What the handlers need, built from the Worker's bindings in production and from test doubles in tests.
import type { X509Certificate } from "@peculiar/x509";
import { type Keys, deriveKeys } from "./keys.ts";
import { Store } from "./store.ts";
import type { VerifyOptions } from "./storekit.ts";

/** Secrets set with `wrangler secret put`. */
export interface Secrets {
  SNUFFLE_OPENAI_API_KEY?: string;
  /** Base64 of 32 random bytes; keys the question state and App Attest challenges. */
  ASK_STATE_KEY?: string;
}

export type AppEnv = Env & Secrets;

export interface ModelSettings {
  apiKey: string;
  model: string;
  effort: string;
  baseUrl: string;
}

export interface Deps {
  store: Store;
  now(): Date;
  /** Team id + bundle id: the App ID App Attest keys belong to. */
  appId: string;
  requireAttest: boolean;
  /** StoreKit verification options at a given time. */
  storeKit(now: Date): VerifyOptions;
  /** Test hook: a different App Attestation root. */
  attestRoot?: X509Certificate;
  /** Null when ASK_STATE_KEY is missing or malformed: the ask endpoints are then unavailable. */
  keys(): Promise<Keys | null>;
  /** Null when no OpenAI key is set. */
  model: ModelSettings | null;
  fetch: typeof fetch;
  waitUntil(promise: Promise<unknown>): void;
  /** Metadata only: never question, answer, context or tool output text. */
  log(event: Record<string, unknown>): void;
  /** How often the event stream sends a progress event while the model is silent. */
  keepaliveMs: number;
}

export function liveDeps(env: AppEnv, ctx: ExecutionContext): Deps {
  const appId = env.APPLE_APP_ID;
  const bundleId = appId.slice(appId.indexOf(".") + 1);
  const allowXcode = env.SNUFFLE_ALLOW_XCODE_TRANSACTIONS === "true";
  return {
    store: new Store(env.DB),
    now: () => new Date(),
    appId,
    requireAttest: env.ASK_REQUIRE_ATTEST !== "false",
    storeKit: (now) => ({ bundleId, now, allowXcode }),
    keys: async () => {
      if (!env.ASK_STATE_KEY) return null;
      try {
        return await deriveKeys(env.ASK_STATE_KEY);
      } catch {
        console.error("ASK_STATE_KEY is not 32 bytes of base64");
        return null;
      }
    },
    model: env.SNUFFLE_OPENAI_API_KEY
      ? { apiKey: env.SNUFFLE_OPENAI_API_KEY, model: env.ASK_MODEL, effort: env.ASK_EFFORT, baseUrl: "https://api.openai.com/v1" }
      : null,
    fetch: (input, init) => fetch(input, init),
    waitUntil: (promise) => ctx.waitUntil(promise),
    log: (event) => console.log(JSON.stringify(event)),
    keepaliveMs: 15_000,
  };
}
