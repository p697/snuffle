-- Old accounts did not retain receiptType. Infer only from unambiguous StoreKit evidence.
ALTER TABLE accounts ADD COLUMN environment TEXT NOT NULL DEFAULT 'Unknown';
ALTER TABLE runs ADD COLUMN environment TEXT NOT NULL DEFAULT 'Unknown';

UPDATE accounts SET environment = evidence.environment
  FROM (SELECT account_id, min(environment) AS environment FROM (
          SELECT account_id, environment FROM purchases
          UNION ALL SELECT account_id, environment FROM packs WHERE environment <> 'test'
        ) GROUP BY account_id HAVING count(DISTINCT environment) = 1) AS evidence
 WHERE accounts.id = evidence.account_id AND evidence.environment IN ('Production', 'Sandbox', 'Xcode');
UPDATE accounts SET environment = 'Xcode' WHERE id GLOB 'install:*';
UPDATE runs SET environment = a.environment FROM accounts a WHERE runs.account_id = a.id;

CREATE INDEX accounts_environment_seen ON accounts (environment, seen_at);
CREATE INDEX runs_environment_day ON runs (environment, day, created_at);
CREATE INDEX purchases_environment ON purchases (environment, product_id, revoked_at, expires_at);
CREATE INDEX packs_environment ON packs (environment, redeemed_at, points) WHERE revoked_at IS NULL;
