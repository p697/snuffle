-- Keep 5.5 available for in-flight runs and rollback. Carry over its credit multiplier, not its evaluations.
INSERT INTO models (id, provider, input_usd, cached_usd, written_usd, output_usd, efforts, multiplier)
SELECT 'claude-sonnet-5-6', 'anthropic', 2, 0.1, 2.5, 10, 'low,medium,high', multiplier
FROM models WHERE id = 'claude-sonnet-5-5';

-- Publish both defaults together only while they still use Sonnet 5.5. Leave drafts and experiments alone.
INSERT INTO policies (version, note, published_at, body)
SELECT version + 1, '官方聊天和定时提问升级至 Claude Sonnet 5.6', strftime('%Y-%m-%dT%H:%M:%fZ', 'now'),
       json_set(body, '$.routes."*/ask"[0].model', 'claude-sonnet-5-6',
                      '$.routes."*/task_ask"[0].model', 'claude-sonnet-5-6')
FROM policies
WHERE version = (SELECT max(version) FROM policies)
  AND NOT EXISTS (SELECT 1 FROM policy_draft)
  AND EXISTS (SELECT 1 FROM models WHERE id = 'claude-sonnet-5-6')
  AND json_array_length(body, '$.routes."*/ask"') = 1
  AND json_extract(body, '$.routes."*/ask"[0].name') = 'default'
  AND json_extract(body, '$.routes."*/ask"[0].model') = 'claude-sonnet-5-5'
  AND json_array_length(body, '$.routes."*/task_ask"') = 1
  AND json_extract(body, '$.routes."*/task_ask"[0].name') = 'default'
  AND json_extract(body, '$.routes."*/task_ask"[0].model') = 'claude-sonnet-5-5';

INSERT INTO admin_changes (kind, key, old_value, new_value, note)
SELECT 'policy', 'v' || version, version - 1, version, note FROM policies
WHERE changes() = 1 ORDER BY version DESC LIMIT 1;
