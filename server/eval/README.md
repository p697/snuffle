# Ask evaluation

Compares models and reasoning efforts for "ask about my data" before the server picks a default. Each question runs
through the OpenAI Responses API with the same tool schemas the app will expose; the tools answer from frozen
snapshots, so every configuration sees identical numbers.

- `prompt.ts`: the system prompt under test.
- `snapshot-tools.ts`: tool schemas and the snapshot executor (evaluation only; the app runs the real tools on the
  phone).
- `run.ts`: runs questions × configurations, records the answer, tool calls, tokens, cost and latency.

Snapshots and questions hold real product data, so they never enter this public repository. Keep them in a private
folder: one JSON file per project (`id`, `name`, `sources`, and the tables `snapshot-tools.ts` reads), plus a
`questions.json` with `{ "questions": [{ "id", "question", "truth" }] }`.

```bash
OPENAI_API_KEY=$(security find-generic-password -s snuffle-openai-eval-key -w) \
  node --experimental-strip-types server/eval/run.ts \
  --data=<private>/data --questions=<private>/questions.json --out=<private>/results/<run> \
  --configs=gpt-6-luna:low,gpt-6.1-terra:low --concurrency=4
```

`--only=I1,Y2` limits the questions; `--now=` sets the time the prompt reports (defaults to the snapshot time).
Grade `results.json` blind against the `truth` notes: correctness of every number, whether the answer finds the
cause, admits missing data instead of inventing it, and follows the answer format.
