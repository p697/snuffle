// Toolset 1: the function tools the model may call, run on the phone (PROTOCOL.md "Tools"), and the strict JSON
// shape of the final answer. Strict schemas need every property listed as required, so optional arguments are
// nullable; the server drops nulls before the phone sees the call, which then applies its defaults.

type Schema = Record<string, unknown>;

const nullable = (schema: Schema): Schema => ({
  ...schema,
  type: [schema.type, "null"],
  ...(Array.isArray(schema.enum) ? { enum: [...schema.enum, null] } : {}),
});

const project: Schema = nullable({ type: "string", description: "Project id from the context; null when only one project is in scope." });
const date = (what: string): Schema =>
  nullable({ type: "string", description: `${what}, YYYY-MM-DD, inclusive. Ranges are at most 92 days; to is held at today.` });
const metric: Schema = {
  type: "string",
  enum: ["active_users", "new_users", "pageviews", "event", "revenue", "orders"],
  description: "revenue and orders: the PostHog event that carries revenue (counting.revenue). RevenueCat revenue is the revenue function.",
};
const event: Schema = nullable({ type: "string", description: "PostHog event name, for metric \"event\" only." });
const count: Schema = nullable({
  type: "string",
  enum: ["people", "times"],
  description: "For metric \"event\": distinct people (default) or times.",
});
const breakdowns = ["none", "platform", "app_version", "country"];
const breakdownNote = "A value an event does not carry is \"(none)\".";
const platform: Schema = nullable({
  type: "string",
  description: "Keep one platform as the card names it: ios, android, web, a surface id from counting.platforms or "
    + "counting.watchedAlone, or a value of the project's platform property.",
});

function tool(name: string, description: string, properties: Record<string, Schema>) {
  return {
    type: "function",
    name,
    description,
    strict: true,
    parameters: { type: "object", properties, required: Object.keys(properties), additionalProperties: false },
  };
}

export const TOOLS = [
  tool(
    "events",
    "The project's PostHog events in the last `days` days, most people first (up to 60): name, people, count. "
      + "Use it to find event names for the other functions.",
    { project, days: nullable({ type: "integer", description: "1–30, default 7." }) },
  ),
  tool(
    "metric_daily",
    "A metric per day, optionally one column per breakdown value (top 8 and \"(other)\"). Default: the last 14 days. "
      + "Never add up daily distinct people: use metric_window for a period.",
    {
      project,
      metric,
      event,
      count,
      from: date("First day"),
      to: date("Last day"),
      breakdown: nullable({ type: "string", enum: breakdowns, description: breakdownNote }),
      platform,
    },
  ),
  tool(
    "metric_window",
    "Distinct people (or totals) over a window and the one before it, in total and per breakdown value (top 15). "
      + "today compares with yesterday up to the same time, this_month with the same days of last month, last_month "
      + "with the month before, the others with as many days just before. The way to compare periods and find where "
      + "a change sits.",
    {
      project,
      metric,
      event,
      count,
      window: nullable({
        type: "string",
        enum: [
          "today",
          "yesterday",
          "last_7_days",
          "last_14_days",
          "last_28_days",
          "last_30_days",
          "this_month",
          "last_month",
          "custom",
        ],
        description: "Default last_7_days, or custom when from and to are given.",
      }),
      from: date("For window \"custom\": first day"),
      to: date("For window \"custom\": last day"),
      breakdown: nullable({
        type: "string",
        enum: [...breakdowns, "product"],
        description: `product: for revenue and orders only. ${breakdownNote}`,
      }),
      platform,
    },
  ),
  tool(
    "retention",
    "Weekly cohorts of new people and how many came back in each later week; the current week is partial.",
    { project, weeks: nullable({ type: "integer", description: "4–12, default 8." }) },
  ),
  tool(
    "funnel",
    "People who did the first step in the range and how many then did each later step in order, per week of the "
      + "first step or overall, with conversion. Default: the last 28 days.",
    {
      project,
      steps: { type: "array", items: { type: "string" }, description: "2–4 PostHog event names, in order." },
      from: date("First day"),
      to: date("Last day"),
      windowDays: nullable({ type: "integer", description: "Days allowed from the first step to the last: 1–30, default 7." }),
      by: nullable({ type: "string", enum: ["week", "none"] }),
    },
  ),
  tool(
    "traffic_sources",
    "Web visitors and sessions by the source of each session's first page view (up to 15 rows). PostHog web page "
      + "views only. Default: the last 7 days.",
    {
      project,
      from: date("First day"),
      to: date("Last day"),
      breakdown: { type: "string", enum: ["referring_domain", "utm_source", "country"] },
    },
  ),
  tool(
    "revenue",
    "RevenueCat, in USD: the overview (MRR, active subscriptions and trials now; 28-day revenue, new customers and "
      + "active users) and per UTC day revenue, transactions, new customers, active subscriptions, MRR and refunds. "
      + "Default: the last 28 UTC days.",
    { project, from: date("First UTC day"), to: date("Last UTC day") },
  ),
  tool(
    "reviews",
    "Ratings per store, and the reviews the phone holds: store, stars, date, version, territory, language, title, "
      + "text, whether answered.",
    {
      project,
      store: nullable({ type: "string", enum: ["all", "app_store", "google_play"], description: "Default all." }),
      stars: nullable({ type: "array", items: { type: "integer", enum: [1, 2, 3, 4, 5] } }),
      days: nullable({ type: "integer", description: "1–365, default 30." }),
      limit: nullable({ type: "integer", description: "1–40, default 20." }),
    },
  ),
];

export const TOOL_NAMES = new Set(TOOLS.map((item) => item.name));

const card: Schema = {
  type: "object",
  properties: {
    label: { type: "string" },
    value: { type: "number" },
    format: {
      type: "string",
      enum: ["count", "money", "percent", "rating", "number"],
      description: "count: people, users or events. percent: 12.5 means 12.5%.",
    },
    currency: { type: ["string", "null"], description: "ISO code, only when the data states one." },
    previous: { type: ["number", "null"] },
    previousLabel: { type: ["string", "null"] },
    note: { type: ["string", "null"] },
    source: { type: "string", enum: ["posthog", "revenuecat", "app_store", "google_play", "web", "context"] },
    callId: { type: ["string", "null"], description: "The function call the value came from; null for context and web." },
  },
  required: ["label", "value", "format", "currency", "previous", "previousLabel", "note", "source", "callId"],
  additionalProperties: false,
};

/** Structured Outputs for the final message. `answer` comes first so it can stream as it is written. */
export const ANSWER_FORMAT = {
  type: "json_schema",
  name: "answer",
  strict: true,
  schema: {
    type: "object",
    properties: {
      answer: { type: "string" },
      cards: { type: "array", items: card, description: "Up to 6." },
      followUps: { type: "array", items: { type: "string" }, description: "Up to 3." },
      links: {
        type: "array",
        items: {
          type: "object",
          properties: { title: { type: "string" }, url: { type: "string" } },
          required: ["title", "url"],
          additionalProperties: false,
        },
      },
    },
    required: ["answer", "cards", "followUps", "links"],
    additionalProperties: false,
  },
};
