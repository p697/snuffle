// Toolset 1: the function tools the model may call, run on the phone (PROTOCOL.md "Tools"), and the strict JSON
// shape of the final answer. Strict schemas need every property listed as required, so optional arguments are
// nullable; the server drops nulls before the phone sees the call, which then applies its defaults.

type Schema = Record<string, unknown>;

const nullable = (schema: Schema): Schema => ({
  ...schema,
  type: [schema.type, "null"],
  ...(Array.isArray(schema.enum) ? { enum: [...schema.enum, null] } : {}),
});

const project: Schema = { type: "string", description: "Project id from the context." };
const date = (what: string): Schema => ({ type: "string", description: `${what}, YYYY-MM-DD, inclusive.` });
const metric: Schema = {
  type: "string",
  enum: ["active_users", "new_users", "pageviews", "event", "revenue", "orders"],
  description: "revenue and orders come from the PostHog event that carries revenue (the project's `counting.revenue`).",
};
const event: Schema = nullable({ type: "string", description: "PostHog event name, for metric \"event\" only." });
const count: Schema = nullable({
  type: "string",
  enum: ["people", "times"],
  description: "For metric \"event\": distinct people (default) or times.",
});
const breakdown = ["none", "platform", "app_version", "country"];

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
    "A metric per day (up to 92 days), optionally one column per breakdown value (top 8 and \"other\"). "
      + "Daily distinct people must not be added up across days: use metric_window for a period.",
    {
      project,
      metric,
      event,
      count,
      from: date("First day"),
      to: date("Last day"),
      breakdown: nullable({ type: "string", enum: breakdown }),
    },
  ),
  tool(
    "metric_window",
    "Distinct people (or totals) over a whole window and over the window of the same length just before it, in "
      + "total and per breakdown value (top 15). The way to compare periods and find where a change sits.",
    {
      project,
      metric,
      event,
      count,
      window: {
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
      },
      from: nullable(date("For window \"custom\": first day")),
      to: nullable(date("For window \"custom\": last day")),
      breakdown: nullable({
        type: "string",
        enum: [...breakdown, "product"],
        description: "product: for revenue and orders only.",
      }),
    },
  ),
  tool(
    "retention",
    "Weekly cohorts of new people and how many came back in each later week; unfinished weeks are marked.",
    { project, weeks: nullable({ type: "integer", description: "4–12, default 8." }) },
  ),
  tool("funnel", "People reaching each step in order, per week or overall, with conversion.", {
    project,
    steps: { type: "array", items: { type: "string" }, description: "2–4 PostHog event names, in order." },
    from: date("First day"),
    to: date("Last day"),
    windowDays: nullable({ type: "integer", description: "Days allowed from the first step to the last: 1–30, default 7." }),
    by: nullable({ type: "string", enum: ["week", "none"] }),
  }),
  tool("traffic_sources", "Web visitors by source (up to 15 rows). PostHog web events only.", {
    project,
    from: date("First day"),
    to: date("Last day"),
    breakdown: { type: "string", enum: ["referring_domain", "utm_source", "country"] },
  }),
  tool(
    "revenue",
    "RevenueCat, in USD: the overview (MRR, active subscriptions, trials, 28-day revenue) and per UTC day revenue, "
      + "transactions, new customers, active subscriptions, MRR and refunds where the API has them.",
    { project, from: date("First UTC day"), to: date("Last UTC day") },
  ),
  tool(
    "reviews",
    "Ratings per store, and the reviews the phone holds: store, stars, date, version (Google Play), territory, "
      + "title, text, whether answered.",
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
      description: "percent: 12.5 means 12.5%.",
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
