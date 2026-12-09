-- Apple can notify us before redemption, after finish, or out of order. Keep only the
-- latest refund state for the affected transaction, including a refund reversal.
CREATE TABLE storekit_refunds (
  environment TEXT NOT NULL,
  transaction_id TEXT NOT NULL,
  account_id TEXT NOT NULL,
  event_ms INTEGER NOT NULL,
  revoked_at TEXT,
  refund_milli INTEGER NOT NULL CHECK (refund_milli BETWEEN 0 AND 100000),
  PRIMARY KEY (environment, transaction_id)
);

ALTER TABLE packs ADD COLUMN refund_milli INTEGER CHECK (refund_milli BETWEEN 0 AND 100000);
ALTER TABLE packs ADD COLUMN retained_points REAL GENERATED ALWAYS AS
  (round(points * (100000 - coalesce(refund_milli, CASE WHEN revoked_at IS NULL THEN 0 ELSE 100000 END)) / 100000.0, 2)) VIRTUAL;

DROP TRIGGER pack_credited;
DROP TRIGGER pack_revoked;
CREATE TRIGGER pack_credited AFTER INSERT ON packs WHEN NEW.retained_points > 0
BEGIN
  INSERT INTO adjust (wallet_id, kind, bonus, note, at)
  VALUES (NEW.wallet_id, 'pack', -NEW.retained_points, NEW.transaction_id, NEW.redeemed_at);
END;
CREATE TRIGGER pack_refund_changed AFTER UPDATE OF revoked_at, refund_milli ON packs
WHEN OLD.retained_points <> NEW.retained_points
BEGIN
  INSERT INTO adjust (wallet_id, kind, bonus, note, at)
  VALUES (NEW.wallet_id, CASE WHEN OLD.retained_points > NEW.retained_points THEN 'pack_revoked' ELSE 'pack' END,
          OLD.retained_points - NEW.retained_points, NEW.transaction_id, coalesce(NEW.revoked_at, strftime('%Y-%m-%dT%H:%M:%fZ', 'now')));
END;

DROP INDEX packs_environment;
CREATE INDEX packs_environment ON packs (environment, redeemed_at, retained_points) WHERE retained_points > 0;
