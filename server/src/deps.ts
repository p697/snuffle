// What the handlers need, built from the Worker's bindings in production and from test doubles in tests.
import type { X509Certificate } from "@peculiar/x509";
import { challengeKey } from "./keys.ts";
import { Store } from "./store.ts";
import type { VerifyOptions } from "./storekit.ts";

/** The server's keys for the official model providers and web search; a missing one turns its part off. */
export interface ProviderKeys {
  openai?: string;
  anthropic?: string;
  parallel?: string;
  brave?: string;
}

export interface Deps {
  store: Store;
  now(): Date;
  /** Team id + bundle id: the App ID App Attest keys belong to. */
  appId: string;
  requireAttest: boolean;
  /** Local runs and tests: a request without a usable AppTransaction counts its install as the account. */
  installAccounts: boolean;
  /** StoreKit verification options at a given time. */
  storeKit(now: Date): VerifyOptions;
  /** Test hook: a different App Attestation root. */
  attestRoot?: X509Certificate;
  /** Null when ASK_CHALLENGE_KEY is missing or malformed: App Attest is then unavailable. */
  challengeKey(): Promise<CryptoKey | null>;
  providerKeys: ProviderKeys;
  fetch: typeof fetch;
  waitUntil(promise: Promise<unknown>): void;
  /** Metadata only: never question, answer, context, tool output or search text. */
  log(event: Record<string, unknown>): void;
  /** How long the relayed stream may stay quiet before the server sends a keepalive comment. */
  keepaliveMs: number;
}

export function liveDeps(env: Env, ctx: ExecutionContext): Deps {
  const appId = env.APPLE_APP_ID;
  const bundleId = appId.slice(appId.indexOf(".") + 1);
  const allowXcode = env.SNUFFLE_ALLOW_XCODE_TRANSACTIONS === "true";
  return {
    store: new Store(env.DB),
    now: () => new Date(),
    appId,
    requireAttest: env.ASK_REQUIRE_ATTEST !== "false",
    installAccounts: env.ASK_INSTALL_ACCOUNTS === "true",
    storeKit: (now) => ({ bundleId, now, allowXcode }),
    challengeKey: async () => {
      if (!env.ASK_CHALLENGE_KEY) return null;
      try {
        return await challengeKey(env.ASK_CHALLENGE_KEY);
      } catch {
        console.error("ASK_CHALLENGE_KEY is not 32 bytes of base64");
        return null;
      }
    },
    providerKeys: {
      openai: env.SNUFFLE_OPENAI_API_KEY || undefined,
      anthropic: env.SNUFFLE_ANTHROPIC_API_KEY || undefined,
      parallel: env.SNUFFLE_PARALLEL_API_KEY || undefined,
      brave: env.SNUFFLE_BRAVE_API_KEY || undefined,
    },
    fetch: (input, init) => fetch(input, init),
    waitUntil: (promise) => ctx.waitUntil(promise),
    log: (event) => console.log(JSON.stringify(event)),
    keepaliveMs: 15_000,
  };
}
