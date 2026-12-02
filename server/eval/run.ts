// Runs each question through each model configuration with the snapshot tools, and records answers, tool calls,
// tokens, cost and latency. Usage: see README.md.

import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { systemPrompt } from './prompt.ts';
import { loadSnapshots, runTool, toolSchemas } from './snapshot-tools.ts';

type Config = { id: string; model: string; effort: string };
type Question = { id: string; question: string };

// USD per million tokens: uncached input, cached input, output. Web search is per call.
const prices: Record<string, { input: number; cached: number; output: number }> = {
  'gpt-6-luna': { input: 0.1, cached: 0.01, output: 0.5 },
  'gpt-6.1-terra': { input: 1, cached: 0.05, output: 5 },
};
const webSearchUsd = 0.01;
const maxModelCalls = 6;

const args = Object.fromEntries(process.argv.slice(2).map((arg) => arg.replace(/^--/, '').split('=')));
const dataDir = args.data;
const questions: Question[] = JSON.parse(readFileSync(args.questions, 'utf8')).questions;
const outDir = args.out;
const configs: Config[] = (args.configs ?? 'gpt-6-luna:low,gpt-6-luna:medium,gpt-6.1-terra:low,gpt-6.1-terra:medium')
  .split(',')
  .map((spec: string) => {
    const [model, effort] = spec.split(':');
    return { id: `${model}:${effort}`, model, effort };
  });
const only = args.only ? new Set(String(args.only).split(',')) : null;
const concurrency = Number(args.concurrency ?? 4);
const now = new Date(args.now ?? '2026-12-02T08:00:00Z');
const apiKey = process.env.OPENAI_API_KEY;
if (!apiKey || !dataDir || !outDir || !args.questions) {
  throw new Error('Needs OPENAI_API_KEY and --data, --questions, --out.');
}

const snapshots = loadSnapshots(dataDir);
const tools = [...toolSchemas, { type: 'web_search' }];

// One retry: connections to the API occasionally drop or hang for minutes.
async function respond(config: Config, input: unknown[], final: boolean, attempt = 1): Promise<any> {
  try {
    return await respondOnce(config, input, final);
  } catch (thrown) {
    if (attempt >= 2 || !(thrown instanceof TypeError || (thrown as Error).name === 'TimeoutError')) throw thrown;
    return respond(config, input, final, attempt + 1);
  }
}

async function respondOnce(config: Config, input: unknown[], final: boolean) {
  const response = await fetch('https://api.openai.com/v1/responses', {
    method: 'POST',
    signal: AbortSignal.timeout(90_000),
    headers: { 'content-type': 'application/json', authorization: `Bearer ${apiKey}` },
    body: JSON.stringify({
      model: config.model,
      instructions: systemPrompt(now),
      input,
      tools,
      tool_choice: final ? 'none' : 'auto',
      reasoning: { effort: config.effort },
      max_output_tokens: 4000,
      store: false,
      include: ['reasoning.encrypted_content'],
    }),
  });
  const body: any = await response.json();
  if (!response.ok) throw new Error(`${response.status} ${JSON.stringify(body.error ?? body).slice(0, 300)}`);
  return body;
}

async function ask(config: Config, question: Question) {
  const started = Date.now();
  const input: any[] = [{ role: 'user', content: question.question }];
  const usage = { input: 0, cached: 0, output: 0, reasoning: 0 };
  const calls: { name: string; args: unknown; resultChars: number; error?: string }[] = [];
  let webSearches = 0;
  let answer = '';
  let modelCalls = 0;
  let error: string | undefined;
  try {
    while (modelCalls < maxModelCalls) {
      modelCalls += 1;
      const body = await respond(config, input, modelCalls === maxModelCalls);
      usage.input += body.usage?.input_tokens ?? 0;
      usage.cached += body.usage?.input_tokens_details?.cached_tokens ?? 0;
      usage.output += body.usage?.output_tokens ?? 0;
      usage.reasoning += body.usage?.output_tokens_details?.reasoning_tokens ?? 0;
      input.push(...body.output);
      const functionCalls = body.output.filter((item: any) => item.type === 'function_call');
      webSearches += body.output.filter((item: any) => item.type === 'web_search_call').length;
      answer = body.output
        .filter((item: any) => item.type === 'message')
        .flatMap((item: any) => item.content.filter((part: any) => part.type === 'output_text').map((part: any) => part.text))
        .join('\n')
        .trim();
      if (functionCalls.length === 0) break;
      for (const call of functionCalls) {
        let parsed: Record<string, unknown> = {};
        let result: Record<string, unknown>;
        try {
          parsed = JSON.parse(call.arguments || '{}');
          result = runTool(snapshots, call.name, parsed);
        } catch (thrown) {
          result = { error: 'bad_arguments', detail: String(thrown) };
        }
        const output = JSON.stringify(result);
        calls.push({ name: call.name, args: parsed, resultChars: output.length, error: result.error as string | undefined });
        input.push({ type: 'function_call_output', call_id: call.call_id, output });
      }
    }
  } catch (thrown) {
    error = String(thrown);
  }
  const price = prices[config.model];
  const costUsd = price
    ? ((usage.input - usage.cached) * price.input + usage.cached * price.cached + usage.output * price.output) / 1e6
      + webSearches * webSearchUsd
    : null;
  return {
    config: config.id, question: question.id, answer, error, modelCalls, webSearches, calls, usage,
    costUsd: costUsd === null ? null : Number(costUsd.toFixed(5)), latencyMs: Date.now() - started,
  };
}

async function pool<T, R>(items: T[], width: number, work: (item: T) => Promise<R>): Promise<R[]> {
  const results: R[] = new Array(items.length);
  let next = 0;
  await Promise.all(Array.from({ length: width }, async () => {
    while (next < items.length) {
      const index = next++;
      results[index] = await work(items[index]);
    }
  }));
  return results;
}

mkdirSync(outDir, { recursive: true });
const jobs = configs.flatMap((config) => questions.filter((q) => !only || only.has(q.id)).map((question) => ({ config, question })));
const results = await pool(jobs, concurrency, async ({ config, question }) => {
  const result = await ask(config, question);
  console.log(`${result.config} ${result.question} calls=${result.modelCalls} tools=${result.calls.length} `
    + `web=${result.webSearches} $${result.costUsd} ${(result.latencyMs / 1000).toFixed(1)}s${result.error ? ` ERROR ${result.error}` : ''}`);
  return result;
});
writeFileSync(join(outDir, 'results.json'), JSON.stringify(results, null, 2));

for (const config of configs) {
  const mine = results.filter((r) => r.config === config.id);
  const sum = (pick: (r: (typeof mine)[number]) => number) => mine.reduce((total, r) => total + pick(r), 0);
  const latencies = mine.map((r) => r.latencyMs).sort((a, b) => a - b);
  console.log(`${config.id}: ${mine.length} answers, errors ${mine.filter((r) => r.error).length}, `
    + `mean $${(sum((r) => r.costUsd ?? 0) / mine.length).toFixed(4)}, `
    + `median ${(latencies[Math.floor(latencies.length / 2)] / 1000).toFixed(1)}s, `
    + `p90 ${(latencies[Math.floor(latencies.length * 0.9)] / 1000).toFixed(1)}s, `
    + `mean tool calls ${(sum((r) => r.calls.length) / mine.length).toFixed(1)}`);
}
