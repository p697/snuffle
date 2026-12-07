// Who is asking (the Apple Account behind the AppTransaction), which plan they are on, and the account the app shows:
// the credits left of the cycle, what went today, when the cycle comes back, the packs held, and what the plan can do
// (PROTOCOL.md, "Account").
import type { Deps } from "./deps.ts";
import { ApiError } from "./http.ts";
import { DAY_MS, type PlanName, type Policy, routeFor } from "./policy.ts";
import { PROTOCOL_OF } from "./relay/providers.ts";
import type { AccountRequest, Caller, Protocol, RateRequest, RunRequest, Signed } from "./request.ts";
import type { Config, WalletState } from "./store.ts";
import {
  grantsPro,
  InvalidTransaction,
  PACK_PRODUCT,
  type SignedTransaction,
  verifyAppTransaction,
  verifySignedTransaction,
} from "./storekit.ts";

export interface Account {
  plan: PlanName;
  /** Credits, as whole numbers. */
  credits: {
    /** Left of the cycle's allowance (0 once it is used, even when a run went past it). */
    left: number;
    /** The cycle's allowance. */
    allowance: number;
    /** Used since the person's midnight, packs included. */
    today: number;
    /** From packs and grants, used once the cycle's are gone; they never expire. */
    bonus: number;
    /** What one pack adds. */
    pack: number;
  };
  /** When the cycle's allowance comes back, and how many days a cycle lasts. */
  resetsAt: string;
  cycleDays: number;
  state: "ok" | "low" | "out";
  /** What the paywall promises: Pro's allowance is this many times the free plan's. */
  proMultiple: number;
  /** The allowances of the free plan and of Pro, for the paywall. */
  freeAllowance: number;
  proAllowance: number;
  /** The features the plan has, and how each talks to the model (null: it runs without one). */
  features: Record<string, { protocol: Protocol | null; arm: string; searches: number }>;
  tasks: number;
  /** The scheduled tasks the free plan and Pro keep, for the paywall. */
  freeTasks: number;
  proTasks: number;
  byok: boolean;
  /** Free test packs the account can still take this month; null while they are off. */
  testPacks: { left: number } | null;
  redeemed: string[];
}

/** Test evidence wins if the app and its active entitlement disagree. */
export function reportingEnvironment(app: string, purchase = app) {
  if (app === "Xcode" || purchase === "Xcode") return "Xcode";
  if (app === "Sandbox" || purchase === "Sandbox") return "Sandbox";
  return app === "Production" && purchase === "Production" ? "Production" : "Unknown";
}

export interface Asker {
  environment: ReturnType<typeof reportingEnvironment>;
  accountId: string;
  plan: PlanName;
  /** The verified Pro transaction behind the plan. */
  transaction: SignedTransaction | null;
}

/** The account and plan of a request. Throws 403 `account` when it has no usable AppTransaction. */
export async function identify(signed: Signed, caller: Caller, deps: Deps): Promise<Asker> {
  const [app, pro] = await Promise.all([accountOfRequest(signed.appTransaction, caller, deps), resolvePlan(signed.entitlement, deps)]);
  return { accountId: app.appTransactionId, environment: reportingEnvironment(app.environment, pro.transaction?.environment), ...pro };
}

async function accountOfRequest(jws: string | null, caller: Caller, deps: Deps) {
  if (jws) {
    try {
      return await verifyAppTransaction(jws, deps.storeKit(deps.now()));
    } catch (error) {
      deps.log({ event: "app_transaction", result: "invalid", reason: reason(error) });
    }
  }
  if (deps.installAccounts) return { appTransactionId: `install:${caller.installId}`, environment: "Xcode" };
  throw new ApiError("account", "a valid appTransaction is required");
}

/**
 * The plan the entitlement proves. A missing, invalid or expired purchase is the free plan rather than an error,
 * so the app always gets an account to show.
 */
async function resolvePlan(jws: string | null, deps: Deps): Promise<{ plan: PlanName; transaction: SignedTransaction | null }> {
  const free = { plan: "free" as const, transaction: null };
  if (!jws) return free;
  const now = deps.now();
  let transaction: SignedTransaction;
  try {
    transaction = await verifySignedTransaction(jws, deps.storeKit(now));
  } catch (error) {
    deps.log({ event: "entitlement", result: "invalid", reason: reason(error) });
    return free;
  }
  if (!grantsPro(transaction, now)) return free;
  const plan = transaction.productId === "ai.snuffle.pro.lifetime" ? "lifetime" : transaction.trial ? "trial" : "pro";
  return { plan, transaction };
}

const reason = (error: unknown) => error instanceof InvalidTransaction ? error.message : "error";

/** Verified pack transactions among those the app sent; others are skipped (and stay unfinished in the app). */
async function verifyPacks(packs: string[], deps: Deps): Promise<SignedTransaction[]> {
  const now = deps.now();
  const verified: SignedTransaction[] = [];
  for (const jws of packs) {
    try {
      const transaction = await verifySignedTransaction(jws, deps.storeKit(now));
      if (transaction.productId === PACK_PRODUCT && transaction.transactionId) verified.push(transaction);
    } catch {
      deps.log({ event: "pack", result: "invalid" });
    }
  }
  return verified;
}

/** The account's wallet and cycle, the current rules, and the limit its plan gives now. */
export interface Wallet {
  state: WalletState;
  policy: Policy;
  limit: number;
  /** The stored cycle has another plan or limit (an upgrade, an expiry, the admin's override, newer rules). */
  changed: boolean;
}

export async function openWallet(asker: Asker, signed: Signed, config: Config, deps: Deps, runId?: string): Promise<Wallet> {
  const now = deps.now();
  const { policy } = config;
  const state = await deps.store.open({
    accountId: asker.accountId,
    environment: asker.environment,
    plan: asker.plan,
    now,
    dayStart: dayStartOf(signed, now),
    cycleMs: policy.cycleDays * DAY_MS,
    limit: policy.plans[asker.plan].allowance,
    runId,
  });
  const limit = state.allowanceOverride ?? policy.plans[asker.plan].allowance;
  return { state, policy, limit, changed: limit !== state.limit || state.plan !== asker.plan };
}

/** Stores the cycle's plan and limit when they changed, so every later check counts against them. */
export async function settle(wallet: Wallet, asker: Asker, deps: Deps): Promise<void> {
  if (!wallet.changed) return;
  await deps.store.saveLimit(wallet.state.periodId, asker.plan, wallet.limit);
  wallet.state.limit = wallet.limit;
  wallet.state.plan = asker.plan;
  wallet.changed = false;
}

/** The person's midnight as the app sent it, if it is within the last 36 hours; otherwise UTC midnight. */
function dayStartOf(signed: Signed, now: Date): Date {
  const sent = signed.dayStart?.getTime();
  if (sent !== undefined && sent <= now.getTime() + 300_000 && sent > now.getTime() - 36 * 3_600_000) return signed.dayStart!;
  return new Date(`${now.toISOString().slice(0, 10)}T00:00:00.000Z`);
}

const iso = (ms: number) => new Date(ms).toISOString().replace(/\.\d{3}Z$/, "Z");

export function accountOf(asker: Asker, wallet: Wallet, config: Config, redeemed: string[] = []): Account {
  const { state, policy, limit } = wallet;
  const plan = policy.plans[asker.plan];
  const left = Math.max(0, limit - state.used);
  const bonus = Math.max(0, state.bonus);
  const features: Account["features"] = {};
  for (const feature of plan.features) {
    const route = routeFor(policy, asker.plan, feature, state.walletId);
    if (!route) continue;
    const model = route.arm.model ? config.models.get(route.arm.model) : undefined;
    features[feature] = { protocol: model ? PROTOCOL_OF[model.provider] : null, arm: route.arm.name, searches: route.arm.searches };
  }
  return {
    plan: asker.plan,
    // Whole credits, rounded down: the app never shows a credit that is not there.
    credits: {
      left: Math.floor(left),
      allowance: limit,
      today: Math.round(state.today),
      bonus: Math.floor(bonus),
      pack: policy.pack,
    },
    resetsAt: iso(state.endMs),
    cycleDays: policy.cycleDays,
    state: left <= 0 && bonus <= 0 ? "out" : left + bonus < limit * 0.2 ? "low" : "ok",
    proMultiple: config.promised_multiple,
    freeAllowance: policy.plans.free.allowance,
    proAllowance: policy.plans.pro.allowance,
    features,
    tasks: plan.tasks,
    freeTasks: policy.plans.free.tasks,
    proTasks: policy.plans.pro.tasks,
    byok: plan.byok,
    testPacks: config.test_packs_per_month > 0 ? { left: Math.max(0, config.test_packs_per_month - state.testPacks) } : null,
    redeemed,
  };
}

/** The account as it stands now (read again after something changed it). */
export async function currentAccount(asker: Asker, signed: Signed, config: Config, deps: Deps, redeemed: string[] = []): Promise<Account> {
  const wallet = await openWallet(asker, signed, config, deps);
  await settle(wallet, asker, deps);
  return accountOf(asker, wallet, config, redeemed);
}

/** POST /api/v1/ask/account: note the Pro purchase, redeem the packs the app sent, then the account as it stands. */
export async function handleAccount(caller: Caller, request: AccountRequest, config: Config, deps: Deps) {
  const asker = await identify(request, caller, deps);
  if (asker.transaction) await deps.store.savePurchase(asker.transaction, asker.accountId);
  const wallet = await openWallet(asker, request, config, deps);
  await settle(wallet, asker, deps);
  const packs = await verifyPacks(request.packs, deps);
  if (packs.length === 0) return accountOf(asker, wallet, config);
  const redeemed = await deps.store.redeemPacks(asker.accountId, wallet.state.walletId, packs, config.policy.pack, deps.now());
  return currentAccount(asker, request, config, deps, redeemed);
}

/**
 * POST /api/v1/ask/test-pack: until packs are on sale, a test build takes one for free, within the monthly limit.
 * The app offers it only outside App Store builds; the limit and the pools bound what it can cost.
 */
export async function handleTestPack(caller: Caller, request: Signed, config: Config, deps: Deps) {
  if (!(config.test_packs_per_month > 0)) throw new ApiError("not_found", "test packs are off");
  const asker = await identify(request, caller, deps);
  const wallet = await openWallet(asker, request, config, deps);
  const granted = await deps.store.grantTestPack(
    asker.accountId,
    wallet.state.walletId,
    config.policy.pack,
    config.test_packs_per_month,
    deps.now(),
  );
  deps.log({ event: "test_pack", result: granted ? "granted" : "limit" });
  if (!granted) throw new ApiError("busy", "no test packs left this month");
  return currentAccount(asker, request, config, deps);
}

/**
 * POST /api/v1/ask/stop: the person stopped a run. Between model calls (the phone running tools) no stream is open
 * for the server to see close, so the app says so.
 */
export async function handleStop(caller: Caller, request: RunRequest, config: Config, deps: Deps) {
  const asker = await identify(request, caller, deps);
  await deps.store.stop(request.runId, asker.accountId, deps.now());
  return currentAccount(asker, request, config, deps);
}

/** POST /api/v1/ask/rate: 👍 or 👎 on a run of this account, or taking it back. */
export async function handleRate(caller: Caller, request: RateRequest, deps: Deps): Promise<Response> {
  const asker = await identify(request, caller, deps);
  if (!(await deps.store.rate(request.runId, asker.accountId, request.rating))) throw new ApiError("not_found", "no such run");
  deps.log({ event: "rate", rating: request.rating });
  return new Response(null, { status: 204 });
}
