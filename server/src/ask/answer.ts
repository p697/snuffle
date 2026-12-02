// The finished answer: the model's JSON checked against PROTOCOL.md's shape and limits, with web search citations
// added to its links.

export interface Card {
  label: string;
  value: number;
  format: "count" | "money" | "percent" | "rating" | "number";
  currency: string | null;
  previous: number | null;
  previousLabel: string | null;
  note: string | null;
  source: "posthog" | "revenuecat" | "app_store" | "google_play" | "web" | "context";
  callId: string | null;
}

export interface Answer {
  answer: string;
  cards: Card[];
  followUps: string[];
  links: { title: string; url: string }[];
}

export interface Citation {
  title: string;
  url: string;
}

export class AnswerError extends Error {}

const FORMATS = new Set(["count", "money", "percent", "rating", "number"]);
const SOURCES = new Set(["posthog", "revenuecat", "app_store", "google_play", "web", "context"]);

const str = (value: unknown): string | null => (typeof value === "string" && value.trim() ? value.trim() : null);
const num = (value: unknown): number | null => (typeof value === "number" && Number.isFinite(value) ? value : null);

/** An http(s) URL without tracking parameters (web search adds utm_source=openai), or null. */
function webUrl(value: unknown): string | null {
  const text = str(value);
  if (!text) return null;
  try {
    const url = new URL(text);
    if (url.protocol !== "https:" && url.protocol !== "http:") return null;
    for (const key of [...url.searchParams.keys()]) if (key.startsWith("utm_")) url.searchParams.delete(key);
    return url.toString();
  } catch {
    return null;
  }
}

// Web search makes models cite inline in Markdown; the app shows plain text and lists the pages under links.
const plain = (text: string) =>
  text
    .replace(/\s*\(\[[^\]]*\]\(https?:\/\/[^)\s]+\)\)/g, "")
    .replace(/\[([^\]]+)\]\(https?:\/\/[^)\s]+\)/g, "$1")
    .replace(/\*\*([^*\n]+)\*\*/g, "$1");

export function parseAnswer(message: string, citations: Citation[] = []): Answer {
  let raw: any;
  try {
    raw = JSON.parse(message);
  } catch {
    throw new AnswerError("answer is not JSON");
  }
  const answer = str(typeof raw?.answer === "string" ? plain(raw.answer) : null);
  if (!answer) throw new AnswerError("answer is empty");

  // Cards that are unusable or beyond six are dropped, and the [n] markers renumbered to match.
  const cards: Card[] = [];
  const renumbered = new Map<number, number>();
  for (const [index, card] of (Array.isArray(raw.cards) ? raw.cards : []).entries()) {
    const label = str(card?.label);
    const value = num(card?.value);
    if (!label || value === null || !FORMATS.has(card.format) || !SOURCES.has(card.source) || cards.length === 6) continue;
    renumbered.set(index + 1, cards.length + 1);
    const currency = str(card.currency);
    cards.push({
      label,
      value,
      // A number with a currency is money, whatever format the model gave it.
      format: currency && (card.format === "count" || card.format === "number") ? "money" : card.format,
      currency,
      previous: num(card.previous),
      previousLabel: str(card.previousLabel),
      note: str(card.note),
      source: card.source,
      callId: card.source === "context" || card.source === "web" ? null : str(card.callId),
    });
  }
  const text = answer.replace(/\[(\d+)\]/g, (_, n: string) => {
    const to = renumbered.get(Number(n));
    return to ? `[${to}]` : "";
  });

  const followUps = (Array.isArray(raw.followUps) ? raw.followUps : []).map(str).filter(Boolean).slice(0, 3) as string[];

  const links: Answer["links"] = [];
  for (const link of [...(Array.isArray(raw.links) ? raw.links : []), ...citations]) {
    const url = webUrl(link?.url);
    if (url && !links.some((known) => known.url === url)) links.push({ title: str(link.title) ?? new URL(url).host, url });
  }
  return { answer: text, cards, followUps, links: links.slice(0, 5) };
}
