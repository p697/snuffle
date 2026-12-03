-- 0003 left the cycles opened before it on the old terms: 7 days long, and a dollar of cost was 10,000 points (one
-- account had asked once, minutes before the deploy). Reprice their calls at today's (cost × 1,000 × the model's
-- multiplier, searches × search_multiplier), which the calls_rebooked trigger carries into the cycle and the run, and
-- give each such cycle, if it is its wallet's latest, the current length and allowance. A one-off: builds that charged
-- on the old terms are refused since 0003.

UPDATE calls SET
  points = round(cost_usd * 1000 * CASE kind
    WHEN 'model' THEN coalesce((SELECT multiplier FROM models WHERE id = calls.model), 1.5)
    ELSE (SELECT value FROM valves WHERE key = 'search_multiplier') END, 2),
  allowance = round(cost_usd * 1000 * CASE kind
    WHEN 'model' THEN coalesce((SELECT multiplier FROM models WHERE id = calls.model), 1.5)
    ELSE (SELECT value FROM valves WHERE key = 'search_multiplier') END, 2)
 WHERE bonus = 0
   AND period_id IN (SELECT id FROM periods WHERE end_ms - start_ms = 7 * 86400000);

UPDATE periods SET
  end_ms = start_ms + (SELECT json_extract(body, '$.cycleDays') FROM policies ORDER BY version DESC LIMIT 1) * 86400000,
  limit_points = coalesce(
    (SELECT allowance_override FROM accounts WHERE wallet_id = periods.wallet_id AND allowance_override IS NOT NULL LIMIT 1),
    (SELECT json_extract(body, '$.plans.' || periods.plan || '.allowance') FROM policies ORDER BY version DESC LIMIT 1),
    limit_points)
 WHERE end_ms - start_ms = 7 * 86400000
   AND NOT EXISTS (SELECT 1 FROM periods later WHERE later.wallet_id = periods.wallet_id AND later.start_ms > periods.start_ms);
