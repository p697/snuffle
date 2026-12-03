// Bookkeeping in D1. D1 runs one statement at a time per database and each batch as a transaction, so every
// decision below is a single conditional write: parallel requests cannot both slip under a limit.
import type { SignedTransaction } from "./storekit.ts";

/** A row of `models`: an official model and what it costs, USD per million tokens. */
export interface ModelRow {
  id: string;
  provider: "openai" | "anthropic";
  input_usd: number;
  cached_usd: number;
  written_usd: number;
  output_usd: number;
  efforts: string;
}

/** `app_config` (see migrations/0001_ask.sql), with the official model's row. */
export interface Config {
  official_model: string;
  official_effort: string;
  search_provider: "parallel" | "brave";
  daily_usd_ceiling: number;
  trial_questions: number;
  monthly_questions: number;
  pack_questions: number;
  test_packs_per_month: number;
  account_daily_questions: number;
  question_searches: number;
  byok_daily_searches: number;
  feedback_daily: number;
  search_usd_parallel: number;
  search_usd_brave: number;
  min_build: number;
  /** Null when `official_model` names no row of `models`. */
  model: ModelRow | null;
}

/** Pro (subscription or lifetime) counts its questions per purchase and month of the purchase. */
export type Plan =
  | { kind: "free" }
  | { kind: "subscription" | "lifetime"; purchaseId: string; windowStart: Date; windowEnd: Date };

export type Source = "allowance" | "trial" | "pack";

export interface Usage {
  trialUsed: number;
  allowanceUsed: number;
  packsLeft: number;
  /** Test packs taken this UTC month. */
  testPacks: number;
}

/** A running question gives its unit back after this long without a model call (PROTOCOL: 10 minutes). */
export const IDLE_MS = 10 * 60_000;

/** Model calls per question (PROTOCOL: 6); the last may not call tools. */
export const MAX_CALLS = 6;

export interface Claim {
  source: Source;
  /** This call's number in the question, from 1. */
  call: number;
}

export type ClaimRefusal = "state" | "busy" | "ceiling" | "out";

export interface Tokens {
  /** Uncached input. */
  input: number;
  cached: number;
  /** Cache writes (Anthropic). */
  written: number;
  /** Reasoning included. */
  output: number;
  reasoning: number;
}

export type Finish = "answered" | "failed" | "stopped";

export interface CallRecord {
  call: number;
  startedAt: Date;
  ms: number;
  firstByteMs: number | null;
  outcome: "tools" | Finish;
  tools: string[];
  tokens: Tokens;
  estimated: boolean;
  costUsd: number;
  error: string | null;
}

export interface SearchRecord {
  provider: string | null;
  fallback: boolean;
  outcome: "ok" | "empty" | "failed";
  results: number;
  ms: number;
  costUsd: number;
  /** The providers that failed, e.g. `parallel_402,brave_timeout`. */
  error: string | null;
}

// Every plan-dependent statement binds the same first six parameters (see planParams):
// ?1 account id, ?2 plan kind, ?3 purchase id, ?4/?5 the purchase's current month, ?6 idle cutoff.
const HOLDS = `(status = 'answered' OR (status = 'running' AND active_at > ?6))`;
const TRIAL_USED = `(SELECT count(*) FROM questions WHERE account_id = ?1 AND source = 'trial' AND ${HOLDS})`;
const ALLOWANCE_USED = `(SELECT count(*) FROM questions WHERE purchase_id = ?3 AND source = 'allowance'
  AND created_at >= ?4 AND created_at < ?5 AND ${HOLDS})`;
const PACKS_LEFT = `((SELECT coalesce(sum(questions), 0) FROM packs WHERE account_id = ?1 AND revoked_at IS NULL)
  - (SELECT count(*) FROM questions WHERE account_id = ?1 AND source = 'pack' AND ${HOLDS}))`;
/** Test packs the account (?1) took since `month`, the parameter holding the start of the UTC month. */
const testPacks = (month: string) =>
  `(SELECT count(*) FROM packs WHERE account_id = ?1 AND environment = 'test' AND redeemed_at >= ${month})`;
const config = (key: keyof Config) => `(SELECT value FROM app_config WHERE key = '${key}')`;
// The order of PROTOCOL.md: Pro allowance, the trial (free plan only), then packs.
const PICK_SOURCE = `CASE
  WHEN ?2 <> 'free' AND ${ALLOWANCE_USED} < ${config("monthly_questions")} THEN 'allowance'
  WHEN ?2 = 'free' AND ${TRIAL_USED} < ${config("trial_questions")} THEN 'trial'
  WHEN ${PACKS_LEFT} > 0 THEN 'pack'
END`;
/** The spend of the day in parameter `day` is under the ceiling. */
const underCeiling = (day: string) =>
  `coalesce((SELECT cost_usd FROM daily_spend WHERE day = ${day}), 0) < ${config("daily_usd_ceiling")}`;
const CLAIMED = "RETURNING source, calls";

export class Store {
  constructor(private readonly db: D1Database) {}

  async config(): Promise<Config> {
    const [values, model] = await this.db.batch([
      this.db.prepare("SELECT key, value FROM app_config"),
      this.db.prepare(`SELECT * FROM models WHERE id = ${config("official_model")}`),
    ]);
    const settings = Object.fromEntries((values.results as { key: string; value: unknown }[]).map((row) => [row.key, row.value]));
    return { ...settings, model: (model.results[0] as ModelRow | undefined) ?? null } as Config;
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

  /** Records a verified Pro purchase for the admin's view, with the account that presented it last. */
  async savePurchase(transaction: SignedTransaction, accountId: string): Promise<void> {
    await this.db.prepare(
      `INSERT INTO purchases (original_transaction_id, product_id, environment, purchase_date, expires_at, revoked_at,
                              account_id)
       VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
       ON CONFLICT (original_transaction_id) DO UPDATE
          SET product_id = excluded.product_id, purchase_date = excluded.purchase_date,
              expires_at = excluded.expires_at, revoked_at = excluded.revoked_at, account_id = excluded.account_id,
              last_verified_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')`,
    ).bind(
      transaction.originalTransactionId,
      transaction.productId,
      transaction.environment,
      transaction.purchaseDate.toISOString(),
      transaction.expiresDate?.toISOString() ?? null,
      transaction.revocationDate?.toISOString() ?? null,
      accountId,
    ).run();
  }

  /**
   * Credits pack transactions once each, to the account that sends them first; a refunded one stops counting.
   * Returns the transaction ids now on record, so the app can finish them.
   */
  async redeemPacks(accountId: string, packs: SignedTransaction[], now: Date): Promise<string[]> {
    if (packs.length === 0) return [];
    await this.db.batch(packs.map((pack) =>
      this.db.prepare(
        `INSERT INTO packs (transaction_id, account_id, environment, questions, revoked_at, redeemed_at)
         VALUES (?1, ?2, ?3, ${config("pack_questions")}, ?4, ?5)
         ON CONFLICT (transaction_id) DO UPDATE SET revoked_at = coalesce(packs.revoked_at, excluded.revoked_at)`,
      ).bind(pack.transactionId, accountId, pack.environment, pack.revocationDate?.toISOString() ?? null, now.toISOString())
    ));
    return [...new Set(packs.map((pack) => pack.transactionId))];
  }

  /** Credits a free test pack unless the account took this month's (or they are off). Returns whether it did. */
  async grantTestPack(accountId: string, now: Date): Promise<boolean> {
    const row = await this.db.prepare(
      `INSERT INTO packs (transaction_id, account_id, environment, questions, redeemed_at)
       SELECT ?2, ?1, 'test', ${config("pack_questions")}, ?3
        WHERE ${testPacks("?4")} < ${config("test_packs_per_month")}
       RETURNING transaction_id`,
    ).bind(accountId, `test-${crypto.randomUUID()}`, now.toISOString(), utcMonth(now)).first();
    return row !== null;
  }

  // ------------------------------------------------------------------------------------------------------------
  // Questions

  async usage(accountId: string, plan: Plan, now: Date): Promise<Usage> {
    const row = await this.db.prepare(
      `SELECT ${TRIAL_USED} AS trial_used, ${ALLOWANCE_USED} AS allowance_used, ${PACKS_LEFT} AS packs_left,
              ${testPacks("?7")} AS test_packs`,
    ).bind(...planParams(accountId, plan, now), utcMonth(now)).first<Record<string, number>>();
    return {
      trialUsed: row?.trial_used ?? 0,
      allowanceUsed: row?.allowance_used ?? 0,
      packsLeft: row?.packs_left ?? 0,
      testPacks: row?.test_packs ?? 0,
    };
  }

  /**
   * Claims a model call for a question, or says why not. The first call of a new question id takes a unit (Pro
   * allowance, trial, then packs); a running question's next call takes nothing; a question that failed, stopped
   * or idled out takes a unit again, as a new one would.
   */
  async claimCall(input: {
    questionId: string;
    accountId: string;
    installId: string;
    plan: Plan;
    now: Date;
    build: number;
    model: string;
    effort: string;
  }): Promise<Claim | ClaimRefusal> {
    const { questionId, accountId, plan, now } = input;
    const day = utcDay(now);
    // ?7 question id, ?8 now, ?9 day, ?10 calls per question
    const shared = [...planParams(accountId, plan, now), questionId, now.toISOString(), day, MAX_CALLS];
    // In this order at most one of the three writes matches: a running question goes on, a failed or stopped one
    // resumes, a new one starts.
    const [, running, resumed, inserted, why] = await this.db.batch([
      sweepIdle(this.db, now),
      this.db.prepare(
        `UPDATE questions SET calls = calls + 1, active_at = ?8
          WHERE question_id = ?7 AND account_id = ?1 AND status = 'running' AND active_at > ?6 AND calls < ?10
            AND ${underCeiling("?9")}
         ${CLAIMED}`,
      ).bind(...shared),
      this.db.prepare(
        `UPDATE questions
            SET source = pick_source, purchase_id = CASE WHEN pick_source = 'allowance' THEN ?3 END,
                status = 'running', calls = calls + 1, active_at = ?8, error = NULL, finished_at = NULL
           FROM (SELECT ${PICK_SOURCE} AS pick_source)
          WHERE question_id = ?7 AND account_id = ?1 AND status IN ('failed', 'stopped') AND calls < ?10
            AND pick_source IS NOT NULL AND ${underCeiling("?9")}
         ${CLAIMED}`,
      ).bind(...shared),
      this.db.prepare(
        `INSERT INTO questions (question_id, account_id, install_id, purchase_id, source, day, build, model, effort,
                                calls, created_at, active_at)
         SELECT ?7, ?1, ?11, CASE WHEN pick_source = 'allowance' THEN ?3 END, pick_source, ?9, ?12, ?13, ?14, 1, ?8, ?8
           FROM (SELECT ${PICK_SOURCE} AS pick_source)
          WHERE pick_source IS NOT NULL
            AND NOT EXISTS (SELECT 1 FROM questions WHERE question_id = ?7)
            AND (SELECT count(*) FROM questions WHERE account_id = ?1 AND day = ?9) < ${config("account_daily_questions")}
            AND ${underCeiling("?9")}
         ${CLAIMED}`,
      ).bind(...shared, input.installId, input.build, input.model, input.effort),
      // Read in the same transaction as the refused writes, so a refusal is explained by the state that caused it.
      this.db.prepare(
        `SELECT q.account_id AS owner, q.status, q.calls,
                (SELECT count(*) FROM questions WHERE account_id = ?1 AND day = ?3) AS today,
                ${config("account_daily_questions")} AS daily_limit,
                NOT (${underCeiling("?3")}) AS over_ceiling
           FROM (SELECT 1) LEFT JOIN questions q ON q.question_id = ?2`,
      ).bind(accountId, questionId, day),
    ]);
    const row = (running.results[0] ?? resumed.results[0] ?? inserted.results[0]) as
      | { source: Source; calls: number }
      | undefined;
    if (row) return { source: row.source, call: row.calls };
    const state = why.results[0] as Explanation;
    if (state.owner !== null) {
      if (state.owner !== accountId || state.status === "answered" || state.calls >= MAX_CALLS) return "state";
    } else if (state.today >= state.daily_limit) {
      return "busy";
    }
    return state.over_ceiling ? "ceiling" : "out";
  }

  /**
   * Books one model call: its row, and its tokens, tools and cost on the question (a trigger adds the cost to the
   * day's spend). `finish` ends the question in the same transaction: answered keeps its unit (the charge), failed
   * and stopped give it back.
   */
  async recordCall(questionId: string, record: CallRecord, now: Date, finish?: { status: Finish; error?: string | null }) {
    const { tokens } = record;
    const tools = record.tools.length > 0 ? record.tools.join(",") : null;
    const statements = [
      this.db.prepare(
        `INSERT INTO model_calls (question_id, call, started_at, ms, first_byte_ms, outcome, tools, input_tokens,
                                  cached_tokens, written_tokens, output_tokens, reasoning_tokens, estimated, cost_usd,
                                  error)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15)
         ON CONFLICT DO NOTHING`,
      ).bind(
        questionId,
        record.call,
        record.startedAt.toISOString(),
        record.ms,
        record.firstByteMs,
        record.outcome,
        tools,
        tokens.input,
        tokens.cached,
        tokens.written,
        tokens.output,
        tokens.reasoning,
        record.estimated ? 1 : 0,
        record.costUsd,
        record.error,
      ),
      this.db.prepare(
        `UPDATE questions
            SET tool_calls = tool_calls + ?2,
                tools = CASE WHEN ?3 IS NULL THEN tools WHEN tools IS NULL THEN ?3 ELSE tools || ',' || ?3 END,
                input_tokens = input_tokens + ?4, cached_tokens = cached_tokens + ?5,
                written_tokens = written_tokens + ?6, output_tokens = output_tokens + ?7,
                reasoning_tokens = reasoning_tokens + ?8, cost_usd = cost_usd + ?9,
                active_at = CASE WHEN status = 'running' THEN ?10 ELSE active_at END
          WHERE question_id = ?1`,
      ).bind(
        questionId,
        record.tools.length,
        tools,
        tokens.input,
        tokens.cached,
        tokens.written,
        tokens.output,
        tokens.reasoning,
        record.costUsd,
        now.toISOString(),
      ),
    ];
    if (finish) {
      statements.push(this.db.prepare(
        `UPDATE questions
            SET status = ?2, error = ?3, finished_at = ?4,
                latency_ms = CASE WHEN ?2 = 'answered'
                  THEN CAST(round((julianday(?4) - julianday(created_at)) * 86400000) AS INTEGER) END
          WHERE question_id = ?1 AND status = 'running'`,
      ).bind(questionId, finish.status, finish.error ?? null, now.toISOString()));
    }
    await this.db.batch(statements);
  }

  /** This account stopped one of its questions: if still running, it gives its unit back now. */
  async stop(questionId: string, accountId: string, now: Date): Promise<void> {
    await this.db.prepare(
      `UPDATE questions SET status = 'stopped', error = 'stopped', finished_at = ?3
        WHERE question_id = ?1 AND account_id = ?2 AND status = 'running'`,
    ).bind(questionId, accountId, now.toISOString()).run();
  }


  // ------------------------------------------------------------------------------------------------------------
  // Web search

  /**
   * Claims an official search for a running question of this account, within its searches and the day's ceiling;
   * returns the search's id or why not.
   */
  async claimSearch(questionId: string, accountId: string, now: Date): Promise<number | "state" | "busy" | "ceiling"> {
    const params = [questionId, accountId, now.toISOString(), utcDay(now), new Date(now.getTime() - IDLE_MS).toISOString()];
    const running = `EXISTS (SELECT 1 FROM questions WHERE question_id = ?1 AND account_id = ?2 AND status = 'running'
      AND active_at > ?5)`;
    const usedUp = `((SELECT count(*) FROM searches WHERE question_id = ?1 AND outcome <> 'failed')
      >= ${config("question_searches")})`;
    const [inserted, why] = await this.db.batch([
      this.db.prepare(
        `INSERT INTO searches (day, account_id, question_id, byok, created_at)
         SELECT ?4, ?2, ?1, 0, ?3 WHERE ${running} AND NOT ${usedUp} AND ${underCeiling("?4")}
         RETURNING id`,
      ).bind(...params),
      this.db.prepare(`SELECT ${running} AS running, ${usedUp} AS used_up`).bind(...params),
    ]);
    const id = (inserted.results[0] as { id: number } | undefined)?.id;
    if (id !== undefined) return id;
    const state = why.results[0] as { running: number; used_up: number };
    return !state.running ? "state" : state.used_up ? "busy" : "ceiling";
  }

  /** Claims an own-key search within the account's daily searches and the day's ceiling. */
  async claimByokSearch(accountId: string, now: Date): Promise<number | "busy" | "ceiling"> {
    const params = [accountId, now.toISOString(), utcDay(now)];
    const usedUp = `((SELECT count(*) FROM searches WHERE account_id = ?1 AND day = ?3 AND byok = 1)
      >= ${config("byok_daily_searches")})`;
    const [inserted, why] = await this.db.batch([
      this.db.prepare(
        `INSERT INTO searches (day, account_id, byok, created_at)
         SELECT ?3, ?1, 1, ?2 WHERE NOT ${usedUp} AND ${underCeiling("?3")}
         RETURNING id`,
      ).bind(...params),
      this.db.prepare(`SELECT ${usedUp} AS used_up`).bind(...params),
    ]);
    const id = (inserted.results[0] as { id: number } | undefined)?.id;
    if (id !== undefined) return id;
    return (why.results[0] as { used_up: number }).used_up ? "busy" : "ceiling";
  }

  /** Books a search's outcome and cost: an official one on its question, an own-key one on the day (triggers). */
  async finishSearch(id: number, questionId: string | null, record: SearchRecord): Promise<void> {
    const statements = [
      this.db.prepare(
        `UPDATE searches SET provider = ?2, fallback = ?3, outcome = ?4, results = ?5, ms = ?6, cost_usd = ?7, error = ?8
          WHERE id = ?1`,
      ).bind(id, record.provider, record.fallback ? 1 : 0, record.outcome, record.results, record.ms, record.costUsd, record.error),
    ];
    if (questionId && record.outcome !== "failed") {
      statements.push(
        this.db.prepare("UPDATE questions SET web_searches = web_searches + 1, cost_usd = cost_usd + ?2 WHERE question_id = ?1")
          .bind(questionId, record.costUsd),
      );
    }
    await this.db.batch(statements);
  }

  // ------------------------------------------------------------------------------------------------------------
  // Feedback

  /** Keeps a transcript the person chose to send, within the account's daily limit. Returns whether it did. */
  async addFeedback(input: { accountId: string; questionId: string; note: string | null; transcript: string; now: Date }) {
    const row = await this.db.prepare(
      `INSERT INTO feedback (account_id, question_id, note, transcript, created_at)
       SELECT ?1, ?2, ?3, ?4, ?5
        WHERE (SELECT count(*) FROM feedback WHERE account_id = ?1 AND created_at >= ?6) < ${config("feedback_daily")}
       RETURNING id`,
    ).bind(
      input.accountId,
      input.questionId,
      input.note,
      input.transcript,
      input.now.toISOString(),
      `${utcDay(input.now)}T00:00:00.000Z`,
    ).first();
    return row !== null;
  }
}

/**
 * Marks questions nobody continued as stopped: lazily before each claim, and by the admin Worker's cron so its numbers
 * are current. The partial index keeps this to the running rows.
 */
export function sweepIdle(db: D1Database, now: Date) {
  return db.prepare(
    `UPDATE questions SET status = 'stopped', error = coalesce(error, 'idle'), finished_at = ?2
      WHERE status = 'running' AND active_at <= ?1`,
  ).bind(new Date(now.getTime() - IDLE_MS).toISOString(), now.toISOString());
}

interface Explanation {
  owner: string | null;
  status: string | null;
  calls: number;
  today: number;
  daily_limit: number;
  over_ceiling: number;
}

function planParams(accountId: string, plan: Plan, now: Date): unknown[] {
  return [
    accountId,
    plan.kind,
    plan.kind === "free" ? null : plan.purchaseId,
    plan.kind === "free" ? null : plan.windowStart.toISOString(),
    plan.kind === "free" ? null : plan.windowEnd.toISOString(),
    new Date(now.getTime() - IDLE_MS).toISOString(),
  ];
}

export const utcDay = (date: Date) => date.toISOString().slice(0, 10);

/** The start of the UTC month, as stored timestamps are written. */
export const utcMonth = (date: Date) => `${date.toISOString().slice(0, 7)}-01T00:00:00.000Z`;
