// Bookkeeping in D1. D1 runs one statement at a time per database and each batch as a transaction, so every decision
// below is a single conditional write: parallel requests cannot both slip under a limit. Credits and dollars are booked
// by triggers (migrations/0003_credits.sql) from the rows written here.
import { parsePolicy, type PlanName, type Policy } from "./policy.ts";
import { PACK_PRODUCT, type SignedTransaction } from "./storekit.ts";

/** A row of `models`: a model official runs may use, what it costs (USD per million tokens) and its multiplier. */
export interface ModelRow {
  id: string;
  provider: "openai" | "anthropic";
  input_usd: number;
  cached_usd: number;
  written_usd: number;
  output_usd: number;
  efforts: string;
  /** Credits per call = cost × 1,000 × this: above 1 earns, below 1 subsidizes. */
  multiplier: number;
}

/** `valves` (see migrations/0002_quota.sql). */
export interface Valves {
  paused: string;
  pool_free_usd: number;
  pool_paid_usd: number;
  promised_multiple: number;
  search_provider: "parallel" | "brave";
  search_usd_parallel: number;
  search_usd_brave: number;
  /** Credits per search = its cost × 1,000 × this. */
  search_multiplier: number;
  byok_daily_searches: number;
  feedback_daily: number;
  test_packs_per_month: number;
  min_build: number;
}

/** What every request reads: the valves, the current rules and the model catalogue. */
export interface Config extends Valves {
  version: number;
  policy: Policy;
  models: Map<string, ModelRow>;
}

export type Pool = "free" | "paid";
export const poolOf = (plan: PlanName): Pool => plan === "free" ? "free" : "paid";

/** A running run that has had no model call for this long counts as stopped (PROTOCOL: 10 minutes). */
export const IDLE_MS = 10 * 60_000;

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

/** A wallet's current cycle as an account sees it. */
export interface WalletState {
  environment: string;
  walletId: string;
  periodId: number;
  endMs: number;
  /** As stored for the cycle; the caller updates them when the plan or rules give another limit. */
  plan: string;
  limit: number;
  used: number;
  bonus: number;
  /** Credits used since the start of the person's day. */
  today: number;
  allowanceOverride: number | null;
  blocked: boolean;
  /** Test packs the account took this UTC month. */
  testPacks: number;
  /** The run the request names, if it exists. */
  run: RunRow | null;
}

export interface RunRow {
  id: string;
  account_id: string;
  wallet_id: string;
  period_id: number;
  policy_version: number;
  pool: Pool;
  feature: string;
  model: string | null;
  effort: string | null;
  searches_max: number;
  status: "running" | "answered" | "failed" | "stopped";
  calls: number;
  points: number;
}

export interface Claim {
  run: RunRow;
  /** This call's number in the run, from 1. */
  call: number;
}

export type ClaimRefusal = "state" | "busy" | "quota" | "pool";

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
  points: number;
  error: string | null;
}

export interface SearchRecord {
  provider: string | null;
  fallback: boolean;
  outcome: "ok" | "empty" | "failed";
  results: number;
  ms: number;
  costUsd: number;
  points: number;
  /** The providers that failed, e.g. `parallel_402,brave_timeout`. */
  error: string | null;
}

export interface SearchClaim {
  id: number;
  walletId: string;
  periodId: number;
}

const RUN_COLUMNS = `id, account_id, wallet_id, period_id, policy_version, pool, feature, model, effort, searches_max, status,
  calls, points`;

/**
 * Of `?pts` credits, how many come from the bonus: what the cycle (period ?pid) no longer covers, as far as the bonus
 * (wallet ?wid) reaches. The rest is taken from the cycle, even past its limit (a run already under way finishes).
 */
const fromBonus = (pts: string, pid: string, wid: string) => `(SELECT min(max(${pts} - max(p.limit_points - p.used_points, 0), 0),
  max(w.bonus, 0)) FROM periods p, wallets w WHERE p.id = ${pid} AND w.id = ${wid})`;
/** The wallet ?wid with cycle ?pid has credits left. */
const hasPoints = (pid: string, wid: string) => `((SELECT limit_points - used_points FROM periods WHERE id = ${pid}) > 0
  OR (SELECT bonus FROM wallets WHERE id = ${wid}) > 0)`;

/** Published versions never change, so each isolate parses one once. */
const policies = new Map<number, Policy>();

export class Store {
  constructor(private readonly db: D1Database) {}

  async config(): Promise<Config> {
    const [values, current, models] = await this.db.batch([
      this.db.prepare("SELECT key, value FROM valves"),
      this.db.prepare("SELECT version FROM policies ORDER BY version DESC LIMIT 1"),
      this.db.prepare("SELECT id, provider, input_usd, cached_usd, written_usd, output_usd, efforts, multiplier FROM models"),
    ]);
    const valves = Object.fromEntries((values.results as { key: string; value: unknown }[]).map((row) => [row.key, row.value]));
    const version = (current.results[0] as { version: number }).version;
    return {
      ...(valves as unknown as Valves),
      version,
      policy: await this.policy(version),
      models: new Map((models.results as unknown as ModelRow[]).map((row) => [row.id, row])),
    };
  }

  async policy(version: number): Promise<Policy> {
    const cached = policies.get(version);
    if (cached) return cached;
    const row = await this.db.prepare("SELECT body FROM policies WHERE version = ?1").bind(version).first<{ body: string }>();
    if (!row) throw new Error(`no policy version ${version}`);
    const policy = parsePolicy(JSON.parse(row.body));
    policies.set(version, policy);
    return policy;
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
  // Accounts, wallets and cycles

  /**
   * The account's wallet and current cycle, created on first use: the account (noting its plan), its wallet (whose
   * first use anchors its cycles) and the cycle `now` falls in, `cycleMs` long from where the last one ended (so a new
   * length starts cleanly) and opening with `limit` credits. Also the credits used since `dayStart`, and the run
   * `runId` if it exists.
   */
  async open(input: {
    accountId: string;
    environment: string;
    plan: PlanName;
    now: Date;
    dayStart: Date;
    cycleMs: number;
    limit: number;
    runId?: string;
  }): Promise<WalletState> {
    const { accountId, plan, now } = input;
    const nowMs = now.getTime();
    const iso = now.toISOString();
    // ?1 account, ?2 plan, ?3 now (ms), ?4 now, ?5 seen before this is stale, ?6 cycle (ms), ?7 limit
    const params = [accountId, plan, nowMs, iso, new Date(nowMs - 3_600_000).toISOString(), input.cycleMs, input.limit];
    const [, , , state, run] = await this.db.batch([
      this.db.prepare(
        `INSERT INTO wallets (id, anchor_ms, created_at) SELECT ?1, ?3, ?4
          WHERE NOT EXISTS (SELECT 1 FROM accounts WHERE id = ?1)
         ON CONFLICT DO NOTHING`,
      ).bind(...params.slice(0, 4)),
      this.db.prepare(
        `INSERT INTO accounts (id, wallet_id, plan, created_at, seen_at, environment) VALUES (?1, ?1, ?2, ?4, ?4, ?6)
         ON CONFLICT (id) DO UPDATE SET plan = excluded.plan, seen_at = excluded.seen_at, environment = excluded.environment
          WHERE accounts.plan <> excluded.plan OR accounts.seen_at < ?5 OR accounts.environment <> excluded.environment`,
      ).bind(...params.slice(0, 5), input.environment),
      // Whole cycles on from the end of the last one (or the first use), in integer milliseconds, so every request
      // computes the same start; nothing is inserted while the last cycle still runs.
      this.db.prepare(
        `INSERT INTO periods (wallet_id, start_ms, end_ms, plan, limit_points)
         SELECT id, start, start + ?6, ?2, ?7
           FROM (SELECT id, base + ((CAST(?3 AS INTEGER) - base) / CAST(?6 AS INTEGER)) * CAST(?6 AS INTEGER) AS start
                   FROM (SELECT w.id, coalesce((SELECT max(end_ms) FROM periods WHERE wallet_id = w.id), w.anchor_ms) AS base
                           FROM accounts a JOIN wallets w ON w.id = a.wallet_id WHERE a.id = ?1)
                  WHERE CAST(?3 AS INTEGER) >= base)
          WHERE true
         ON CONFLICT (wallet_id, start_ms) DO NOTHING`,
      ).bind(...params),
      this.db.prepare(
        `SELECT a.wallet_id, a.allowance_override, a.blocked_at, w.bonus, p.id AS period_id, p.end_ms,
                p.plan, p.limit_points, p.used_points,
                coalesce((SELECT sum(points) FROM calls WHERE wallet_id = a.wallet_id AND started_at >= ?3), 0)
                  + coalesce((SELECT sum(allowance + bonus) FROM adjust
                               WHERE wallet_id = a.wallet_id AND at >= ?3 AND kind = 'refund'), 0) AS today,
                (SELECT count(*) FROM packs WHERE account_id = ?1 AND environment = 'test' AND redeemed_at >= ?4) AS test_packs
           FROM accounts a JOIN wallets w ON w.id = a.wallet_id
           JOIN periods p ON p.wallet_id = w.id AND p.start_ms <= ?2 AND p.end_ms > ?2
          WHERE a.id = ?1`,
      ).bind(accountId, nowMs, input.dayStart.toISOString(), utcMonth(now)),
      this.db.prepare(`SELECT ${RUN_COLUMNS} FROM runs WHERE id = ?1`).bind(input.runId ?? null),
    ]);
    const row = state.results[0] as {
      wallet_id: string;
      allowance_override: number | null;
      blocked_at: string | null;
      bonus: number;
      period_id: number;
      end_ms: number;
      plan: string;
      limit_points: number;
      used_points: number;
      today: number;
      test_packs: number;
    };
    return {
      environment: input.environment,
      walletId: row.wallet_id,
      periodId: row.period_id,
      endMs: row.end_ms,
      plan: row.plan,
      limit: row.limit_points,
      used: row.used_points,
      bonus: row.bonus,
      today: Math.max(0, row.today),
      allowanceOverride: row.allowance_override,
      blocked: row.blocked_at !== null,
      testPacks: row.test_packs,
      run: (run.results[0] as RunRow | undefined) ?? null,
    };
  }

  /** Brings a cycle's plan and limit up to date (an upgrade, an expiry, the admin's override, newer rules). */
  setLimit(periodId: number, plan: PlanName, limit: number) {
    return this.db.prepare("UPDATE periods SET plan = ?2, limit_points = ?3 WHERE id = ?1").bind(periodId, plan, limit);
  }

  async saveLimit(periodId: number, plan: PlanName, limit: number): Promise<void> {
    await this.setLimit(periodId, plan, limit).run();
  }

  // ------------------------------------------------------------------------------------------------------------
  // Runs

  /**
   * Claims a model call, or says why not. A run that exists goes on (unless it answered, is another account's or
   * used its calls), whatever is left: a run under way finishes. An answered run takes one more call, for the app to
   * ask again for an answer that showed nothing (`AskEngine.unshown`), and none after a second answer. A new run needs credits left, the account's runs of
   * the day and its pool's spend of the day under their limits.
   */
  async claimCall(input: {
    runId: string;
    accountId: string;
    installId: string;
    wallet: WalletState;
    /** Set when the cycle's plan or limit changed. */
    limit: { plan: PlanName; points: number } | null;
    /** The rules version the run starts under, for the record. */
    version: number;
    plan: PlanName;
    feature: string;
    route: { key: string; arm: string; model: string; effort: string; searches: number };
    conversationId: string | null;
    build: number;
    now: Date;
    callsMax: number;
    dailyRuns: number;
    poolUsd: number;
  }): Promise<Claim | ClaimRefusal> {
    const { wallet, now } = input;
    const day = utcDay(now);
    const pool = poolOf(input.plan);
    // Sample runs share the normal cycle and limits, but cannot start on a pack.
    const available = (period: string, walletId: string) => input.feature === "sample_ask"
      ? `(SELECT limit_points - used_points FROM periods WHERE id = ${period}) > 0`
      : hasPoints(period, walletId);
    const statements: D1PreparedStatement[] = [];
    if (input.limit) statements.push(this.setLimit(wallet.periodId, input.limit.plan, input.limit.points));
    statements.push(
      this.db.prepare(
        `UPDATE runs SET calls = calls + 1, status = 'running', active_at = ?3, error = NULL, finished_at = NULL
          WHERE id = ?1 AND account_id = ?2 AND calls < ?4
            AND (status <> 'answered' OR (SELECT count(*) FROM calls WHERE run_id = ?1 AND kind = 'model' AND outcome = 'answered') < 2)
         RETURNING ${RUN_COLUMNS}`,
      ).bind(input.runId, input.accountId, now.toISOString(), input.callsMax),
      this.db.prepare(
        `INSERT INTO runs (id, wallet_id, account_id, install_id, period_id, policy_version, plan, pool, feature, route,
                           arm, model, effort, searches_max, conversation_id, day, build, calls, created_at, active_at, environment)
         SELECT ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, 1, ?18, ?18, ?21
          WHERE NOT EXISTS (SELECT 1 FROM runs WHERE id = ?1)
            AND ${available("?5", "?2")}
            AND (SELECT count(*) FROM runs WHERE account_id = ?3 AND day = ?16) < ?19
            AND coalesce((SELECT cost_usd FROM spend WHERE day = ?16 AND pool = ?8), 0) < ?20
         RETURNING ${RUN_COLUMNS}`,
      ).bind(
        input.runId,
        wallet.walletId,
        input.accountId,
        input.installId,
        wallet.periodId,
        input.version,
        input.plan,
        pool,
        input.feature,
        input.route.key,
        input.route.arm,
        input.route.model,
        input.route.effort,
        input.route.searches,
        input.conversationId,
        day,
        input.build,
        now.toISOString(),
        input.dailyRuns,
        input.poolUsd,
        wallet.environment,
      ),
      // Read in the same transaction as the refused writes, so a refusal is explained by the state that caused it.
      this.db.prepare(
        `SELECT r.account_id AS owner, ${available("?3", "?4")} AS has_points,
                (SELECT count(*) FROM runs WHERE account_id = ?2 AND day = ?5) >= ?6 AS busy
           FROM (SELECT 1) LEFT JOIN runs r ON r.id = ?1`,
      ).bind(input.runId, input.accountId, wallet.periodId, wallet.walletId, day, input.dailyRuns),
    );
    const results = await this.db.batch(statements);
    const [went, started, why] = results.slice(-3);
    const run = (went.results[0] ?? started.results[0]) as RunRow | undefined;
    if (run) return { run, call: run.calls };
    const state = why.results[0] as { owner: string | null; has_points: number; busy: number };
    if (state.owner !== null) return "state";
    if (!state.has_points) return "quota";
    return state.busy ? "busy" : "pool";
  }

  /**
   * Books one model call: its row (the trigger charges its credits to the cycle, then the bonus, and its cost to the
   * pool), and its tokens and tools on the run. `finish` ends the run in the same transaction; a run that failed on
   * our side gets everything it was charged back.
   */
  async recordCall(run: RunRow, record: CallRecord, now: Date, finish?: { status: Finish; error?: string | null }) {
    const { tokens } = record;
    const tools = record.tools.length > 0 ? record.tools.join(",") : null;
    const statements = [
      this.db.prepare(
        `INSERT INTO calls (kind, run_id, n, wallet_id, account_id, period_id, pool, day, started_at, model, effort,
                            outcome, tools, input_tokens, cached_tokens, written_tokens, output_tokens, reasoning_tokens,
                            estimated, ms, first_byte_ms, cost_usd, points, allowance, bonus, error)
         SELECT 'model', ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18, ?19, ?20, ?21,
                ?22, ?22 - b, b, ?23
           FROM (SELECT ${run.feature === "sample_ask" ? "0" : fromBonus("?22", "?5", "?3")} AS b)
          WHERE true
         ON CONFLICT DO NOTHING`,
      ).bind(
        run.id,
        record.call,
        run.wallet_id,
        run.account_id,
        run.period_id,
        run.pool,
        utcDay(record.startedAt),
        record.startedAt.toISOString(),
        run.model,
        run.effort,
        record.outcome,
        tools,
        tokens.input,
        tokens.cached,
        tokens.written,
        tokens.output,
        tokens.reasoning,
        record.estimated ? 1 : 0,
        record.ms,
        record.firstByteMs,
        record.costUsd,
        record.points,
        record.error,
      ),
      this.db.prepare(
        `UPDATE runs
            SET tool_calls = tool_calls + ?2,
                tools = CASE WHEN ?3 IS NULL THEN tools WHEN tools IS NULL THEN ?3 ELSE tools || ',' || ?3 END,
                input_tokens = input_tokens + ?4, cached_tokens = cached_tokens + ?5,
                written_tokens = written_tokens + ?6, output_tokens = output_tokens + ?7,
                reasoning_tokens = reasoning_tokens + ?8, first_byte_ms = coalesce(first_byte_ms, ?9),
                active_at = CASE WHEN status = 'running' THEN ?10 ELSE active_at END
          WHERE id = ?1`,
      ).bind(
        run.id,
        record.tools.length,
        tools,
        tokens.input,
        tokens.cached,
        tokens.written,
        tokens.output,
        tokens.reasoning,
        record.firstByteMs,
        now.toISOString(),
      ),
    ];
    if (finish) {
      statements.push(
        this.db.prepare(
          `UPDATE runs
              SET status = ?2, error = ?3, finished_at = ?4,
                  latency_ms = CASE WHEN ?2 = 'answered'
                    THEN CAST(round((julianday(?4) - julianday(created_at)) * 86400000) AS INTEGER) END
            WHERE id = ?1 AND status = 'running'`,
        ).bind(run.id, finish.status, finish.error ?? null, now.toISOString()),
      );
      if (finish.status === "failed") statements.push(this.refund(run.id, now));
    }
    await this.db.batch(statements);
  }

  /** Gives a failed run back everything it was charged, to the cycle and the bonus it came from. */
  private refund(runId: string, now: Date) {
    return this.db.prepare(
      `INSERT INTO adjust (wallet_id, period_id, run_id, kind, allowance, bonus, at)
       SELECT wallet_id, period_id, id, 'refund', -allowance, -bonus, ?2 FROM runs
        WHERE id = ?1 AND status = 'failed' AND (allowance <> 0 OR bonus <> 0)`,
    ).bind(runId, now.toISOString());
  }

  /** This account stopped one of its runs: it keeps what it used and takes no more calls until it goes on. */
  async stop(runId: string, accountId: string, now: Date): Promise<void> {
    await this.db.prepare(
      `UPDATE runs SET status = 'stopped', error = 'stopped', finished_at = ?3
        WHERE id = ?1 AND account_id = ?2 AND status = 'running'`,
    ).bind(runId, accountId, now.toISOString()).run();
  }

  /** 👍 (1), 👎 (-1) or neither (0) on a run of this account. Returns whether the run exists. */
  async rate(runId: string, accountId: string, rating: -1 | 0 | 1): Promise<boolean> {
    const row = await this.db.prepare("UPDATE runs SET rating = ?3 WHERE id = ?1 AND account_id = ?2 RETURNING id")
      .bind(runId, accountId, rating === 0 ? null : rating).first();
    return row !== null;
  }

  // ------------------------------------------------------------------------------------------------------------
  // Web search

  /** Claims an official search for a running run of this account, within the searches its route allows. */
  async claimSearch(runId: string, accountId: string, now: Date): Promise<SearchClaim | "state" | "busy"> {
    const params = [runId, accountId, now.toISOString(), utcDay(now), new Date(now.getTime() - IDLE_MS).toISOString()];
    const running = `EXISTS (SELECT 1 FROM runs WHERE id = ?1 AND account_id = ?2 AND status = 'running' AND active_at > ?5)`;
    const usedUp = `((SELECT count(*) FROM calls WHERE run_id = ?1 AND kind = 'search' AND outcome <> 'failed')
      >= (SELECT searches_max FROM runs WHERE id = ?1))`;
    const [inserted, why] = await this.db.batch([
      this.db.prepare(
        `INSERT INTO calls (kind, run_id, wallet_id, account_id, period_id, pool, day, started_at, outcome)
         SELECT 'search', id, wallet_id, account_id, period_id, pool, ?4, ?3, 'running' FROM runs
          WHERE id = ?1 AND ${running} AND NOT ${usedUp}
         RETURNING id, wallet_id, period_id`,
      ).bind(...params),
      this.db.prepare(`SELECT ${running} AS running`).bind(...params),
    ]);
    const row = inserted.results[0] as { id: number; wallet_id: string; period_id: number } | undefined;
    if (row) return { id: row.id, walletId: row.wallet_id, periodId: row.period_id };
    return (why.results[0] as { running: number }).running ? "busy" : "state";
  }

  /** Claims a search for a question asked with the person's own key: within the day's searches, credits and pool. */
  async claimByokSearch(input: {
    accountId: string;
    wallet: WalletState;
    pool: Pool;
    now: Date;
    daily: number;
    poolUsd: number;
  }): Promise<SearchClaim | "busy" | "quota" | "pool"> {
    const { wallet, now } = input;
    const day = utcDay(now);
    // ?1 account, ?2 wallet, ?3 cycle, ?4 pool, ?5 day, ?6 now, ?7 daily searches, ?8 pool ceiling
    const params = [input.accountId, wallet.walletId, wallet.periodId, input.pool, day, now.toISOString(), input.daily, input.poolUsd];
    const usedUp = `((SELECT count(*) FROM calls WHERE account_id = ?1 AND day = ?5 AND kind = 'search' AND run_id IS NULL) >= ?7)`;
    const overPool = `(coalesce((SELECT cost_usd FROM spend WHERE day = ?5 AND pool = ?4), 0) >= ?8)`;
    const [inserted, why] = await this.db.batch([
      this.db.prepare(
        `INSERT INTO calls (kind, wallet_id, account_id, period_id, pool, day, started_at, outcome)
         SELECT 'search', ?2, ?1, ?3, ?4, ?5, ?6, 'running'
          WHERE NOT ${usedUp} AND ${hasPoints("?3", "?2")} AND NOT ${overPool}
         RETURNING id`,
      ).bind(...params),
      this.db.prepare(`SELECT ${usedUp} AS used_up, ${hasPoints("?3", "?2")} AS has_points`).bind(...params.slice(0, 7)),
    ]);
    const id = (inserted.results[0] as { id: number } | undefined)?.id;
    if (id !== undefined) return { id, walletId: wallet.walletId, periodId: wallet.periodId };
    const state = why.results[0] as { used_up: number; has_points: number };
    return state.used_up ? "busy" : !state.has_points ? "quota" : "pool";
  }

  /** Books a search's outcome, cost and credits (a failed one takes none); an official one counts on its run. */
  async finishSearch(claim: SearchClaim, runId: string | null, record: SearchRecord): Promise<void> {
    const points = record.outcome === "failed" ? 0 : record.points;
    const statements = [
      this.db.prepare(
        `UPDATE calls SET model = ?2, fallback = ?3, outcome = ?4, results = ?5, ms = ?6, cost_usd = ?7, error = ?8,
                          points = ?9, allowance = ?9 - b, bonus = b
           FROM (SELECT ${fromBonus("?9", "?10", "?11")} AS b)
          WHERE calls.id = ?1`,
      ).bind(
        claim.id,
        record.provider,
        record.fallback ? 1 : 0,
        record.outcome,
        record.results,
        record.ms,
        record.costUsd,
        record.error,
        points,
        claim.periodId,
        claim.walletId,
      ),
    ];
    if (runId && record.outcome !== "failed") {
      statements.push(this.db.prepare("UPDATE runs SET web_searches = web_searches + 1 WHERE id = ?1").bind(runId));
    }
    await this.db.batch(statements);
  }

  // ------------------------------------------------------------------------------------------------------------
  // Purchases and packs

  /** Records a verified Pro purchase for the admin's view, with its verified Apple Account. */
  async savePurchase(transaction: SignedTransaction): Promise<void> {
    await this.db.prepare(
      `INSERT INTO purchases (original_transaction_id, product_id, environment, purchase_date, expires_at, revoked_at,
                              account_id)
       VALUES (?1, ?2, ?3, ?4, ?5, (SELECT revoked_at FROM storekit_refunds WHERE transaction_id = ?6
                                      AND environment = ?3 AND account_id = ?7), ?7)
       ON CONFLICT (original_transaction_id) DO UPDATE
          SET environment = excluded.environment, product_id = excluded.product_id, purchase_date = excluded.purchase_date,
              expires_at = excluded.expires_at, revoked_at = excluded.revoked_at, account_id = excluded.account_id,
              last_verified_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')
        WHERE excluded.purchase_date >= purchases.purchase_date`,
    ).bind(
      transaction.originalTransactionId,
      transaction.productId,
      transaction.environment,
      transaction.purchaseDate.toISOString(),
      transaction.expiresDate?.toISOString() ?? null,
      transaction.transactionId,
      transaction.appTransactionId,
    ).run();
  }

  private refundState(tx: SignedTransaction, eventMs: number) {
    return this.db.prepare(
      `INSERT INTO storekit_refunds (environment, transaction_id, account_id, event_ms, revoked_at, refund_milli)
       VALUES (?1, ?2, ?3, ?4, ?5, ?6)
       ON CONFLICT (environment, transaction_id) DO UPDATE SET event_ms = excluded.event_ms,
         revoked_at = excluded.revoked_at, refund_milli = excluded.refund_milli
       WHERE excluded.event_ms > event_ms AND excluded.account_id = account_id`,
    ).bind(tx.environment, tx.transactionId, tx.appTransactionId, eventMs, tx.revocationDate?.toISOString() ?? null, tx.refundMilli);
  }

  async recordRefund(tx: SignedTransaction, eventMs: number) {
    const update = tx.productId === PACK_PRODUCT
      ? this.db.prepare(
        `UPDATE packs SET revoked_at = f.revoked_at, refund_milli = f.refund_milli
           FROM storekit_refunds f
          WHERE packs.transaction_id = ?1 AND f.transaction_id = ?1 AND f.environment = ?2
            AND packs.environment = f.environment AND packs.account_id = f.account_id AND f.event_ms = ?3`,
      ).bind(tx.transactionId, tx.environment, eventMs)
      : this.db.prepare(
        `UPDATE purchases SET revoked_at = f.revoked_at FROM storekit_refunds f
          WHERE original_transaction_id = ?4 AND purchase_date = ?5 AND purchases.account_id = f.account_id
            AND purchases.environment = ?2 AND f.environment = ?2 AND f.transaction_id = ?1 AND f.event_ms = ?3`,
      ).bind(tx.transactionId, tx.environment, eventMs, tx.originalTransactionId, tx.purchaseDate.toISOString());
    await this.db.batch([this.refundState(tx, eventMs), update]);
  }

  async isRevoked(tx: SignedTransaction) {
    return !!await this.db.prepare(
      "SELECT 1 FROM storekit_refunds WHERE environment = ?1 AND transaction_id = ?2 AND account_id = ?3 AND revoked_at IS NOT NULL",
    ).bind(tx.environment, tx.transactionId, tx.appTransactionId).first();
  }

  /** Acknowledge only the signed owner's recorded packs. A prior refund also applies on first redemption. */
  async redeemPacks(accountId: string, walletId: string, packs: SignedTransaction[], points: number, now: Date): Promise<string[]> {
    const statements: D1PreparedStatement[] = [];
    for (const tx of packs) {
      if (tx.appTransactionId !== accountId) continue;
      if (tx.revocationDate) statements.push(this.refundState(tx, tx.revocationDate.getTime()));
      statements.push(this.db.prepare(
        `INSERT INTO packs (transaction_id, wallet_id, account_id, environment, points, redeemed_at, revoked_at, refund_milli)
         SELECT ?1, ?2, ?3, ?4, ?5, ?6, f.revoked_at, f.refund_milli FROM (SELECT 1)
           LEFT JOIN storekit_refunds f ON f.transaction_id = ?1 AND f.environment = ?4 AND f.account_id = ?3
          WHERE true
         ON CONFLICT (transaction_id) DO UPDATE SET
           revoked_at = CASE WHEN excluded.refund_milli IS NULL THEN packs.revoked_at ELSE excluded.revoked_at END,
           refund_milli = coalesce(excluded.refund_milli, packs.refund_milli)
         WHERE packs.account_id = excluded.account_id AND packs.environment = excluded.environment
         RETURNING transaction_id`,
      ).bind(tx.transactionId, walletId, accountId, tx.environment, points, now.toISOString()));
    }
    if (!statements.length) return [];
    const results = await this.db.batch<{ transaction_id: string }>(statements);
    return [...new Set(results.flatMap(({ results }) => results.map((row) => row.transaction_id)))];
  }

  /** Credits a free test pack unless the account took this month's. Returns whether it did. */
  async grantTestPack(accountId: string, walletId: string, points: number, perMonth: number, now: Date): Promise<boolean> {
    const row = await this.db.prepare(
      `INSERT INTO packs (transaction_id, wallet_id, account_id, environment, points, redeemed_at)
       SELECT ?3, ?2, ?1, 'test', ?4, ?5
        WHERE (SELECT count(*) FROM packs WHERE account_id = ?1 AND environment = 'test' AND redeemed_at >= ?6) < ?7
       RETURNING transaction_id`,
    ).bind(accountId, walletId, `test-${crypto.randomUUID()}`, points, now.toISOString(), utcMonth(now), perMonth).first();
    return row !== null;
  }

  // ------------------------------------------------------------------------------------------------------------
  // Feedback

  /** Keeps a transcript the person chose to send, within the account's daily limit. Returns whether it did. */
  async addFeedback(input: { accountId: string; runId: string; note: string | null; transcript: string; now: Date; daily: number }) {
    const row = await this.db.prepare(
      `INSERT INTO feedback (account_id, run_id, note, transcript, created_at)
       SELECT ?1, ?2, ?3, ?4, ?5
        WHERE (SELECT count(*) FROM feedback WHERE account_id = ?1 AND created_at >= ?6) < ?7
       RETURNING id`,
    ).bind(
      input.accountId,
      input.runId,
      input.note,
      input.transcript,
      input.now.toISOString(),
      `${utcDay(input.now)}T00:00:00.000Z`,
      input.daily,
    ).first();
    return row !== null;
  }
}

/** Marks runs nobody continued as stopped, for the admin's numbers (the admin Worker's cron). */
export function sweepIdle(db: D1Database, now: Date) {
  return db.prepare(
    `UPDATE runs SET status = 'stopped', error = coalesce(error, 'idle'), finished_at = ?2
      WHERE status = 'running' AND active_at <= ?1`,
  ).bind(new Date(now.getTime() - IDLE_MS).toISOString(), now.toISOString());
}

export const utcDay = (date: Date) => date.toISOString().slice(0, 10);

/** The start of the UTC month, as stored timestamps are written. */
export const utcMonth = (date: Date) => `${date.toISOString().slice(0, 7)}-01T00:00:00.000Z`;
