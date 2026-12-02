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

## Results, 2026-12-02

19 questions over three real projects (lookups, "why" questions, missing sources, reviews, one benchmark question
needing web search), graded blind 1–5 against written ground truth. Cost includes $0.01 per hosted web search.

| Configuration | Prompt | Mean score | Wrong numbers / invented | Mean cost | Without web search | Median latency |
| --- | --- | --- | --- | --- | --- | --- |
| gpt-6-luna low | v1 | 3.47 | 1 / 2 | $0.0021 | $0.0005 | 11 s |
| gpt-6-luna medium | v1 / v2 | 3.84 / 3.84 | 0 / 1 → 0 / 0 | $0.0030 | $0.0007 | 11–13 s |
| gpt-6.1-terra low | v1 / v2 | 4.26 / 4.21 | 0 / 0 | $0.0070 | $0.0042 | 14–17 s |
| gpt-6.1-terra medium | v1 / v2 | 4.47 / 4.42 | 0 / 0 | $0.0097 | $0.0063 | 16–21 s |

- terra low is the default candidate: no wrong or invented numbers in 38 graded answers, at about half a cent.
  Luna misses causes and once blamed the wrong app version.
- Weak spots for every model: too short a lookback ("are refunds high?"), stopping before the related metric that
  explains a change, and refusing to pick a winner across projects. The v2 prompt did not move these; tool results
  that carry their own comparisons (vs the previous period, notable days) are the next lever.
- Models still call web search on own-data questions now and then; at $0.01 a call it is most of the bill, so the
  server should run search itself behind a function tool with a per-question cap.
- About 5% of requests from a home connection dropped or hung; the server needs timeouts and one retry.

`--only=I1,Y2` limits the questions; `--now=` sets the time the prompt reports (defaults to the snapshot time).
Grade `results.json` blind against the `truth` notes: correctness of every number, whether the answer finds the
cause, admits missing data instead of inventing it, and follows the answer format.
