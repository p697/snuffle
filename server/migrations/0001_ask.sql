-- Snuffle ask (问问) on D1 (PROTOCOL.md): the question runs on the phone, official model calls go through the relay,
-- accounts follow the Apple Account (AppTransaction), and web search and feedback are endpoints. Only the Worker and
-- the admin Worker reach this database.
-- Question, context, tool output, search and answer text are never stored, except feedback transcripts the person
-- chose to send (deleted after 30 days by the admin Worker's cron).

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

-- Operator settings, changed in the admin Worker (each change is logged in config_changes). Values keep their type:
-- numbers for limits, text for the official model, effort and search provider.
CREATE TABLE app_config (
  key TEXT PRIMARY KEY,
  value NOT NULL,
  updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);
INSERT INTO app_config (key, value) VALUES
  ('official_model', 'gpt-6.1-terra'), -- a row of `models`: its provider decides the protocol
  ('official_effort', 'low'),          -- one of the model's `efforts`
  ('search_provider', 'parallel'),     -- parallel (falls back to brave once) or brave
  ('daily_usd_ceiling', 10),           -- model and search spend of everyone per UTC day, checked before each call
  ('trial_questions', 5),              -- free plan: once per account
  ('monthly_questions', 50),           -- Pro (subscription or lifetime): per purchase and month of the purchase
  ('pack_questions', 20),              -- per ai.snuffle.ask.pack transaction, fixed when it is redeemed
  ('test_packs_per_month', 3),         -- free test packs per account and UTC month; 0 before the App Store release
  ('account_daily_questions', 60),     -- questions started per account and UTC day, whatever became of them
  ('question_searches', 2),            -- official web searches per question
  ('byok_daily_searches', 30),         -- own-key web searches per account and UTC day
  ('feedback_daily', 20),              -- feedback transcripts per account and UTC day
  ('search_usd_parallel', 0.001),      -- what one search costs, for the ledger
  ('search_usd_brave', 0.005),
  ('min_build', 1);                    -- older app builds are told to update (426)

CREATE TABLE config_changes (
  id INTEGER PRIMARY KEY,
  key TEXT NOT NULL,
  old_value,
  new_value,
  changed_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);

-- The models official questions may use, with what they cost in USD per million tokens. A model missing here, or
-- without a key for its provider, is refused (503) rather than run unmetered.
CREATE TABLE models (
  id TEXT PRIMARY KEY,                 -- the provider's model id
  provider TEXT NOT NULL CHECK (provider IN ('openai', 'anthropic')),
  input_usd REAL NOT NULL,             -- uncached input
  cached_usd REAL NOT NULL,            -- cache reads
  written_usd REAL NOT NULL,           -- cache writes (Anthropic)
  output_usd REAL NOT NULL,            -- output, reasoning included
  efforts TEXT NOT NULL                -- the efforts the admin may pick, comma-separated
);
INSERT INTO models (id, provider, input_usd, cached_usd, written_usd, output_usd, efforts) VALUES
  ('gpt-6.1-terra', 'openai', 1, 0.05, 0, 5, 'low,medium,high'),
  ('gpt-6-luna', 'openai', 0.1, 0.01, 0, 0.5, 'low,medium,high'),
  ('claude-sonnet-5-5', 'anthropic', 2, 0.1, 2.5, 10, 'low,medium,high'),
  ('claude-haiku-5-5', 'anthropic', 0.1, 0.01, 0.125, 0.5, 'low,medium,high');

-- Pro purchases seen by the server, keyed by the original transaction. Their allowance is counted per purchase.
CREATE TABLE purchases (
  original_transaction_id TEXT PRIMARY KEY,
  product_id TEXT NOT NULL,
  environment TEXT NOT NULL,
  purchase_date TEXT NOT NULL,         -- months of the allowance count from it
  expires_at TEXT,
  revoked_at TEXT,
  account_id TEXT NOT NULL,            -- the account that presented it last
  first_seen_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
  last_verified_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);

-- Question packs (consumable ai.snuffle.ask.pack, and test packs), credited once per transaction to the account that
-- sent it first.
CREATE TABLE packs (
  transaction_id TEXT PRIMARY KEY,
  account_id TEXT NOT NULL,
  environment TEXT NOT NULL,           -- 'test' for a free test pack
  questions INTEGER NOT NULL CHECK (questions >= 0),
  revoked_at TEXT,                     -- refunded: its questions are no longer credited
  redeemed_at TEXT NOT NULL
);
CREATE INDEX packs_account ON packs (account_id);

-- One row per official question: the unit it took, its outcome and what it cost. A question holds its unit while it
-- is running and had a model call in the last 10 minutes, and keeps it once answered.
CREATE TABLE questions (
  question_id TEXT PRIMARY KEY,
  account_id TEXT NOT NULL,            -- AppTransaction id, or 'install:<id>' where installs are accounts
  install_id TEXT NOT NULL,
  purchase_id TEXT,                    -- the purchase whose allowance it used
  source TEXT NOT NULL CHECK (source IN ('allowance', 'trial', 'pack')),
  status TEXT NOT NULL DEFAULT 'running' CHECK (status IN ('running', 'answered', 'failed', 'stopped')),
  day TEXT NOT NULL,                   -- UTC day it started
  build INTEGER NOT NULL,
  model TEXT NOT NULL,
  effort TEXT NOT NULL,
  calls INTEGER NOT NULL DEFAULT 0,          -- model calls started
  tool_calls INTEGER NOT NULL DEFAULT 0,
  tools TEXT,                                -- names of the tools the model called, in order, comma-separated
  web_searches INTEGER NOT NULL DEFAULT 0,
  input_tokens INTEGER NOT NULL DEFAULT 0,   -- uncached
  cached_tokens INTEGER NOT NULL DEFAULT 0,
  written_tokens INTEGER NOT NULL DEFAULT 0,
  output_tokens INTEGER NOT NULL DEFAULT 0,  -- reasoning included
  reasoning_tokens INTEGER NOT NULL DEFAULT 0,
  cost_usd REAL NOT NULL DEFAULT 0,          -- model calls and web searches, booked as they finish
  latency_ms INTEGER,                        -- first call started to answered
  error TEXT,                                -- an error code, never text from the model or the app
  created_at TEXT NOT NULL,
  active_at TEXT NOT NULL,                   -- last model call started
  finished_at TEXT
);
CREATE INDEX questions_account_day ON questions (account_id, day);
CREATE INDEX questions_account_source ON questions (account_id, source);
CREATE INDEX questions_purchase ON questions (purchase_id, created_at) WHERE purchase_id IS NOT NULL;
CREATE INDEX questions_running ON questions (active_at) WHERE status = 'running';
CREATE INDEX questions_day ON questions (day);
CREATE INDEX questions_created ON questions (created_at);

-- Every official model call, for the admin's question detail and latency.
CREATE TABLE model_calls (
  question_id TEXT NOT NULL,
  call INTEGER NOT NULL,               -- 1 for the question's first call
  started_at TEXT NOT NULL,
  ms INTEGER NOT NULL,
  first_byte_ms INTEGER,               -- until the provider's first byte
  outcome TEXT NOT NULL CHECK (outcome IN ('tools', 'answered', 'failed', 'stopped')),
  tools TEXT,
  input_tokens INTEGER NOT NULL,
  cached_tokens INTEGER NOT NULL,
  written_tokens INTEGER NOT NULL,
  output_tokens INTEGER NOT NULL,
  reasoning_tokens INTEGER NOT NULL,
  estimated INTEGER NOT NULL DEFAULT 0, -- 1 when the provider did not report usage and it was estimated
  cost_usd REAL NOT NULL,
  error TEXT,                          -- e.g. 'openai_429', 'stream', 'stopped'
  PRIMARY KEY (question_id, call)
);
CREATE INDEX model_calls_started ON model_calls (started_at);

-- Every web search, official or own-key. Never the query or results.
CREATE TABLE searches (
  id INTEGER PRIMARY KEY,
  day TEXT NOT NULL,
  account_id TEXT NOT NULL,
  question_id TEXT,
  byok INTEGER NOT NULL,
  provider TEXT,                       -- the provider that answered, or the last one tried
  fallback INTEGER NOT NULL DEFAULT 0, -- 1 when Parallel failed and Brave answered
  outcome TEXT NOT NULL DEFAULT 'running' CHECK (outcome IN ('running', 'ok', 'empty', 'failed')),
  results INTEGER NOT NULL DEFAULT 0,
  ms INTEGER,
  cost_usd REAL NOT NULL DEFAULT 0,
  error TEXT,                          -- the providers that failed: 'parallel_402' (balance), 'brave_timeout', ...
  created_at TEXT NOT NULL
);
CREATE INDEX searches_account_day ON searches (account_id, day) WHERE byok = 1;
CREATE INDEX searches_question ON searches (question_id) WHERE question_id IS NOT NULL;
CREATE INDEX searches_created ON searches (created_at);

-- Transcripts the person chose to send with feedback. Deleted after 30 days.
CREATE TABLE feedback (
  id INTEGER PRIMARY KEY,
  account_id TEXT NOT NULL,
  question_id TEXT NOT NULL,
  note TEXT,
  transcript TEXT NOT NULL,
  created_at TEXT NOT NULL
);
CREATE INDEX feedback_account ON feedback (account_id, created_at);
CREATE INDEX feedback_created ON feedback (created_at);

-- Spend per UTC day, kept by the triggers below so no code path can spend without booking it: question costs (model
-- calls and official searches) and own-key searches.
CREATE TABLE daily_spend (
  day TEXT PRIMARY KEY,
  cost_usd REAL NOT NULL DEFAULT 0
);

CREATE TRIGGER questions_book_cost AFTER UPDATE OF cost_usd ON questions
WHEN NEW.cost_usd <> OLD.cost_usd
BEGIN
  INSERT INTO daily_spend (day, cost_usd) VALUES (NEW.day, NEW.cost_usd - OLD.cost_usd)
  ON CONFLICT (day) DO UPDATE SET cost_usd = cost_usd + excluded.cost_usd;
END;

CREATE TRIGGER searches_book_cost AFTER UPDATE OF cost_usd ON searches
WHEN NEW.byok = 1 AND NEW.cost_usd <> OLD.cost_usd
BEGIN
  INSERT INTO daily_spend (day, cost_usd) VALUES (NEW.day, NEW.cost_usd - OLD.cost_usd)
  ON CONFLICT (day) DO UPDATE SET cost_usd = cost_usd + excluded.cost_usd;
END;

-- Admin Worker: single-use sign-in links and the alerts already sent (so each goes out once per period).
CREATE TABLE admin_links (
  id TEXT PRIMARY KEY,
  expires_at TEXT NOT NULL,
  used_at TEXT
);

CREATE TABLE alerts (
  key TEXT PRIMARY KEY,                -- e.g. 'ceiling_80:2026-12-03'
  sent_at TEXT NOT NULL
);
