// What a model call costs, for the daily ceiling and the usage views. A model without a price here is refused
// (503) rather than run unmetered.

/** USD per million tokens: uncached input, cached input, output (reasoning included). */
export const PRICES: Record<string, { input: number; cached: number; output: number }> = {
  "gpt-6.1-terra": { input: 1, cached: 0.05, output: 5 },
  "gpt-6-luna": { input: 0.1, cached: 0.01, output: 0.5 },
};

/** Hosted web search, per call. */
export const WEB_SEARCH_USD = 0.01;

export interface TokenUsage {
  input: number;
  cached: number;
  output: number;
  reasoning: number;
}

export function costUsd(model: string, usage: TokenUsage, webSearches: number): number {
  const price = PRICES[model];
  const tokens = (usage.input - usage.cached) * price.input + usage.cached * price.cached + usage.output * price.output;
  return tokens / 1e6 + webSearches * WEB_SEARCH_USD;
}

/**
 * Usage of a call that ended without reporting it (the app hung up, or the connection failed): input at about
 * three characters a token, and what was streamed plus a reasoning allowance as output. Errs high.
 */
export function estimateUsage(inputChars: number, outputChars: number): TokenUsage {
  return { input: Math.ceil(inputChars / 3), cached: 0, output: Math.ceil(outputChars / 3) + 1_000, reasoning: 0 };
}
