-- Credits (积分): $1 of model price is 1,000 credits, and each model's multiplier sets the margin (above 1 earns,
-- below 1 subsidizes), as in YouMind and Isaac Codex. Every change applies at once: the rules have no per-week
-- versions any more, a model's multiplier and the search multiplier apply to the next call, and allowances come back
-- every `cycleDays` (30 to start) instead of every week. No account had used the relay when this ran.

ALTER TABLE models ADD COLUMN multiplier REAL NOT NULL DEFAULT 1.5;
-- Search is charged at what it costs, as YouMind does.
INSERT INTO valves (key, value) VALUES ('search_multiplier', 1);
-- Builds before credits read a week of shares; they are asked to update.
UPDATE valves SET value = 406 WHERE key = 'min_build';

-- "weekly" meant the part taken from the week's allowance; the allowance is now per cycle.
ALTER TABLE accounts RENAME COLUMN weekly_override TO allowance_override;
ALTER TABLE periods DROP COLUMN policy_version;
DROP TRIGGER calls_booked;
DROP TRIGGER calls_rebooked;
DROP TRIGGER adjust_booked;
ALTER TABLE runs RENAME COLUMN weekly TO allowance;
ALTER TABLE calls RENAME COLUMN weekly TO allowance;
ALTER TABLE adjust RENAME COLUMN weekly TO allowance;

CREATE TRIGGER calls_booked AFTER INSERT ON calls
BEGIN
  UPDATE periods SET used_points = used_points + NEW.allowance WHERE id = NEW.period_id;
  UPDATE wallets SET bonus = bonus - NEW.bonus WHERE id = NEW.wallet_id AND NEW.bonus <> 0;
  UPDATE runs SET points = points + NEW.points, allowance = allowance + NEW.allowance, bonus = bonus + NEW.bonus,
                  cost_usd = cost_usd + NEW.cost_usd
   WHERE id = NEW.run_id;
  INSERT INTO spend (day, pool, cost_usd) VALUES (NEW.day, NEW.pool, NEW.cost_usd)
  ON CONFLICT (day, pool) DO UPDATE SET cost_usd = cost_usd + excluded.cost_usd;
END;

CREATE TRIGGER calls_rebooked AFTER UPDATE OF points, allowance, bonus, cost_usd ON calls
BEGIN
  UPDATE periods SET used_points = used_points + NEW.allowance - OLD.allowance WHERE id = NEW.period_id;
  UPDATE wallets SET bonus = bonus - (NEW.bonus - OLD.bonus) WHERE id = NEW.wallet_id AND NEW.bonus <> OLD.bonus;
  UPDATE runs SET points = points + NEW.points - OLD.points, allowance = allowance + NEW.allowance - OLD.allowance,
                  bonus = bonus + NEW.bonus - OLD.bonus, cost_usd = cost_usd + NEW.cost_usd - OLD.cost_usd
   WHERE id = NEW.run_id;
  INSERT INTO spend (day, pool, cost_usd) VALUES (NEW.day, NEW.pool, NEW.cost_usd - OLD.cost_usd)
  ON CONFLICT (day, pool) DO UPDATE SET cost_usd = cost_usd + excluded.cost_usd;
END;

CREATE TRIGGER adjust_booked AFTER INSERT ON adjust
BEGIN
  UPDATE periods SET used_points = used_points + NEW.allowance WHERE id = NEW.period_id AND NEW.allowance <> 0;
  UPDATE wallets SET bonus = bonus - NEW.bonus WHERE id = NEW.wallet_id AND NEW.bonus <> 0;
  UPDATE runs SET points = points + NEW.allowance + NEW.bonus, allowance = allowance + NEW.allowance, bonus = bonus + NEW.bonus
   WHERE id = NEW.run_id;
END;

-- Versions stay as history; each applies to everyone when it is published.
ALTER TABLE policies DROP COLUMN rule;
DELETE FROM policy_draft;
INSERT INTO policies (version, note, published_at, body) VALUES (2, '积分：$1 = 1,000 积分，倍率按模型；每 30 天恢复', '2026-12-04T00:00:00.000Z', '{
  "cycleDays": 30,
  "plans": {
    "free": { "allowance": 200, "dailyRuns": 20, "tasks": 1, "byok": false, "features": ["ask", "brief"] },
    "trial": { "allowance": 2000, "dailyRuns": 60, "tasks": 10, "byok": true, "features": ["ask", "brief", "weekly", "watch", "task_ask"] },
    "pro": { "allowance": 2000, "dailyRuns": 60, "tasks": 10, "byok": true, "features": ["ask", "brief", "weekly", "watch", "task_ask"] },
    "lifetime": { "allowance": 2000, "dailyRuns": 60, "tasks": 10, "byok": true, "features": ["ask", "brief", "weekly", "watch", "task_ask"] }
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
  "pack": 1000,
  "runMax": 60,
  "callsMax": 6
}');
