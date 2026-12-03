// POST /api/v1/ask/search: the web_search tool, run by the phone through the server so the search keys stay here.
// Parallel answers by default and a failed Parallel search is tried once on Brave; `search_provider` = brave uses
// Brave alone. A search that answers takes credits for what it cost (its provider's price × 1,000 × the
// `search_multiplier` valve); a failed one takes none. Queries and results are never stored.
import { identify, openWallet, settle } from "./account.ts";
import type { Deps } from "./deps.ts";
import { ApiError, json } from "./http.ts";
import { pointsFor } from "./policy.ts";
import { type Caller, parseJson, parseSearch } from "./request.ts";
import { type Config, poolOf, type SearchClaim } from "./store.ts";

export type SearchProvider = "parallel" | "brave";

export interface SearchResult {
  title: string;
  url: string;
  text: string;
}

const MAX_RESULTS = 3;
const MAX_TEXT = 4_000;
const TIMEOUT_MS = 15_000;

export async function handleSearch(caller: Caller, body: Uint8Array, config: Config, deps: Deps): Promise<Response> {
  const request = parseSearch(parseJson(body));
  const preferred: SearchProvider[] = config.search_provider === "brave" ? ["brave"] : ["parallel", "brave"];
  const order = preferred.filter((provider) => deps.providerKeys[provider]);
  if (order.length === 0) throw new ApiError("unavailable", "web search is not available now");
  const asker = await identify(request, caller, deps);
  const now = deps.now();

  let claim: SearchClaim;
  if (request.byok) {
    const wallet = await openWallet(asker, request, config, deps);
    if (wallet.state.blocked) throw new ApiError("blocked", "this account cannot search");
    if (!wallet.policy.plans[asker.plan].byok) throw new ApiError("plan", "web search with your own key needs Pro");
    await settle(wallet, asker, deps);
    const claimed = await deps.store.claimByokSearch({
      accountId: asker.accountId,
      wallet: wallet.state,
      pool: poolOf(asker.plan),
      now,
      daily: config.byok_daily_searches,
      poolUsd: asker.plan === "free" ? config.pool_free_usd : config.pool_paid_usd,
    });
    if (claimed === "busy") throw new ApiError("busy", "no web searches left today");
    if (claimed === "quota") {
      throw new ApiError("quota", "no credits left this cycle", { resetsAt: new Date(wallet.state.endMs).toISOString().replace(/\.\d{3}Z$/, "Z") });
    }
    if (claimed === "pool") throw new ApiError("paused", "web search is paused for today");
    claim = claimed;
  } else {
    const claimed = await deps.store.claimSearch(request.runId!, asker.accountId, now);
    if (claimed === "state") throw new ApiError("state", "the run is not running");
    if (claimed === "busy") throw new ApiError("busy", "no web searches left for this run");
    claim = claimed;
  }

  const started = Date.now();
  let costUsd = 0;
  let found: { provider: SearchProvider; results: SearchResult[] } | null = null;
  const errors: string[] = [];
  for (const provider of order) {
    try {
      const outcome = await SEARCH[provider](request.query, deps.providerKeys[provider]!, deps.fetch);
      // Billed per request that answered, whatever it found.
      costUsd += provider === "parallel" ? config.search_usd_parallel : config.search_usd_brave;
      found = { provider, results: outcome };
      break;
    } catch (error) {
      errors.push(`${provider}_${failure(error)}`);
      deps.log({ event: "search_provider", provider, result: "failed", detail: String(error).slice(0, 200) });
    }
  }
  const results = found?.results ?? [];
  const record = {
    provider: found?.provider ?? order.at(-1)!,
    fallback: found !== null && found.provider !== order[0],
    outcome: !found ? "failed" as const : results.length > 0 ? "ok" as const : "empty" as const,
    results: results.length,
    ms: Date.now() - started,
    costUsd,
    points: pointsFor(costUsd, config.search_multiplier),
    error: errors.join(",") || null,
  };
  await deps.store.finishSearch(claim, request.byok ? null : request.runId, record);
  deps.log({ event: "search", byok: request.byok, ...record });
  if (!found) throw new ApiError("unavailable", "web search failed; try again later");
  return json(200, { results });
}

type Search = (query: string, key: string, fetcher: typeof fetch) => Promise<SearchResult[]>;

const SEARCH: Record<SearchProvider, Search> = {
  async parallel(query, key, fetcher) {
    const data = await post(fetcher, "https://api.parallel.ai/v1/search", { "x-api-key": key }, {
      mode: "fast",
      objective: query,
      search_queries: [query],
      max_chars_total: MAX_RESULTS * MAX_TEXT,
      advanced_settings: { max_results: MAX_RESULTS, excerpt_settings: { max_chars_per_result: MAX_TEXT } },
    });
    const rows: any[] = Array.isArray(data?.results) ? data.results : [];
    return normalize(rows.map((row) => ({ url: row?.url, title: row?.title, text: Array.isArray(row?.excerpts) ? row.excerpts.join("\n") : "" })));
  },
  async brave(query, key, fetcher) {
    const data = await post(fetcher, "https://api.search.brave.com/res/v1/llm/context", { "x-subscription-token": key }, {
      q: query,
      count: 5,
      safesearch: "moderate",
      enable_local: false,
      maximum_number_of_urls: MAX_RESULTS,
      maximum_number_of_tokens: 3_072,
      maximum_number_of_tokens_per_url: 1_024,
    });
    const rows: any[] = Array.isArray(data?.grounding?.generic) ? data.grounding.generic : [];
    return normalize(rows.map((row) => ({ url: row?.url, title: row?.title, text: Array.isArray(row?.snippets) ? row.snippets.join("\n") : "" })));
  },
};

async function post(fetcher: typeof fetch, url: string, auth: Record<string, string>, body: unknown): Promise<any> {
  const response = await fetcher(url, {
    method: "POST",
    headers: { "content-type": "application/json", accept: "application/json", ...auth },
    body: JSON.stringify(body),
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  if (!response.ok) throw new ProviderError(response.status);
  return response.json();
}

class ProviderError extends Error {
  constructor(readonly status: number) {
    super(`HTTP ${status}`);
  }
}

/** A failed provider's code for the ledger: its HTTP status (402 is an empty balance), `timeout` or `error`. */
function failure(error: unknown): string {
  if (error instanceof ProviderError) return String(error.status);
  return error instanceof DOMException && error.name === "TimeoutError" ? "timeout" : "error";
}

/** Up to three public http(s) pages, each once, with their text cut to 4,000 characters. */
export function normalize(rows: { url: unknown; title: unknown; text: unknown }[]): SearchResult[] {
  const results: SearchResult[] = [];
  const seen = new Set<string>();
  for (const row of rows) {
    if (results.length >= MAX_RESULTS) break;
    if (typeof row.url !== "string" || typeof row.text !== "string") continue;
    let url: URL;
    try {
      url = new URL(row.url);
    } catch {
      continue;
    }
    if ((url.protocol !== "https:" && url.protocol !== "http:") || url.username || url.password) continue;
    if (!url.hostname.includes(".") || /^[\d.]+$|^\[/.test(url.hostname)) continue;
    const text = row.text.trim().slice(0, MAX_TEXT);
    if (!text || seen.has(url.href)) continue;
    seen.add(url.href);
    results.push({ title: typeof row.title === "string" ? row.title.trim().slice(0, 300) : url.hostname, url: url.href, text });
  }
  return results;
}
