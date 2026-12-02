// Which plan a request is on, and the account the app shows: questions left from the trial, the subscription
// month or lifetime grant, and packs.
import type { Deps } from "./deps.ts";
import { ApiError } from "./http.ts";
import type { AccountRequest, EntitlementRequest } from "./request.ts";
import type { Config, Plan, Usage } from "./store.ts";
import { grantsPro, InvalidTransaction, PACK_PRODUCT, type SignedTransaction, verifySignedTransaction } from "./storekit.ts";

export interface Account {
  plan: "free" | "subscription" | "lifetime";
  trial: { used: number; limit: number };
  allowance: { used: number; limit: number; resetsAt: string | null } | null;
  packs: { left: number };
  /** Free test packs the install can still take this month; null while they are off. */
  testPacks: { left: number } | null;
  state: "ok" | "low" | "out";
  level: number;
  redeemed: string[];
}

/**
 * The plan the entitlement proves. A missing, invalid, expired or over-shared purchase is the free plan rather
 * than an error, so the app always gets an account to show.
 */
export async function resolvePlan(jws: string | null, installId: string, deps: Deps): Promise<Plan> {
  if (!jws) return { kind: "free" };
  const now = deps.now();
  let transaction: SignedTransaction;
  try {
    transaction = await verifySignedTransaction(jws, deps.storeKit(now));
  } catch (error) {
    deps.log({ event: "entitlement", result: "invalid", reason: error instanceof InvalidTransaction ? error.message : "error" });
    return { kind: "free" };
  }
  if (!grantsPro(transaction, now)) return { kind: "free" };
  if ((await deps.store.linkPurchase(transaction, installId)) !== "ok") {
    deps.log({ event: "entitlement", result: "shared" });
    return { kind: "free" };
  }
  const purchaseId = transaction.originalTransactionId;
  if (transaction.productId === "ai.snuffle.pro.lifetime") return { kind: "lifetime", purchaseId };
  const { start, end } = subscriptionMonth(transaction.purchaseDate, now);
  return { kind: "subscription", purchaseId, windowStart: start, windowEnd: end };
}

/** Verified pack transactions among those the app sent; others are skipped (and stay unfinished in the app). */
export async function verifyPacks(packs: string[], deps: Deps): Promise<SignedTransaction[]> {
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
 * The subscription month `now` falls in. Months count from the transaction's purchase date and keep its day of the
 * month and time, so they follow the billing day; a day the month lacks (the 31st) falls on its last day.
 */
export function subscriptionMonth(purchase: Date, now: Date): { start: Date; end: Date } {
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
  const allowance = plan.kind === "subscription"
    ? { used: Math.min(usage.allowanceUsed, config.monthly_questions), limit: config.monthly_questions, resetsAt: iso(plan.windowEnd) }
    : plan.kind === "lifetime"
    ? { used: Math.min(usage.grantUsed, config.lifetime_grant), limit: config.lifetime_grant, resetsAt: null }
    : null;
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
  };
}

/** POST /api/v1/ask/account: redeem the packs the app sent, then the account as it stands. */
export async function handleAccount(installId: string, request: AccountRequest, config: Config, deps: Deps) {
  const plan = await resolvePlan(request.entitlement, installId, deps);
  const now = deps.now();
  const redeemed = await deps.store.redeemPacks(installId, await verifyPacks(request.packs, deps), now);
  return accountOf(plan, await deps.store.usage(installId, plan, now), config, redeemed);
}

/**
 * POST /api/v1/ask/test-pack: until packs are on sale, a test build takes one for free, within the monthly limit.
 * The app offers it only outside App Store builds; the limit and the daily spend ceiling bound what it can cost.
 */
export async function handleTestPack(installId: string, request: EntitlementRequest, config: Config, deps: Deps) {
  if (!(config.test_packs_per_month > 0)) throw new ApiError("not_found", "test packs are off");
  const plan = await resolvePlan(request.entitlement, installId, deps);
  const now = deps.now();
  const granted = await deps.store.grantTestPack(installId, now);
  deps.log({ event: "test_pack", result: granted ? "granted" : "limit" });
  if (!granted) throw new ApiError("busy", "no test packs left this month");
  return accountOf(plan, await deps.store.usage(installId, plan, now), config);
}
