-- Snuffle ask (问问) on D1: App Attest keys, Pro purchases and question packs, one metadata row per question and a
-- daily spend ledger. Question, answer, context and tool output text are never stored.
-- Only the Worker reaches this database; there is no client access to it.

-- Operator-tunable limits (wrangler d1 execute snuffle --remote --command "UPDATE app_config SET value = …").
CREATE TABLE app_config (
  key TEXT PRIMARY KEY,
  value REAL NOT NULL,
  updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);
INSERT INTO app_config (key, value) VALUES
  ('daily_usd_ceiling', 10),          -- model spend of all installs together per UTC day, checked before each model call
  ('trial_questions', 5),             -- free plan: once per install
  ('monthly_questions', 50),          -- monthly or yearly Pro: per purchase and subscription month
  ('lifetime_grant', 100),            -- lifetime Pro: once per purchase
  ('pack_questions', 100),            -- per ai.snuffle.ask.pack transaction, fixed when it is redeemed
  ('max_installs_per_purchase', 3),   -- installs that may share one App Store purchase
  ('install_daily_questions', 60),    -- questions started per install per UTC day, whatever became of them
  ('min_build', 1);                   -- older app builds are told to update (426)

-- The App Attest key of each install. Attesting again replaces it.
CREATE TABLE installs (
  install_id TEXT PRIMARY KEY,
  key_id TEXT NOT NULL,                -- base64 SHA-256 of the public key, as the app sends it
  public_key TEXT NOT NULL,            -- uncompressed P-256 point, base64
  counter INTEGER NOT NULL DEFAULT 0,  -- the last assertion's counter; each assertion must exceed it
  environment TEXT NOT NULL CHECK (environment IN ('production', 'development')),
  attested_at TEXT NOT NULL,
  asserted_at TEXT
);

-- Pro purchases seen by the server, keyed by the original transaction, and which installs presented them.
CREATE TABLE purchases (
  original_transaction_id TEXT PRIMARY KEY,
  product_id TEXT NOT NULL,
  environment TEXT NOT NULL,
  purchase_date TEXT NOT NULL,         -- of the newest transaction presented: subscription months count from it
  expires_at TEXT,
  revoked_at TEXT,
  first_seen_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
  last_verified_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);

CREATE TABLE purchase_installs (
  original_transaction_id TEXT NOT NULL REFERENCES purchases ON DELETE CASCADE,
  install_id TEXT NOT NULL,
  linked_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
  PRIMARY KEY (original_transaction_id, install_id)
);

-- Question packs (consumable ai.snuffle.ask.pack), credited once per transaction to the install that sent it first.
CREATE TABLE packs (
  transaction_id TEXT PRIMARY KEY,
  install_id TEXT NOT NULL,
  environment TEXT NOT NULL,
  questions INTEGER NOT NULL CHECK (questions >= 0),
  revoked_at TEXT,                     -- refunded: its questions are no longer credited
  redeemed_at TEXT NOT NULL
);
CREATE INDEX packs_install ON packs (install_id);

-- One row per question: the unit it took, its outcome and what it cost. Never its text.
-- A question holds its unit while it is running and active in the last 10 minutes, and keeps it once answered.
CREATE TABLE questions (
  question_id TEXT PRIMARY KEY,
  install_id TEXT NOT NULL,
  purchase_id TEXT,                    -- the purchase whose allowance or grant it used
  source TEXT NOT NULL CHECK (source IN ('allowance', 'grant', 'trial', 'pack')),
  status TEXT NOT NULL DEFAULT 'running' CHECK (status IN ('running', 'answered', 'failed', 'stopped')),
  day TEXT NOT NULL,                   -- UTC day it started: daily limits and the spend ledger
  toolset INTEGER NOT NULL,
  locale TEXT,
  model TEXT NOT NULL,
  effort TEXT NOT NULL,
  steps INTEGER NOT NULL DEFAULT 0,          -- model calls started
  tool_calls INTEGER NOT NULL DEFAULT 0,     -- function calls sent to the phone
  web_searches INTEGER NOT NULL DEFAULT 0,
  input_tokens INTEGER NOT NULL DEFAULT 0,
  cached_tokens INTEGER NOT NULL DEFAULT 0,
  output_tokens INTEGER NOT NULL DEFAULT 0,  -- including reasoning
  reasoning_tokens INTEGER NOT NULL DEFAULT 0,
  cost_usd REAL NOT NULL DEFAULT 0,          -- booked after every model call, whatever the outcome
  latency_ms INTEGER,                        -- first request to answer
  error TEXT,                                -- an error code, never text from the model or the app
  created_at TEXT NOT NULL,
  active_at TEXT NOT NULL,                   -- last model call started
  finished_at TEXT
);
CREATE INDEX questions_install_day ON questions (install_id, day);
CREATE INDEX questions_install_source ON questions (install_id, source);
CREATE INDEX questions_purchase ON questions (purchase_id, source, created_at) WHERE purchase_id IS NOT NULL;
CREATE INDEX questions_running ON questions (active_at) WHERE status = 'running';
CREATE INDEX questions_day ON questions (day);

-- Model spend per UTC day, kept by the triggers below so no code path can spend without booking it.
CREATE TABLE daily_spend (
  day TEXT PRIMARY KEY,
  cost_usd REAL NOT NULL DEFAULT 0
);

CREATE TRIGGER questions_open_day AFTER INSERT ON questions
BEGIN
  INSERT INTO daily_spend (day) VALUES (NEW.day) ON CONFLICT (day) DO NOTHING;
END;

CREATE TRIGGER questions_book_cost AFTER UPDATE OF cost_usd ON questions
WHEN NEW.cost_usd <> OLD.cost_usd
BEGIN
  UPDATE daily_spend SET cost_usd = cost_usd + NEW.cost_usd - OLD.cost_usd WHERE day = NEW.day;
END;

-- For operators (wrangler d1 execute snuffle --remote --command "SELECT * FROM usage_by_day LIMIT 7").
CREATE VIEW usage_by_day AS
SELECT q.day,
       count(*) AS questions,
       sum(q.status = 'answered') AS answered,
       sum(q.status = 'failed') AS failed,
       sum(q.status = 'stopped') AS stopped,
       count(DISTINCT q.install_id) AS installs,
       sum(q.steps) AS model_calls,
       sum(q.tool_calls) AS tool_calls,
       sum(q.web_searches) AS web_searches,
       sum(q.input_tokens) AS input_tokens,
       sum(q.cached_tokens) AS cached_tokens,
       sum(q.output_tokens) AS output_tokens,
       round(sum(q.cost_usd), 4) AS cost_usd,
       round(sum(q.cost_usd) / max(1, sum(q.status = 'answered')), 5) AS usd_per_answer,
       round(avg(CASE WHEN q.status = 'answered' THEN q.latency_ms END)) AS avg_latency_ms
  FROM questions q
 GROUP BY q.day
 ORDER BY q.day DESC;

CREATE VIEW usage_by_source AS
SELECT day, source, count(*) AS questions, sum(status = 'answered') AS answered, round(sum(cost_usd), 4) AS cost_usd
  FROM questions
 GROUP BY day, source
 ORDER BY day DESC, source;

CREATE VIEW usage_by_install_today AS
SELECT install_id,
       purchase_id,
       count(*) AS questions,
       sum(status = 'answered') AS answered,
       sum(steps) AS model_calls,
       round(sum(cost_usd), 4) AS cost_usd,
       max(created_at) AS last_question
  FROM questions
 WHERE day = strftime('%Y-%m-%d', 'now')
 GROUP BY install_id, purchase_id
 ORDER BY cost_usd DESC;

CREATE VIEW errors_by_day AS
SELECT day, error, count(*) AS questions
  FROM questions
 WHERE error IS NOT NULL
 GROUP BY day, error
 ORDER BY day DESC, questions DESC;
