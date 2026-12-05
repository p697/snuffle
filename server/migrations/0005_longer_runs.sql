-- 问问 can now change PostHog and check its work, which takes more steps than reading: a run may make 16 model calls
-- (was 6) and gather 200 credits (was 60) before its next call has to answer. A new policy version, the rest as it is.

INSERT INTO policies (version, note, published_at, body)
SELECT version + 1, '问问能改 PostHog：每次最多 16 轮、200 积分', '2026-12-05T00:00:00.000Z',
       json_set(body, '$.callsMax', 16, '$.runMax', 200)
  FROM policies ORDER BY version DESC LIMIT 1;
