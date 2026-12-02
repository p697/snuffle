// Bookkeeping in D1. D1 runs one statement at a time per database and each batch as a transaction, so every
// decision below is a single conditional write: parallel requests cannot both slip under a limit.
import type { SignedTransaction } from "./storekit.ts";

export interface Config {
  daily_usd_ceiling: number;
  trial_questions: number;
  monthly_questions: number;
  lifetime_grant: number;
  pack_questions: number;
  max_installs_per_purchase: number;
  install_daily_questions: number;
  min_build: number;
  /** Free test packs per install and UTC month while packs are not on sale; 0 turns them off. */
  test_packs_per_month: number;
}

export type Plan =
  | { kind: "free" }
  | { kind: "subscription"; purchaseId: string; windowStart: Date; windowEnd: Date }
  | { kind: "lifetime"; purchaseId: string };

export type Source = "allowance" | "grant" | "trial" | "pack";

export interface Usage {
  trialUsed: number;
  allowanceUsed: number;
  grantUsed: number;
  packsLeft: number;
  /** Test packs taken this UTC month. */
  testPacks: number;
}

/** A running question gives its unit back after this long without a model call (PROTOCOL: 10 minutes). */
export const IDLE_MS = 10 * 60_000;

export interface Claim {
  source: Source;
  /** Model calls started, including the one this claim is for. */
  steps: number;
  webSearches: number;
  createdAt: string;
}

export type ClaimRefusal = "duplicate" | "state" | "busy" | "ceiling" | "out";

export interface StepRecord {
  inputTokens: number;
  cachedTokens: number;
  outputTokens: number;
  reasoningTokens: number;
  webSearches: number;
  toolCalls: number;
  costUsd: number;
}

export type Finish = "answered" | "failed" | "stopped";

// Every plan-dependent statement binds the same first six parameters (see planParams):
// ?1 install id, ?2 plan kind, ?3 purchase id, ?4/?5 subscription month, ?6 idle cutoff.
const HOLDS = `(status = 'answered' OR (status = 'running' AND active_at > ?6))`;
const TRIAL_USED = `(SELECT count(*) FROM questions WHERE install_id = ?1 AND source = 'trial' AND ${HOLDS})`;
const ALLOWANCE_USED = `(SELECT count(*) FROM questions WHERE purchase_id = ?3 AND source = 'allowance'
  AND created_at >= ?4 AND created_at < ?5 AND ${HOLDS})`;
const GRANT_USED = `(SELECT count(*) FROM questions WHERE purchase_id = ?3 AND source = 'grant' AND ${HOLDS})`;
const PACKS_LEFT = `((SELECT coalesce(sum(questions), 0) FROM packs WHERE install_id = ?1 AND revoked_at IS NULL)
  - (SELECT count(*) FROM questions WHERE install_id = ?1 AND source = 'pack' AND ${HOLDS}))`;
/** Test packs the install (?1) took since `month`, the parameter holding the start of the UTC month. */
const testPacks = (month: string) =>
  `(SELECT count(*) FROM packs WHERE install_id = ?1 AND environment = 'test' AND redeemed_at >= ${month})`;
const config = (key: keyof Config) => `(SELECT value FROM app_config WHERE key = '${key}')`;
// The order of PROTOCOL.md: subscription allowance, lifetime grant, trial (free plan only), then packs.
const PICK_SOURCE = `CASE
  WHEN ?2 = 'subscription' AND ${ALLOWANCE_USED} < ${config("monthly_questions")} THEN 'allowance'
  WHEN ?2 = 'lifetime' AND ${GRANT_USED} < ${config("lifetime_grant")} THEN 'grant'
  WHEN ?2 = 'free' AND ${TRIAL_USED} < ${config("trial_questions")} THEN 'trial'
  WHEN ${PACKS_LEFT} > 0 THEN 'pack'
END`;
const UNDER_CEILING = `coalesce((SELECT cost_usd FROM daily_spend WHERE day = ?9), 0) < ${config("daily_usd_ceiling")}`;
const CLAIMED = "RETURNING source, steps, web_searches, created_at";

export class Store {
  constructor(private readonly db: D1Database) {}

  async config(): Promise<Config> {
    const { results } = await this.db.prepare("SELECT key, value FROM app_config").all<{ key: string; value: number }>();
    return Object.fromEntries(results.map((row) => [row.key, row.value])) as unknown as Config;
  }

  // ------------------------------------------------------------------------------------------------------------
  // App Attest keys

  async saveKey(installId: string, keyId: string, publicKey: string, environment: string, now: Date): Promise<void> {
    await this.db.prepare(
      `INSERT INTO installs (install_id, key_id, public_key, counter, environment, attested_at)
       VALUES (?1, ?2, ?3, 0, ?4, ?5)
       ON CONFLICT (install_id) DO UPDATE
          SET key_id = excluded.key_id, public_key = excluded.public_key, counter = 0,
              environment = excluded.environment, attested_at = excluded.attested_at, asserted_at = NULL`,
    ).bind(installId, keyId, publicKey, environment, now.toISOString()).run();
  }

  async key(installId: string): Promise<{ key_id: string; public_key: string; counter: number } | null> {
    return this.db.prepare("SELECT key_id, public_key, counter FROM installs WHERE install_id = ?1").bind(installId)
      .first();
  }

  /** Stores an assertion's counter if it is still higher than the stored one, so a replay can never pass twice. */
  async advanceCounter(installId: string, keyId: string, counter: number, now: Date): Promise<boolean> {
    const row = await this.db.prepare(
      `UPDATE installs SET counter = ?3, asserted_at = ?4
        WHERE install_id = ?1 AND key_id = ?2 AND counter < ?3
       RETURNING counter`,
    ).bind(installId, keyId, counter, now.toISOString()).first();
    return row !== null;
  }

  // ------------------------------------------------------------------------------------------------------------
  // Purchases and packs

  /** Records a verified Pro purchase and links it to the presenting install, unless too many installs share it. */
  async linkPurchase(transaction: SignedTransaction, installId: string): Promise<"ok" | "shared"> {
    const id = transaction.originalTransactionId;
    const [, , linked] = await this.db.batch([
      this.db.prepare(
        `INSERT INTO purchases (original_transaction_id, product_id, environment, purchase_date, expires_at, revoked_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6)
         ON CONFLICT (original_transaction_id) DO UPDATE
            SET product_id = excluded.product_id,
                purchase_date = excluded.purchase_date,
                expires_at = excluded.expires_at,
                revoked_at = excluded.revoked_at,
                last_verified_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')`,
      ).bind(
        id,
        transaction.productId,
        transaction.environment,
        transaction.purchaseDate.toISOString(),
        transaction.expiresDate?.toISOString() ?? null,
        transaction.revocationDate?.toISOString() ?? null,
      ),
      this.db.prepare(
        `INSERT INTO purchase_installs (original_transaction_id, install_id)
         SELECT ?1, ?2
          WHERE (SELECT count(*) FROM purchase_installs WHERE original_transaction_id = ?1)
                < ${config("max_installs_per_purchase")}
         ON CONFLICT DO NOTHING`,
      ).bind(id, installId),
      this.db.prepare("SELECT 1 AS linked FROM purchase_installs WHERE original_transaction_id = ?1 AND install_id = ?2")
        .bind(id, installId),
    ]);
    return linked.results.length > 0 ? "ok" : "shared";
  }

  /**
   * Credits pack transactions once each, to the install that sends them first; a refunded one stops counting.
   * Returns the transaction ids now on record, so the app can finish them.
   */
  async redeemPacks(installId: string, packs: SignedTransaction[], now: Date): Promise<string[]> {
    if (packs.length === 0) return [];
    await this.db.batch(packs.map((pack) =>
      this.db.prepare(
        `INSERT INTO packs (transaction_id, install_id, environment, questions, revoked_at, redeemed_at)
         VALUES (?1, ?2, ?3, ${config("pack_questions")}, ?4, ?5)
         ON CONFLICT (transaction_id) DO UPDATE SET revoked_at = coalesce(packs.revoked_at, excluded.revoked_at)`,
      ).bind(pack.transactionId, installId, pack.environment, pack.revocationDate?.toISOString() ?? null, now.toISOString())
    ));
    return [...new Set(packs.map((pack) => pack.transactionId))];
  }

  /**
   * Credits a free test pack, unless the install already took this month's (or test packs are off: a missing or
   * zero limit grants nothing). Returns whether it did.
   */
  async grantTestPack(installId: string, now: Date): Promise<boolean> {
    const row = await this.db.prepare(
      `INSERT INTO packs (transaction_id, install_id, environment, questions, redeemed_at)
       SELECT ?2, ?1, 'test', ${config("pack_questions")}, ?3
        WHERE ${testPacks("?4")} < ${config("test_packs_per_month")}
       RETURNING transaction_id`,
    ).bind(installId, `test-${crypto.randomUUID()}`, now.toISOString(), utcMonth(now)).first();
    return row !== null;
  }

  // ------------------------------------------------------------------------------------------------------------
  // Questions

  async usage(installId: string, plan: Plan, now: Date): Promise<Usage> {
    const row = await this.db.prepare(
      `SELECT ${TRIAL_USED} AS trial_used, ${ALLOWANCE_USED} AS allowance_used, ${GRANT_USED} AS grant_used,
              ${PACKS_LEFT} AS packs_left, ${testPacks("?7")} AS test_packs`,
    ).bind(...planParams(installId, plan, now), utcMonth(now)).first<Record<string, number>>();
    return {
      trialUsed: row?.trial_used ?? 0,
      allowanceUsed: row?.allowance_used ?? 0,
      grantUsed: row?.grant_used ?? 0,
      packsLeft: row?.packs_left ?? 0,
      testPacks: row?.test_packs ?? 0,
    };
  }

  /**
   * Admits a new question (or a retry of one that failed or stopped) and claims its first model call, choosing
   * where its unit comes from; or says why not. Idempotent per question id.
   */
  async start(input: {
    questionId: string;
    installId: string;
    plan: Plan;
    now: Date;
    toolset: number;
    locale: string | null;
    model: string;
    effort: string;
    maxSteps: number;
  }): Promise<Claim | ClaimRefusal> {
    const { questionId, installId, plan, now, maxSteps } = input;
    const day = utcDay(now);
    const shared = [...planParams(installId, plan, now), questionId, now.toISOString(), day];
    const [, inserted, resumed, why] = await this.db.batch([
      this.sweep(now),
      this.db.prepare(
        `INSERT INTO questions (question_id, install_id, purchase_id, source, day, toolset, locale, model, effort,
                                steps, created_at, active_at)
         SELECT ?7, ?1, CASE WHEN pick_source IN ('allowance', 'grant') THEN ?3 END, pick_source, ?9, ?10, ?11, ?12,
                ?13, 1, ?8, ?8
           FROM (SELECT ${PICK_SOURCE} AS pick_source)
          WHERE pick_source IS NOT NULL
            AND NOT EXISTS (SELECT 1 FROM questions WHERE question_id = ?7)
            AND (SELECT count(*) FROM questions WHERE install_id = ?1 AND day = ?9) < ${config("install_daily_questions")}
            AND ${UNDER_CEILING}
         ${CLAIMED}`,
      ).bind(...shared, input.toolset, input.locale, input.model, input.effort),
      this.resume(shared, maxSteps),
      this.explain(installId, questionId, day),
    ]);
    const claim = claimFrom(inserted) ?? claimFrom(resumed);
    if (claim) return claim;
    const state = why.results[0] as Explanation;
    if (state.owner !== null) {
      const retriable = state.owner === installId && (state.status === "failed" || state.status === "stopped")
        && state.steps < maxSteps;
      if (!retriable) return "duplicate";
    } else if (state.today >= state.daily_limit) {
      return "busy";
    }
    return state.spent >= state.ceiling ? "ceiling" : "out";
  }

  /**
   * Claims the next model call of a question after its tools ran. A question that failed, stopped or idled out
   * first takes a unit again, as a new one would.
   */
  async continue(input: { questionId: string; installId: string; plan: Plan; now: Date; maxSteps: number }): Promise<
    Claim | ClaimRefusal
  > {
    const { questionId, installId, plan, now, maxSteps } = input;
    const day = utcDay(now);
    const shared = [...planParams(installId, plan, now), questionId, now.toISOString(), day];
    const [, running, resumed, why] = await this.db.batch([
      this.sweep(now),
      this.db.prepare(
        `UPDATE questions SET steps = steps + 1, active_at = ?8
          WHERE question_id = ?7 AND install_id = ?1 AND status = 'running' AND active_at > ?6 AND steps < ?10
            AND ${UNDER_CEILING}
         ${CLAIMED}`,
      ).bind(...shared, maxSteps),
      this.resume(shared, maxSteps),
      this.explain(installId, questionId, day),
    ]);
    const claim = claimFrom(running) ?? claimFrom(resumed);
    if (claim) return claim;
    const state = why.results[0] as Explanation;
    if (state.owner !== installId || state.status === "answered" || state.steps >= maxSteps) return "state";
    return state.spent >= state.ceiling ? "ceiling" : "out";
  }

  /** Books one model call's usage and cost; the trigger adds the cost to the day's spend. */
  async recordStep(questionId: string, step: StepRecord): Promise<void> {
    await this.db.prepare(
      `UPDATE questions
          SET input_tokens = input_tokens + ?2, cached_tokens = cached_tokens + ?3, output_tokens = output_tokens + ?4,
              reasoning_tokens = reasoning_tokens + ?5, web_searches = web_searches + ?6, tool_calls = tool_calls + ?7,
              cost_usd = cost_usd + ?8
        WHERE question_id = ?1`,
    ).bind(
      questionId,
      step.inputTokens,
      step.cachedTokens,
      step.outputTokens,
      step.reasoningTokens,
      step.webSearches,
      step.toolCalls,
      step.costUsd,
    ).run();
  }

  /** Ends a running question: answered keeps its unit (the charge), failed and stopped give it back. */
  async finish(questionId: string, status: Finish, now: Date, details: { error?: string; latencyMs?: number } = {}) {
    const row = await this.db.prepare(
      `UPDATE questions SET status = ?2, error = ?3, latency_ms = ?4, finished_at = ?5
        WHERE question_id = ?1 AND status = 'running'
       RETURNING status`,
    ).bind(questionId, status, details.error ?? null, details.latencyMs ?? null, now.toISOString()).first();
    return row !== null;
  }

  /** The app stopped one of this install's questions: if still running, it gives its unit back now. */
  async stop(questionId: string, installId: string, now: Date): Promise<boolean> {
    const row = await this.db.prepare(
      `UPDATE questions SET status = 'stopped', error = 'stopped', finished_at = ?3
        WHERE question_id = ?1 AND install_id = ?2 AND status = 'running'
       RETURNING status`,
    ).bind(questionId, installId, now.toISOString()).first();
    return row !== null;
  }

  private sweep(now: Date) {
    // Lazily marks questions nobody continued as stopped. The partial index keeps this to the running rows.
    return this.db.prepare(
      `UPDATE questions SET status = 'stopped', error = coalesce(error, 'idle'), finished_at = ?2
        WHERE status = 'running' AND active_at <= ?1`,
    ).bind(new Date(now.getTime() - IDLE_MS).toISOString(), now.toISOString());
  }

  private resume(shared: unknown[], maxSteps: number) {
    return this.db.prepare(
      `UPDATE questions
          SET source = pick_source, purchase_id = CASE WHEN pick_source IN ('allowance', 'grant') THEN ?3 END,
              status = 'running', steps = steps + 1, active_at = ?8, error = NULL, finished_at = NULL
         FROM (SELECT ${PICK_SOURCE} AS pick_source)
        WHERE question_id = ?7 AND install_id = ?1 AND status IN ('failed', 'stopped') AND steps < ?10
          AND pick_source IS NOT NULL
          AND ${UNDER_CEILING}
       ${CLAIMED}`,
    ).bind(...shared, maxSteps);
  }

  private explain(installId: string, questionId: string, day: string) {
    // Read in the same transaction as the refused write, so a refusal is explained by the state that caused it.
    return this.db.prepare(
      `SELECT (SELECT install_id FROM questions WHERE question_id = ?2) AS owner,
              (SELECT status FROM questions WHERE question_id = ?2) AS status,
              (SELECT steps FROM questions WHERE question_id = ?2) AS steps,
              (SELECT count(*) FROM questions WHERE install_id = ?1 AND day = ?3) AS today,
              ${config("install_daily_questions")} AS daily_limit,
              coalesce((SELECT cost_usd FROM daily_spend WHERE day = ?3), 0) AS spent,
              ${config("daily_usd_ceiling")} AS ceiling`,
    ).bind(installId, questionId, day);
  }
}

interface Explanation {
  owner: string | null;
  status: string | null;
  steps: number;
  today: number;
  daily_limit: number;
  spent: number;
  ceiling: number;
}

function claimFrom(result: D1Result): Claim | null {
  const row = result.results[0] as { source: Source; steps: number; web_searches: number; created_at: string } | undefined;
  return row ? { source: row.source, steps: row.steps, webSearches: row.web_searches, createdAt: row.created_at } : null;
}

function planParams(installId: string, plan: Plan, now: Date): unknown[] {
  return [
    installId,
    plan.kind,
    plan.kind === "free" ? null : plan.purchaseId,
    plan.kind === "subscription" ? plan.windowStart.toISOString() : null,
    plan.kind === "subscription" ? plan.windowEnd.toISOString() : null,
    new Date(now.getTime() - IDLE_MS).toISOString(),
  ];
}

export const utcDay = (date: Date) => date.toISOString().slice(0, 10);

/** The start of the UTC month, as stored timestamps are written. */
export const utcMonth = (date: Date) => `${date.toISOString().slice(0, 7)}-01T00:00:00.000Z`;
