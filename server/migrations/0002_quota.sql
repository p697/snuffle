-- The weekly quota (PROTOCOL.md, "Quota"). Questions counted in units become runs charged in points against a weekly
-- allowance, set by a versioned rule document (src/policy.ts). The old question, search, pack, spend, feedback and
-- config rows were test data and are not kept; installs, purchases, models, admin_links and alerts stay.
-- Still never stored: question, context, tool output, search or answer text, except feedback transcripts the person
-- chose to send (deleted after 30 days by the admin Worker's cron).

DROP TABLE questions;
DROP TABLE model_calls;
DROP TABLE searches;
DROP TABLE packs;
DROP TABLE daily_spend;
DROP TABLE feedback;
DROP TABLE app_config;
DROP TABLE config_changes;

-- Safety valves: outside the versioned rules, changed in the admin Worker and applied to the next request. They only
-- refuse new work; they never change what was already used.
CREATE TABLE valves (
  key TEXT PRIMARY KEY,
  value NOT NULL,
  updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);
INSERT INTO valves (key, value) VALUES
  ('paused', ''),                  -- features that start no new runs, comma-separated, or '*' for all
  ('pool_free_usd', 5),            -- model and search spend of free accounts per UTC day; past it no new runs start
  ('pool_paid_usd', 20),           -- the same for trial, Pro and lifetime accounts
  ('promised_multiple', 10),       -- the paywall's promise: paid plans get at least this many free weeks per week
  ('search_provider', 'parallel'), -- parallel (falls back to brave once) or brave
  ('search_usd_parallel', 0.001),  -- what one search costs us, for the books
  ('search_usd_brave', 0.005),
  ('byok_daily_searches', 30),     -- web searches per account and UTC day for questions asked with the person's own key
  ('feedback_daily', 20),          -- feedback transcripts per account and UTC day
  ('test_packs_per_month', 3),     -- free test packs per account and UTC month; 0 before the App Store release
  ('min_build', 364);              -- older app builds are told to update (426): they speak the counted protocol

-- What the owner changed in the admin Worker: valves, models, rules and accounts.
CREATE TABLE admin_changes (
  id INTEGER PRIMARY KEY,
  kind TEXT NOT NULL CHECK (kind IN ('valve', 'model', 'policy', 'account')),
  key TEXT NOT NULL,
  old_value,
  new_value,
  note TEXT,
  changed_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);
CREATE INDEX admin_changes_key ON admin_changes (kind, key);

-- The rules: one row per published version, never changed. `rule` is how it reached people: 'now' (it took nothing
-- away, so every open week moved to it), 'next' (each wallet moves at its next week) or 'emergency' (every open week
-- moved at once although it is tighter; `note` says why).
CREATE TABLE policies (
  version INTEGER PRIMARY KEY,
  body TEXT NOT NULL,
  rule TEXT NOT NULL CHECK (rule IN ('now', 'next', 'emergency')),
  note TEXT,
  published_at TEXT NOT NULL
);
INSERT INTO policies (version, rule, note, published_at, body) VALUES (1, 'now', '起步值', '2026-12-03T00:00:00.000Z', '{
  "plans": {
    "free": { "weekly": 150, "dailyRuns": 20, "tasks": 1, "byok": false, "features": ["ask", "brief"] },
    "trial": { "weekly": 1500, "dailyRuns": 60, "tasks": 10, "byok": true, "features": ["ask", "brief", "weekly", "watch", "task_ask"] },
    "pro": { "weekly": 1500, "dailyRuns": 60, "tasks": 10, "byok": true, "features": ["ask", "brief", "weekly", "watch", "task_ask"] },
    "lifetime": { "weekly": 1500, "dailyRuns": 60, "tasks": 10, "byok": true, "features": ["ask", "brief", "weekly", "watch", "task_ask"] }
  },
  "routes": {
    "*/ask": [{ "name": "default", "weight": 1, "model": "gpt-6.1-terra", "effort": "low", "searches": 2 }],
    "*/task_ask": [{ "name": "default", "weight": 1, "model": "gpt-6.1-terra", "effort": "low", "searches": 2 }],
    "*/brief": [
      { "name": "rules", "weight": 50, "model": null, "effort": null, "searches": 0 },
      { "name": "luna", "weight": 50, "model": "gpt-6-luna", "effort": "low", "searches": 0 }
    ],
    "*/weekly": [{ "name": "default", "weight": 1, "model": "gpt-6-luna", "effort": "low", "searches": 0 }],
    "*/watch": [{ "name": "rules", "weight": 1, "model": null, "effort": null, "searches": 0 }]
  },
  "prices": {
    "models": { "gpt-6.1-terra": 1, "gpt-6-luna": 1, "claude-sonnet-5-5": 1, "claude-haiku-5-5": 1 },
    "features": { "ask": 1, "brief": 1.5, "weekly": 1.5, "watch": 1.5, "task_ask": 1.5 },
    "search": 15,
    "runFee": { "brief": 5, "weekly": 10, "watch": 5 },
    "pack": 800,
    "runMax": 400,
    "callsMax": 6
  }
}');

-- The rules the admin is editing, not yet published (one row).
CREATE TABLE policy_draft (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  body TEXT NOT NULL,
  based_on INTEGER NOT NULL,
  saved_at TEXT NOT NULL
);

-- AskEval results the admin records next to a model's prices, to compare before routing to it.
ALTER TABLE models ADD COLUMN eval_score REAL;
ALTER TABLE models ADD COLUMN eval_usd REAL;     -- per question
ALTER TABLE models ADD COLUMN eval_ms INTEGER;   -- median per question
ALTER TABLE models ADD COLUMN eval_at TEXT;

-- Points live in wallets. Each account has its own; shared wallets (teams) would point several accounts at one.
CREATE TABLE wallets (
  id TEXT PRIMARY KEY,
  anchor_ms INTEGER NOT NULL,          -- first use: weeks run in 7-day steps from it
  bonus REAL NOT NULL DEFAULT 0,       -- points from packs and grants not yet used; below 0 after a refunded pack
  created_at TEXT NOT NULL
);

CREATE TABLE accounts (
  id TEXT PRIMARY KEY,                 -- AppTransaction id, or 'install:<id>' where installs are accounts
  wallet_id TEXT NOT NULL,
  plan TEXT NOT NULL,                  -- as last seen
  weekly_override INTEGER,             -- set by the admin: this many points a week, whatever the plan gives
  blocked_at TEXT,                     -- set by the admin: no new runs or searches
  created_at TEXT NOT NULL,
  seen_at TEXT NOT NULL
);
CREATE INDEX accounts_wallet ON accounts (wallet_id);
CREATE INDEX accounts_seen ON accounts (seen_at);

-- A wallet's week: the rules version it keeps, and the points it may use and has used.
CREATE TABLE periods (
  id INTEGER PRIMARY KEY,
  wallet_id TEXT NOT NULL,
  start_ms INTEGER NOT NULL,
  end_ms INTEGER NOT NULL,
  policy_version INTEGER NOT NULL,
  plan TEXT NOT NULL,                  -- as last seen this week
  limit_points INTEGER NOT NULL,
  used_points REAL NOT NULL DEFAULT 0, -- may pass the limit: a run already under way finishes
  UNIQUE (wallet_id, start_ms)
);
CREATE INDEX periods_end ON periods (end_ms);

-- One question or task run: what it used, how it ended and what it cost. A run is charged per model call and search
-- as they finish; one that fails on our side is given back whole.
CREATE TABLE runs (
  id TEXT PRIMARY KEY,                 -- the app's UUID
  wallet_id TEXT NOT NULL,
  account_id TEXT NOT NULL,
  install_id TEXT NOT NULL,
  period_id INTEGER NOT NULL,
  policy_version INTEGER NOT NULL,
  plan TEXT NOT NULL,
  pool TEXT NOT NULL CHECK (pool IN ('free', 'paid')),
  feature TEXT NOT NULL,
  route TEXT NOT NULL,                 -- the rule that matched, e.g. '*/ask'
  arm TEXT NOT NULL,
  model TEXT,
  effort TEXT,
  searches_max INTEGER NOT NULL,
  conversation_id TEXT,                -- runs of one conversation share it: follow-ups
  status TEXT NOT NULL DEFAULT 'running' CHECK (status IN ('running', 'answered', 'failed', 'stopped')),
  day TEXT NOT NULL,                   -- UTC day it started
  build INTEGER NOT NULL,
  calls INTEGER NOT NULL DEFAULT 0,          -- model calls started
  tool_calls INTEGER NOT NULL DEFAULT 0,
  tools TEXT,                                -- names of the tools the model called, in order, comma-separated
  web_searches INTEGER NOT NULL DEFAULT 0,
  input_tokens INTEGER NOT NULL DEFAULT 0,   -- uncached
  cached_tokens INTEGER NOT NULL DEFAULT 0,
  written_tokens INTEGER NOT NULL DEFAULT 0,
  output_tokens INTEGER NOT NULL DEFAULT 0,  -- reasoning included
  reasoning_tokens INTEGER NOT NULL DEFAULT 0,
  cost_usd REAL NOT NULL DEFAULT 0,
  points REAL NOT NULL DEFAULT 0,            -- net of refunds
  weekly REAL NOT NULL DEFAULT 0,            -- of which from the week
  bonus REAL NOT NULL DEFAULT 0,             -- and from packs and grants
  first_byte_ms INTEGER,                     -- the first call's, from the provider
  latency_ms INTEGER,                        -- first call started to answered
  rating INTEGER CHECK (rating IN (-1, 1)),  -- 👍 or 👎, nothing else
  error TEXT,                                -- an error code, never text from the model or the app
  created_at TEXT NOT NULL,
  active_at TEXT NOT NULL,                   -- last model call started
  finished_at TEXT
);
CREATE INDEX runs_account_day ON runs (account_id, day);
CREATE INDEX runs_wallet ON runs (wallet_id, created_at);
CREATE INDEX runs_running ON runs (active_at) WHERE status = 'running';
CREATE INDEX runs_day ON runs (day);
CREATE INDEX runs_conversation ON runs (conversation_id) WHERE conversation_id IS NOT NULL;

-- Every model call and web search, with its cost and the points it took. Kept 30 days.
CREATE TABLE calls (
  id INTEGER PRIMARY KEY,
  kind TEXT NOT NULL CHECK (kind IN ('model', 'search')),
  run_id TEXT,                         -- null for a search of a question asked with the person's own key
  n INTEGER,                           -- a model call's number in its run, from 1
  wallet_id TEXT NOT NULL,
  account_id TEXT NOT NULL,
  period_id INTEGER NOT NULL,
  pool TEXT NOT NULL CHECK (pool IN ('free', 'paid')),
  day TEXT NOT NULL,                   -- UTC day it started
  started_at TEXT NOT NULL,
  model TEXT,                          -- the model, or the search provider that answered (or was tried last)
  effort TEXT,
  outcome TEXT NOT NULL CHECK (outcome IN ('running', 'tools', 'answered', 'failed', 'stopped', 'ok', 'empty')),
  tools TEXT,
  input_tokens INTEGER NOT NULL DEFAULT 0,
  cached_tokens INTEGER NOT NULL DEFAULT 0,
  written_tokens INTEGER NOT NULL DEFAULT 0,
  output_tokens INTEGER NOT NULL DEFAULT 0,
  reasoning_tokens INTEGER NOT NULL DEFAULT 0,
  estimated INTEGER NOT NULL DEFAULT 0, -- 1 when the provider did not report usage and it was estimated
  fallback INTEGER NOT NULL DEFAULT 0,  -- a search Parallel failed and Brave answered
  results INTEGER NOT NULL DEFAULT 0,
  ms INTEGER,
  first_byte_ms INTEGER,
  cost_usd REAL NOT NULL DEFAULT 0,
  points REAL NOT NULL DEFAULT 0,
  weekly REAL NOT NULL DEFAULT 0,
  bonus REAL NOT NULL DEFAULT 0,
  error TEXT,                          -- e.g. 'openai_429', 'stream', 'parallel_402,brave_timeout'
  UNIQUE (run_id, n)
);
CREATE INDEX calls_wallet ON calls (wallet_id, started_at);
CREATE INDEX calls_run ON calls (run_id) WHERE run_id IS NOT NULL;
CREATE INDEX calls_byok ON calls (account_id, day) WHERE kind = 'search' AND run_id IS NULL;
CREATE INDEX calls_started ON calls (started_at);

-- Points moved other than by a call: run fees, refunds of runs that failed on our side, packs, the admin's grants and
-- resets. `weekly` and `bonus` are points taken (negative gives back or adds).
CREATE TABLE adjust (
  id INTEGER PRIMARY KEY,
  wallet_id TEXT NOT NULL,
  period_id INTEGER,
  run_id TEXT,
  kind TEXT NOT NULL CHECK (kind IN ('run_fee', 'refund', 'pack', 'pack_revoked', 'grant', 'reset')),
  weekly REAL NOT NULL DEFAULT 0,
  bonus REAL NOT NULL DEFAULT 0,
  note TEXT,                           -- the admin's reason, or the pack's transaction id
  at TEXT NOT NULL
);
CREATE INDEX adjust_wallet ON adjust (wallet_id, at);
CREATE INDEX adjust_run ON adjust (run_id) WHERE run_id IS NOT NULL;

-- Question packs (consumable ai.snuffle.ask.pack, and test packs), credited once per transaction to the account that
-- sent it first.
CREATE TABLE packs (
  transaction_id TEXT PRIMARY KEY,
  wallet_id TEXT NOT NULL,
  account_id TEXT NOT NULL,
  environment TEXT NOT NULL,           -- 'test' for a free test pack
  points INTEGER NOT NULL CHECK (points >= 0), -- fixed when it is redeemed
  revoked_at TEXT,                     -- refunded: its points are taken back
  redeemed_at TEXT NOT NULL
);
CREATE INDEX packs_account ON packs (account_id, redeemed_at);

-- Spend per UTC day and pool, against the pool's ceiling.
CREATE TABLE spend (
  day TEXT NOT NULL,
  pool TEXT NOT NULL CHECK (pool IN ('free', 'paid')),
  cost_usd REAL NOT NULL DEFAULT 0,
  PRIMARY KEY (day, pool)
);

-- Transcripts the person chose to send with feedback. Deleted after 30 days.
CREATE TABLE feedback (
  id INTEGER PRIMARY KEY,
  account_id TEXT NOT NULL,
  run_id TEXT NOT NULL,
  note TEXT,
  transcript TEXT NOT NULL,
  created_at TEXT NOT NULL
);
CREATE INDEX feedback_account ON feedback (account_id, created_at);
CREATE INDEX feedback_created ON feedback (created_at);

-- Points and dollars are booked by these triggers, so no code path can charge or spend without them: a call moves its
-- week, its wallet's bonus, its run and its pool's day; an adjustment moves its week, bonus and run; a pack credits
-- its wallet once and takes the points back once if it is refunded.
CREATE TRIGGER calls_booked AFTER INSERT ON calls
BEGIN
  UPDATE periods SET used_points = used_points + NEW.weekly WHERE id = NEW.period_id;
  UPDATE wallets SET bonus = bonus - NEW.bonus WHERE id = NEW.wallet_id AND NEW.bonus <> 0;
  UPDATE runs SET points = points + NEW.points, weekly = weekly + NEW.weekly, bonus = bonus + NEW.bonus,
                  cost_usd = cost_usd + NEW.cost_usd
   WHERE id = NEW.run_id;
  INSERT INTO spend (day, pool, cost_usd) VALUES (NEW.day, NEW.pool, NEW.cost_usd)
  ON CONFLICT (day, pool) DO UPDATE SET cost_usd = cost_usd + excluded.cost_usd;
END;

CREATE TRIGGER calls_rebooked AFTER UPDATE OF points, weekly, bonus, cost_usd ON calls
BEGIN
  UPDATE periods SET used_points = used_points + NEW.weekly - OLD.weekly WHERE id = NEW.period_id;
  UPDATE wallets SET bonus = bonus - (NEW.bonus - OLD.bonus) WHERE id = NEW.wallet_id AND NEW.bonus <> OLD.bonus;
  UPDATE runs SET points = points + NEW.points - OLD.points, weekly = weekly + NEW.weekly - OLD.weekly,
                  bonus = bonus + NEW.bonus - OLD.bonus, cost_usd = cost_usd + NEW.cost_usd - OLD.cost_usd
   WHERE id = NEW.run_id;
  INSERT INTO spend (day, pool, cost_usd) VALUES (NEW.day, NEW.pool, NEW.cost_usd - OLD.cost_usd)
  ON CONFLICT (day, pool) DO UPDATE SET cost_usd = cost_usd + excluded.cost_usd;
END;

CREATE TRIGGER adjust_booked AFTER INSERT ON adjust
BEGIN
  UPDATE periods SET used_points = used_points + NEW.weekly WHERE id = NEW.period_id AND NEW.weekly <> 0;
  UPDATE wallets SET bonus = bonus - NEW.bonus WHERE id = NEW.wallet_id AND NEW.bonus <> 0;
  UPDATE runs SET points = points + NEW.weekly + NEW.bonus, weekly = weekly + NEW.weekly, bonus = bonus + NEW.bonus
   WHERE id = NEW.run_id;
END;

CREATE TRIGGER pack_credited AFTER INSERT ON packs WHEN NEW.revoked_at IS NULL
BEGIN
  INSERT INTO adjust (wallet_id, kind, bonus, note, at) VALUES (NEW.wallet_id, 'pack', -NEW.points, NEW.transaction_id, NEW.redeemed_at);
END;

CREATE TRIGGER pack_revoked AFTER UPDATE OF revoked_at ON packs WHEN OLD.revoked_at IS NULL AND NEW.revoked_at IS NOT NULL
BEGIN
  INSERT INTO adjust (wallet_id, kind, bonus, note, at) VALUES (NEW.wallet_id, 'pack_revoked', NEW.points, NEW.transaction_id, NEW.revoked_at);
END;
