// Who is asking (the Apple Account behind the AppTransaction), which plan they are on, and the account the app
// shows: questions left from the trial, the Pro month and packs.
import type { Deps } from "./deps.ts";
import { ApiError } from "./http.ts";
import type { AccountRequest, Caller, Signed, StopRequest } from "./request.ts";
import type { Config, Plan, Usage } from "./store.ts";
import {
  grantsPro,
  InvalidTransaction,
  PACK_PRODUCT,
  type SignedTransaction,
  verifyAppTransaction,
  verifySignedTransaction,
} from "./storekit.ts";

export interface Account {
  plan: "free" | "subscription" | "lifetime";
  trial: { used: number; limit: number };
  allowance: { used: number; limit: number; resetsAt: string } | null;
  packs: { left: number };
  /** Free test packs the account can still take this month; null while they are off. */
  testPacks: { left: number } | null;
  state: "ok" | "low" | "out";
  level: number;
  redeemed: string[];
  /** How official questions talk to the model now; null while no official model is configured. */
  official: { protocol: "responses" | "messages" } | null;
}

export interface Asker {
  accountId: string;
  plan: Plan;
  /** The verified Pro transaction behind the plan. */
  transaction: SignedTransaction | null;
}

/** The account and plan of a request. Throws 403 `account` when it has no usable AppTransaction. */
export async function identify(signed: Signed, caller: Caller, deps: Deps): Promise<Asker> {
  const [accountId, pro] = await Promise.all([accountOfRequest(signed.appTransaction, caller, deps), resolvePlan(signed.entitlement, deps)]);
  return { accountId, ...pro };
}

async function accountOfRequest(jws: string | null, caller: Caller, deps: Deps): Promise<string> {
  if (jws) {
    try {
      return (await verifyAppTransaction(jws, deps.storeKit(deps.now()))).appTransactionId;
    } catch (error) {
      deps.log({ event: "app_transaction", result: "invalid", reason: reason(error) });
    }
  }
  if (deps.installAccounts) return `install:${caller.installId}`;
  throw new ApiError("account", "a valid appTransaction is required");
}

/**
 * The plan the entitlement proves. A missing, invalid or expired purchase is the free plan rather than an error,
 * so the app always gets an account to show.
 */
async function resolvePlan(jws: string | null, deps: Deps): Promise<{ plan: Plan; transaction: SignedTransaction | null }> {
  const free = { plan: { kind: "free" } as Plan, transaction: null };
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
  const { start, end } = purchaseMonth(transaction.purchaseDate, now);
  return {
    plan: {
      kind: transaction.productId === "ai.snuffle.pro.lifetime" ? "lifetime" : "subscription",
      purchaseId: transaction.originalTransactionId,
      windowStart: start,
      windowEnd: end,
    },
    transaction,
  };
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

/**
 * The month of a purchase that `now` falls in. Months count from the transaction's purchase date and keep its day
 * of the month and time, so a subscription's follow its billing day; a day the month lacks (the 31st) falls on its
 * last day.
 */
export function purchaseMonth(purchase: Date, now: Date): { start: Date; end: Date } {
  let months = (now.getUTCFullYear() - purchase.getUTCFullYear()) * 12 + now.getUTCMonth() - purchase.getUTCMonth();
  if (addMonths(purchase, months).getTime() > now.getTime()) months -= 1;
  months = Math.max(0, months);
  return { start: addMonths(purchase, months), end: addMonths(purchase, months + 1) };
}

export function addMonths(date: Date, months: number): Date {
  const year = date.getUTCFullYear();
  const month = date.getUTCMonth() + months;
  const lastDay = new Date(Date.UTC(year, month + 1, 0)).getUTCDate();
  return new Date(Date.UTC(
    year,
    month,
    Math.min(date.getUTCDate(), lastDay),
    date.getUTCHours(),
    date.getUTCMinutes(),
    date.getUTCSeconds(),
    date.getUTCMilliseconds(),
  ));
}

const iso = (date: Date) => date.toISOString().replace(/\.\d{3}Z$/, "Z");

export function accountOf(plan: Plan, usage: Usage, config: Config, redeemed: string[] = []): Account {
  const trial = { used: Math.min(usage.trialUsed, config.trial_questions), limit: config.trial_questions };
  const allowance = plan.kind === "free"
    ? null
    : { used: Math.min(usage.allowanceUsed, config.monthly_questions), limit: config.monthly_questions, resetsAt: iso(plan.windowEnd) };
  const ofPlan = allowance ?? trial;
  const packsLeft = Math.max(0, usage.packsLeft);
  const left = ofPlan.limit - ofPlan.used + packsLeft;
  // The bar measures against the plan's questions; packs on top keep it full until the plan's share is all that is
  // left, and carry it on their own once the plan is used up.
  const level = ofPlan.limit > 0 ? Math.min(1, left / ofPlan.limit) : left > 0 ? 1 : 0;
  return {
    plan: plan.kind,
    trial,
    allowance,
    packs: { left: packsLeft },
    testPacks: config.test_packs_per_month > 0
      ? { left: Math.max(0, config.test_packs_per_month - usage.testPacks) }
      : null,
    state: left <= 0 ? "out" : level < 0.2 ? "low" : "ok",
    level: Math.round(level * 100) / 100,
    redeemed,
    official: config.model ? { protocol: config.model.provider === "anthropic" ? "messages" : "responses" } : null,
  };
}

export async function currentAccount(asker: Asker, config: Config, deps: Deps, redeemed: string[] = []): Promise<Account> {
  return accountOf(asker.plan, await deps.store.usage(asker.accountId, asker.plan, deps.now()), config, redeemed);
}

/** POST /api/v1/ask/account: note the Pro purchase, redeem the packs the app sent, then the account as it stands. */
export async function handleAccount(caller: Caller, request: AccountRequest, config: Config, deps: Deps) {
  const asker = await identify(request, caller, deps);
  if (asker.transaction) await deps.store.savePurchase(asker.transaction, asker.accountId);
  const redeemed = await deps.store.redeemPacks(asker.accountId, await verifyPacks(request.packs, deps), deps.now());
  return currentAccount(asker, config, deps, redeemed);
}

/**
 * POST /api/v1/ask/test-pack: until packs are on sale, a test build takes one for free, within the monthly limit.
 * The app offers it only outside App Store builds; the limit and the daily spend ceiling bound what it can cost.
 */
export async function handleTestPack(caller: Caller, request: Signed, config: Config, deps: Deps) {
  if (!(config.test_packs_per_month > 0)) throw new ApiError("not_found", "test packs are off");
  const asker = await identify(request, caller, deps);
  const granted = await deps.store.grantTestPack(asker.accountId, deps.now());
  deps.log({ event: "test_pack", result: granted ? "granted" : "limit" });
  if (!granted) throw new ApiError("busy", "no test packs left this month");
  return currentAccount(asker, config, deps);
}

/**
 * POST /api/v1/ask/stop: the person stopped a question. Between model calls (the phone running tools) no stream is
 * open for the server to see close, so the app says so, and the unit comes back now rather than after 10 minutes.
 */
export async function handleStop(caller: Caller, request: StopRequest, config: Config, deps: Deps) {
  const asker = await identify(request, caller, deps);
  await deps.store.stop(request.questionId, asker.accountId, deps.now());
  return currentAccount(asker, config, deps);
}
