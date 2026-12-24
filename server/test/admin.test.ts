// The admin Worker against the local D1: signing in, the pages, settings, publishing rules, account actions and the
// cron's retention and alerts. Runs are made through the real Store, so the rows are the ones the ask Worker writes.
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { alert, purge } from "../admin/cron.ts";
import { type AdminEnv, handle } from "../admin/index.ts";
import type { PlanName } from "../src/policy.ts";
import { type Finish, type SearchRecord, Store } from "../src/store.ts";
import { BASE_VERSION, publishRules, resetDb } from "./fixtures.ts";

const ORIGIN = "https://admin.snuffle.ai";
const NOW = new Date("2026-12-03T12:00:00.000Z");
const ALICE = "705000000000001";
const BOB = "705000000000002";
const INSTALL = "00000000-0000-4000-8000-00000000000a";
const store = new Store(env.DB);

interface Sent {
  to: unknown;
  subject: string;
  text: string;
}

function admin(options: { failMail?: boolean } = {}) {
  const sent: Sent[] = [];
  const adminEnv: AdminEnv = {
    DB: env.DB,
    EMAIL: {
      send: async (message: any) => {
        if (options.failMail) throw new Error("E_SENDER_DOMAIN_NOT_AVAILABLE");
        sent.push({ to: message.to, subject: message.subject, text: message.text });
        return { messageId: "m" };
      },
    } as unknown as SendEmail,
    ADMIN_ORIGIN: ORIGIN,
    ADMIN_EMAIL: "owner@example.com",
    ADMIN_SESSION_KEY: "k".repeat(40),
  };
  return { env: adminEnv, sent };
}

function request(path: string, init: { method?: string; form?: Record<string, string>; cookie?: string; origin?: string | null } = {}) {
  const headers = new Headers();
  if (init.cookie) headers.set("cookie", init.cookie);
  if (init.origin !== null && (init.method ?? "GET") === "POST") headers.set("origin", init.origin ?? ORIGIN);
  const body = init.form ? new URLSearchParams(init.form) : undefined;
  if (body) headers.set("content-type", "application/x-www-form-urlencoded");
  return new Request(`${ORIGIN}${path}`, { method: init.method ?? "GET", headers, body });
}

const token = (mail: Sent) => new URL(mail.text.match(/https:\S+/)![0]).searchParams.get("t")!;

async function signIn(a: ReturnType<typeof admin>, now = NOW) {
  await handle(request("/login", { method: "POST" }), a.env, now);
  const response = await handle(request("/login/confirm", { method: "POST", form: { t: token(a.sent.at(-1)!) } }), a.env, now);
  return response.headers.get("set-cookie")!.split(";")[0];
}

/** Signed in: GET a page's text, or POST a form and get where it sent the browser. */
async function owner() {
  const a = admin();
  const cookie = await signIn(a);
  return {
    ...a,
    get: async (path: string) => {
      const response = await handle(request(path, { cookie }), a.env, NOW);
      return { status: response.status, body: await response.text(), headers: response.headers };
    },
    post: async (path: string, form: Record<string, string> = {}, now = NOW) => {
      const response = await handle(request(path, { method: "POST", cookie, form }), a.env, now);
      return decodeURIComponent(response.headers.get("location") ?? String(response.status)).replaceAll("+", " ");
    },
  };
}

const minutes = (n: number) => new Date(NOW.getTime() + n * 60_000);
const daysAgo = (n: number) => new Date(NOW.getTime() - n * 86_400_000);
const midnight = (at: Date) => new Date(`${at.toISOString().slice(0, 10)}T00:00:00.000Z`);

function wallet(account: string, plan: PlanName = "free", at = NOW, environment = "Production") {
  return store.open({ environment, accountId: account, plan, now: at, dayStart: midnight(at), cycleMs: 30 * 86_400_000, limit: plan === "free" ? 200 : 2000 });
}

let counter = 0;

/** A run of one model call (and its searches) that ends `status`; returns its id. */
async function run(account: string, options: {
  environment?: string;
  plan?: PlanName;
  at?: Date;
  points?: number;
  costUsd?: number;
  status?: Finish;
  error?: string;
  searches?: SearchRecord[];
  conversationId?: string;
} = {}) {
  const at = options.at ?? NOW;
  const plan = options.plan ?? "free";
  const state = await wallet(account, plan, at, options.environment);
  const claimed = await store.claimCall({
    runId: `20000000-0000-4000-8000-${String(++counter).padStart(12, "0")}`,
    accountId: account,
    installId: INSTALL,
    wallet: state,
    limit: null,
    version: BASE_VERSION,
    plan,
    feature: "ask",
    route: { key: "*/ask", arm: "default", model: "gpt-6.1-terra", effort: "low", searches: options.searches?.length ?? 2 },
    conversationId: options.conversationId ?? null,
    build: 400,
    now: at,
    callsMax: 6,
    dailyRuns: 60,
    poolUsd: 20,
  });
  if (typeof claimed === "string") throw new Error(claimed);
  for (const search of options.searches ?? []) {
    const claim = await store.claimSearch(claimed.run.id, account, at);
    if (typeof claim === "string") throw new Error(claim);
    await store.finishSearch(claim, claimed.run.id, search);
  }
  const status = options.status ?? "answered";
  await store.recordCall(claimed.run, {
    call: claimed.call,
    startedAt: at,
    ms: 4000,
    firstByteMs: 500,
    outcome: status,
    tools: ["events"],
    tokens: { input: 1000, cached: 500, written: 0, output: 200, reasoning: 100 },
    estimated: false,
    costUsd: options.costUsd ?? 0.002,
    points: options.points ?? 20,
    error: options.error ?? null,
  }, at, { status, error: options.error ?? null });
  return claimed.run.id;
}

const search = (overrides: Partial<SearchRecord> = {}): SearchRecord => ({
  provider: "parallel", fallback: false, outcome: "ok", results: 5, ms: 800, costUsd: 0.001, points: 1, error: null, ...overrides,
});

async function addFeedback(note: string | null, createdAt: Date, transcript: unknown = { question: "Q", model: "official", steps: [], answer: { answer: "A" } }) {
  await env.DB.prepare("INSERT INTO feedback (account_id, run_id, note, transcript, created_at) VALUES (?1, 'r1', ?2, ?3, ?4)")
    .bind(ALICE, note, JSON.stringify(transcript), createdAt.toISOString()).run();
}

const first = <T>(sql: string, ...params: unknown[]) => env.DB.prepare(sql).bind(...params).first<T>();
const all = async (sql: string, ...params: unknown[]) => (await env.DB.prepare(sql).bind(...params).all()).results;

beforeEach(resetDb);

describe("signing in", () => {
  it("emails a single-use link to the owner and keeps the session in a signed cookie", async () => {
    const a = admin();
    expect((await handle(request("/"), a.env, NOW)).headers.get("location")).toBe("/login");

    const asked = await handle(request("/login", { method: "POST" }), a.env, NOW);
    expect(asked.headers.get("location")).toBe("/login?sent=1");
    expect(a.sent).toHaveLength(1);
    expect(a.sent[0].to).toBe("owner@example.com");
    const t = token(a.sent[0]);
    const stored = await env.DB.prepare("SELECT id FROM admin_links").all<{ id: string }>();
    expect(stored.results.map((row) => row.id)).not.toContain(t);

    // Opening the link only shows a button: a mail scanner cannot spend it.
    expect((await handle(request(`/login/confirm?t=${t}`), a.env, NOW)).status).toBe(200);
    const confirmed = await handle(request("/login/confirm", { method: "POST", form: { t } }), a.env, NOW);
    expect(confirmed.headers.get("location")).toBe("/");
    const cookie = confirmed.headers.get("set-cookie")!;
    expect(cookie).toMatch(/^__Host-snuffle-admin=\d{13}\.[\w-]{43}; Path=\/; Max-Age=1209600; HttpOnly; Secure; SameSite=Strict$/);
    const session = cookie.split(";")[0];
    expect((await handle(request("/", { cookie: session }), a.env, NOW)).status).toBe(200);

    expect((await handle(request("/login/confirm", { method: "POST", form: { t } }), a.env, NOW)).status).toBe(403);
    const forged = session.replace(/\d{13}/, String(NOW.getTime() + 30 * 86_400_000));
    expect((await handle(request("/", { cookie: forged }), a.env, NOW)).headers.get("location")).toBe("/login");
    expect((await handle(request("/", { cookie: session }), a.env, minutes(15 * 24 * 60))).headers.get("location")).toBe("/login");
    const otherKey = { ...a.env, ADMIN_SESSION_KEY: "x".repeat(40) };
    expect((await handle(request("/", { cookie: session }), otherKey, NOW)).headers.get("location")).toBe("/login");
  });

  it("expires links after 15 minutes and caps how often they are sent", async () => {
    const a = admin();
    await handle(request("/login", { method: "POST" }), a.env, NOW);
    const late = await handle(request("/login/confirm", { method: "POST", form: { t: token(a.sent[0]) } }), a.env, minutes(16));
    expect(late.status).toBe(403);

    await handle(request("/login", { method: "POST" }), a.env, minutes(20));
    await handle(request("/login", { method: "POST" }), a.env, minutes(21));
    await handle(request("/login", { method: "POST" }), a.env, minutes(22));
    expect((await handle(request("/login", { method: "POST" }), a.env, minutes(23))).status).toBe(429);
    expect(a.sent).toHaveLength(4);
    expect((await handle(request("/login", { method: "POST" }), a.env, minutes(40))).status).toBe(303);
  });

  it("refuses posts from other origins and without a session", async () => {
    const a = admin();
    expect((await handle(request("/login", { method: "POST", origin: "https://evil.example" }), a.env, NOW)).status).toBe(403);
    expect((await handle(request("/login", { method: "POST", origin: null }), a.env, NOW)).status).toBe(403);
    expect(a.sent).toHaveLength(0);
    const form = { key: "pool_free_usd", value: "99" };
    expect((await handle(request("/config", { method: "POST", form }), a.env, NOW)).status).toBe(403);
    const cookie = await signIn(a);
    const crossSite = await handle(request("/config", { method: "POST", cookie, origin: "https://evil.example", form }), a.env, NOW);
    expect(crossSite.status).toBe(403);
    expect((await first<{ value: number }>("SELECT value FROM valves WHERE key = 'pool_free_usd'"))!.value).toBe(5);
  });

  it("cannot sign anyone in without the secrets", async () => {
    const a = admin();
    const missing = { ...a.env, ADMIN_SESSION_KEY: "short" };
    expect((await handle(request("/login", { method: "POST" }), missing, NOW)).status).toBe(503);
    expect(a.sent).toHaveLength(0);
  });
});

describe("pages", () => {
  it("compares adjacent UTC periods and keeps the environment when switching ranges", async () => {
    const o = await owner();
    await run(ALICE, { at: daysAgo(30), costUsd: 1 });
    await run(ALICE, { at: daysAgo(7), costUsd: 2 });
    await run(ALICE, { at: daysAgo(6), costUsd: 3 });
    await run(BOB, { environment: "Sandbox", costUsd: 4 });
    for (const [query, days, total, previous] of [
      ["days=7", 7, "3.00", "2.00"], ["days=999", 30, "5.00", "1.00"], ["days=90", 90, "6.00", "0.00"],
    ] as const) {
      const { body } = await o.get(`/?${query}`);
      expect(body).toContain(`AI 运行成本<b>$${total}</b>`);
      expect(body).toContain(`上期 $${previous}`);
      expect(body).toContain(`近 ${days} 天功能用量`);
      expect(body.match(/aria-label="[^"]+ · 每日 AI 运行成本/g)).toHaveLength(days);
    }
    const { body } = await o.get("/?env=Sandbox&days=7");
    expect(body).toContain("AI 运行成本<b>$4.00</b>");
    expect(body).toContain('?env=Sandbox&amp;days=90');
    expect(body).toContain('?env=Production&amp;days=7');
  });

  it("defaults to production and keeps sandbox purchases, usage and local accounts separate", async () => {
    const o = await owner();
    const testRun = await run(ALICE, { plan: "lifetime", environment: "Sandbox" });
    await run(BOB);
    await wallet("install:local", "free", NOW, "Xcode");
    await wallet("legacy", "free", NOW, "Unknown");
    await env.DB.prepare(`INSERT INTO purchases (original_transaction_id, product_id, environment, purchase_date, account_id)
      VALUES ('1', 'ai.snuffle.pro.lifetime', 'Sandbox', ?1, ?2)`).bind(NOW.toISOString(), ALICE).run();
    const production = (await o.get("/")).body;
    expect(production).not.toContain("lifetime");
    expect(production).toContain("今日付费池 · 全部环境");
    const sandbox = (await o.get("/?env=Sandbox")).body;
    expect(sandbox).toContain("ai.snuffle.pro.lifetime");
    expect(sandbox).toContain("/runs?env=Sandbox&amp;plan=lifetime");
    expect(sandbox).toContain("/accounts?env=Sandbox");
    expect((await o.get("/accounts?env=invalid")).body).not.toContain(ALICE);
    expect((await o.get("/accounts")).body).toContain(BOB);
    expect((await o.get("/accounts?env=Sandbox&plan=lifetime")).body).toContain(ALICE);
    expect((await o.get("/accounts?env=Xcode")).body).toContain("install:local");
    expect((await o.get("/accounts?env=Unknown")).body).toContain("legacy");
    expect((await o.get("/accounts?env=all")).body).toContain(ALICE);
    await wallet(ALICE, "lifetime");
    expect((await o.get("/accounts")).body).toContain(ALICE);
    expect((await o.get("/runs")).body).not.toContain(testRun);
    expect((await o.get("/runs?env=Sandbox")).body).toContain(testRun);
  });

  it("renders every page and escapes what people sent", async () => {
    const o = await owner();
    const answered = await run(ALICE, { searches: [search({ provider: "brave", fallback: true, error: "parallel_402" })], conversationId: "c0000000-0000-4000-8000-000000000001" });
    await run(ALICE, { at: minutes(1), conversationId: "c0000000-0000-4000-8000-000000000001" });
    await run(BOB, { plan: "pro", status: "failed", error: "openai_500" });
    await store.rate(answered, ALICE, 1);
    await addFeedback("<script>alert(1)</script>", NOW, {
      question: "<img src=x onerror=alert(2)>",
      context: "{\"projects\":[]}",
      attached: "<attached>\n[{\"what\":\"dashboard_chart\",\"title\":\"</pre><script>alert(3)</script>\"}]\n</attached>",
      model: "official",
      steps: [{ name: "events", arguments: { "</pre><b>": 1 }, output: "<iframe>" }],
      answer: { answer: "</pre><script>", cards: [], followUps: ["<a href=javascript:1>"], choices: [{ label: "<img src=y>" }], links: [] },
    });
    const { id } = (await first<{ id: number }>("SELECT id FROM feedback"))!;

    const paths = ["/", "/rules", "/runs", "/runs?status=failed&day=2026-12-03&feature=ask", `/runs/${answered}`, "/accounts",
      "/accounts?filter=spent&plan=pro&q=7050", `/accounts/${ALICE}`, "/feedback", `/feedback/${id}`, "/config", "/models", "/models?route=*/ask&arm=default"];
    for (const path of paths) {
      const response = await o.get(path);
      expect(response.status, path).toBe(200);
      expect(response.headers.get("content-security-policy")).toContain("default-src 'none'");
      expect(response.headers.get("referrer-policy")).toBe("same-origin");
      expect(response.body, path).not.toMatch(/<script|<img|<iframe|<a href=javascript/i);
    }
    expect((await o.get(`/feedback/${id}`)).body).toContain("&lt;script&gt;alert(1)&lt;/script&gt;");
    expect((await o.get(`/feedback/${id}`)).body).toContain("用户附上的图表和数字");
    expect((await o.get(`/feedback/${id}`)).body).toContain("&lt;script&gt;alert(3)&lt;/script&gt;");
    const detail = (await o.get(`/runs/${answered}`)).body;
    expect(detail).toContain("parallel_402");
    expect(detail).toContain("同一段对话");
    const runs = (await o.get("/runs")).body;
    expect(runs).toContain("*/ask");
    expect(runs).toContain("👍");
    expect((await o.get("/runs/nope")).status).toBe(404);
    expect((await o.get("/accounts/nope")).status).toBe(404);

    expect(await o.post(`/feedback/${id}/delete`)).toBe("/feedback");
    expect((await first<{ n: number }>("SELECT count(*) AS n FROM feedback"))!.n).toBe(0);
  });
});

describe("settings", () => {
  it("saves valid valves, logs each change and refuses the rest", async () => {
    const o = await owner();
    expect(await o.post("/config", { key: "pool_free_usd", value: "7.5" })).toBe("/config?saved=pool_free_usd");
    expect(await o.post("/config", { key: "min_build", value: "2.5" })).toContain("error=");
    expect(await o.post("/config", { key: "pool_paid_usd", value: "-1" })).toContain("error=");
    expect(await o.post("/config", { key: "search_provider", value: "google" })).toContain("error=");
    expect(await o.post("/config", { key: "missing", value: "1" })).toContain("error=");
    expect(await o.post("/config", { key: "paused", value: "Bad!" })).toContain("error=");
    expect(await o.post("/config", { key: "search_provider", value: "brave" })).toBe("/config?saved=search_provider");
    expect(await o.post("/config", { key: "paused", value: " brief, ask " })).toBe("/config?saved=paused");
    // The paywall promises Pro 10 times the free allowance; the rules cannot promise 20.
    expect(await o.post("/config", { key: "promised_multiple", value: "20" })).toContain("不到免费版的 20 倍");
    expect(await o.post("/config", { key: "promised_multiple", value: "10" })).toBe("/config?saved=promised_multiple");

    const changes = await all("SELECT kind, key, old_value, new_value FROM admin_changes ORDER BY id");
    expect(changes).toEqual([
      { kind: "valve", key: "pool_free_usd", old_value: 5, new_value: 7.5 },
      { kind: "valve", key: "search_provider", old_value: "parallel", new_value: "brave" },
      { kind: "valve", key: "paused", old_value: "", new_value: "brief,ask" },
    ]);
    expect((await store.config()).paused).toBe("brief,ask");
  });

  it("adds models with their AskEval results and keeps the ones the rules route to", async () => {
    const o = await owner();
    const model = { id: "test-model-x", provider: "anthropic", input_usd: "3", cached_usd: "0.3", written_usd: "3.75", output_usd: "15", efforts: "low, high" };
    expect(await o.post("/models", { ...model, provider: "google" })).toContain("error=");
    expect(await o.post("/models", { ...model, input_usd: "abc" })).toContain("error=");
    expect(await o.post("/models", { ...model, eval_score: "82.5", eval_usd: "0.004", eval_ms: "9000" })).toBe("/models?saved=test-model-x");
    expect(await first("SELECT efforts, eval_score, eval_usd, eval_ms, eval_at FROM models WHERE id = 'test-model-x'"))
      .toEqual({ efforts: "low,high", eval_score: 82.5, eval_usd: 0.004, eval_ms: 9000, eval_at: "2026-12-03" });
    // Updating prices keeps the evaluation.
    expect(await o.post("/models", { ...model, output_usd: "16" })).toBe("/models?saved=test-model-x");
    expect((await first<{ eval_score: number }>("SELECT eval_score FROM models WHERE id = 'test-model-x'"))!.eval_score).toBe(82.5);

    // A new model starts at 1.5; its multiplier changes on its own and applies to the next call.
    expect((await store.config()).models.get("test-model-x")?.multiplier).toBe(1.5);
    expect(await o.post("/models/multiplier", { id: "test-model-x", multiplier: "0" })).toContain("error=");
    expect(await o.post("/models/multiplier", { id: "nope", multiplier: "1.2" })).toContain("没有这个模型");
    expect(await o.post("/models/multiplier", { id: "test-model-x", multiplier: "0.5" })).toBe("/models?saved=test-model-x 倍率");
    expect((await store.config()).models.get("test-model-x")?.multiplier).toBe(0.5);
    expect((await o.get("/models")).body).toContain("补贴");
    // Updating prices keeps the multiplier.
    expect(await o.post("/models", { ...model, output_usd: "17" })).toBe("/models?saved=test-model-x");
    expect((await first<{ multiplier: number }>("SELECT multiplier FROM models WHERE id = 'test-model-x'"))!.multiplier).toBe(0.5);

    await publishRules((rules) => {
      rules.routes["pro/ask"] = { model: "test-model-x", effort: "high", searches: 2 };
    });
    expect(await o.post("/models", { ...model, efforts: "low" })).toContain("high");
    expect(await o.post("/models/delete", { id: "test-model-x" })).toContain("error=");
    expect((await o.get("/models")).body).toContain("已配置");

    await publishRules(() => {});
    expect(await o.post("/models/delete", { id: "test-model-x" })).toBe("/models");
    expect((await first<{ n: number }>("SELECT count(*) AS n FROM models WHERE id = 'test-model-x'"))!.n).toBe(0);
    expect((await all("SELECT key, old_value, new_value FROM admin_changes WHERE kind = 'model' AND key LIKE '%倍率'")))
      .toEqual([{ key: "test-model-x 倍率", old_value: 1.5, new_value: 0.5 }]);
    expect((await all("SELECT key FROM admin_changes WHERE kind = 'model' ORDER BY id")).length).toBe(5);
  });
});

describe("model assignments", () => {
  const target = { version: String(BASE_VERSION), route: "*/brief", arm: "luna", target: "claude-sonnet-5-5/high" };

  it("upgrades both Sonnet defaults in one audited version and keeps the previous price multiplier", async () => {
    const routes = ["*/ask", "*/task_ask"];
    const version = await publishRules(rules => {
      for (const key of routes) rules.routes[key][0].model = "claude-sonnet-5-5";
    });
    const body = async (v: number) => JSON.parse((await first<{ body: string }>("SELECT body FROM policies WHERE version = ?", v))!.body);
    const previous = await body(version);
    const migration = env.TEST_MIGRATIONS.find(m => m.name === "0008_sonnet_56.sql")!;
    await env.DB.batch([
      env.DB.prepare("DELETE FROM models WHERE id = 'claude-sonnet-5-6'"),
      env.DB.prepare("UPDATE models SET multiplier = 1.2 WHERE id = 'claude-sonnet-5-5'"),
      ...migration.queries.map(q => env.DB.prepare(q)),
    ]);
    expect(await body(version)).toEqual(previous);
    for (const key of routes) previous.routes[key][0].model = "claude-sonnet-5-6";
    expect(await body(version + 1)).toEqual(previous);
    expect(await all("SELECT old_value, new_value FROM admin_changes WHERE kind = 'policy'"))
      .toEqual([{ old_value: version, new_value: version + 1 }]);
    expect(await first("SELECT multiplier FROM models WHERE id = 'claude-sonnet-5-6'")).toEqual({ multiplier: 1.2 });
    expect((await (await owner()).get("/models")).body).toContain("Claude Sonnet 5.6");
  });

  it("publishes exactly the selected model and effort once, preserving the other arms and all quotas", async () => {
    const o = await owner();
    const current = async () => JSON.parse((await first<{ body: string }>("SELECT body FROM policies ORDER BY version DESC LIMIT 1"))!.body);
    const expected = await current();
    Object.assign(expected.routes["*/brief"][1], { model: "claude-sonnet-5-5", effort: "high" });
    const results = await Promise.all([o.post("/models/switch", target), o.post("/models/switch", target)]);
    expect(results.filter(r => r.includes("saved="))).toHaveLength(1);
    expect(await current()).toEqual(expected);
    expect(await all("SELECT key FROM admin_changes WHERE kind = 'policy'")).toEqual([{ key: `v${BASE_VERSION + 1}` }]);
  });

  it("keeps drafts and rejects stale, invalid and unchanged selections", async () => {
    const o = await owner();
    for (const patch of [{ version: "0" }, { route: "unknown" }, { arm: "rules" }, { target: "absent/low" },
      { target: "gpt-6-luna/low" }, { target: "gpt-6-luna/low,medium" }, { target: "gpt-6-luna/max" }]) {
      expect(await o.post("/models/switch", { ...target, ...patch })).toContain("error=");
    }
    await o.post("/rules/draft", { body: "unfinished" });
    expect((await o.get("/models?route=*/brief&arm=luna")).body).not.toContain('action="/models/switch"');
    expect(await o.post("/models/switch", target)).toContain("error=");
    expect(await first("SELECT body FROM policy_draft")).toEqual({ body: "unfinished" });
    expect(await all("SELECT key FROM admin_changes WHERE kind = 'policy'")).toHaveLength(0);
  });

  it("reports only model calls in the seven UTC days, across environments and historical models", async () => {
    const o = await owner();
    await run(ALICE, { at: daysAgo(7), costUsd: 1 });
    await run(ALICE, { costUsd: 0.1234, searches: [search({ costUsd: 0.5 })] });
    await run(BOB, { environment: "Sandbox", costUsd: 0.04, status: "failed" });
    await publishRules(rules => {
      for (const key of ["*/ask", "*/task_ask"]) rules.routes[key][0].model = "claude-sonnet-5-5";
      rules.routes["pro/ask"] = { model: "gpt-6-luna", effort: "low", searches: 0 };
    });
    const body = (await o.get("/models")).body;
    expect(body).toContain("$0.1634");
    expect(body).toContain("$0.0817");
    expect(body).toContain("历史用量");
    expect(body).toContain("免费、试用、买断");
    expect(body).toContain("50% 账户");
    expect(body).toContain("仅用规则");
  });
});

describe("rules", () => {
  const draft = async (o: Awaited<ReturnType<typeof owner>>, edit: (rules: any) => void) => {
    const rules = JSON.parse((await first<{ body: string }>("SELECT body FROM policies ORDER BY version DESC LIMIT 1"))!.body);
    edit(rules);
    return o.post("/rules/draft", { body: JSON.stringify(rules, null, 2) });
  };
  const version = async () => (await first<{ v: number }>("SELECT max(version) AS v FROM policies"))!.v;

  it("shows a draft's problems and offers no publish until it is right", async () => {
    const o = await owner();
    expect(await o.post("/rules/draft", { body: "{ nope" })).toBe("/rules?saved=草稿已保存");
    let page = (await o.get("/rules")).body;
    expect(page).toContain("不是合法的 JSON");
    expect(page).not.toContain('action="/rules/publish"');
    // Kept as typed, so nothing is lost.
    expect(page).toContain("{ nope");

    await draft(o, (rules) => {
      rules.plans.free.allowance = 300;
      rules.routes["*/ask"][0].model = "no-such-model";
    });
    page = (await o.get("/rules")).body;
    expect(page).toContain("不到免费版的 10 倍");
    expect(page).toContain("不在模型目录里");
    expect(await o.post("/rules/publish", { based_on: String(BASE_VERSION) })).toContain("草稿有问题");

    expect(await o.post("/rules/discard")).toBe("/rules");
    expect(await first("SELECT * FROM policy_draft")).toBeNull();
    expect(await o.post("/rules/publish", { based_on: String(BASE_VERSION) })).toContain("没有草稿");
  });

  it("prices the last week of real runs at today's multipliers, and what a cycle buys under the draft", async () => {
    const o = await owner();
    await run(ALICE, { costUsd: 0.002 });
    await run(BOB, { costUsd: 0.004, searches: [search()] });
    await draft(o, (rules) => {
      rules.plans.free.allowance = 100;
      rules.plans.pro.allowance = 1000;
    });
    let page = (await o.get("/rules")).body;
    // (0.006 × 1,000 × 1.5 + one search of $0.001 × 1,000 × 1) ÷ 2 runs.
    expect(page).toContain("5.0");
    // free asks: 200 ÷ 5 = 40 a cycle, then 100 ÷ 5 = 20.
    expect(page).toMatch(/≈ 40 → <b>≈ 20<\/b>/);
    expect(page).toContain("free 每期积分 200 → 100");
    expect(page).toContain("给得少的部分");
    // A multiplier is not in the rules: it reprices at once.
    await env.DB.prepare("UPDATE models SET multiplier = 0.5 WHERE id = 'gpt-6.1-terra'").run();
    page = (await o.get("/rules")).body;
    // (0.006 × 1,000 × 0.5 + 1) ÷ 2 = 2: 200 ÷ 2 = 100 a cycle.
    expect(page).toMatch(/≈ 100 → <b>≈ 50<\/b>/);
  });

  it("publishes to every open cycle at once, giving more or less", async () => {
    const o = await owner();
    await run(ALICE, { plan: "pro" });
    await run(BOB);
    await draft(o, (rules) => {
      rules.plans.pro.allowance = 3000;
      rules.plans.free.allowance = 100;
      rules.plans.trial.allowance = 1000;
      rules.plans.lifetime.allowance = 1000;
    });
    expect((await o.get("/rules")).body).toContain("pro 每期积分 2000 → 3000");
    expect(await o.post("/rules/publish", { based_on: String(BASE_VERSION - 1) })).toContain(`规则刚变成 v${BASE_VERSION}`);
    expect(await o.post("/rules/publish", { based_on: String(BASE_VERSION), note: "调额度" })).toBe("/rules?saved=已发布");

    expect(await version()).toBe(BASE_VERSION + 1);
    expect(await first(`SELECT note FROM policies WHERE version = ${BASE_VERSION + 1}`)).toEqual({ note: "调额度" });
    expect(await all("SELECT wallet_id, limit_points FROM periods ORDER BY wallet_id")).toEqual([
      { wallet_id: ALICE, limit_points: 3000 },
      { wallet_id: BOB, limit_points: 100 },
    ]);
    expect(await first("SELECT * FROM policy_draft")).toBeNull();
    expect(await first("SELECT kind, key, old_value, new_value, note FROM admin_changes"))
      .toEqual({ kind: "policy", key: `v${BASE_VERSION + 1}`, old_value: BASE_VERSION, new_value: BASE_VERSION + 1, note: "调额度" });
    // The ask Worker reads the new version. (Read from the table: this isolate's Store may have cached another test's.)
    expect(JSON.parse((await first<{ body: string }>(`SELECT body FROM policies WHERE version = ${BASE_VERSION + 1}`))!.body).plans.pro.allowance).toBe(3000);
    // Publishing the same rules again is refused.
    await draft(o, () => {});
    expect(await o.post("/rules/publish", { based_on: String(BASE_VERSION + 1) })).toContain("一样");
  });

  it("moves open cycles to a new length at once, ending the ones already past it", async () => {
    const o = await owner();
    await run(ALICE, { at: daysAgo(10) });
    await run(BOB);
    await draft(o, (rules) => {
      rules.cycleDays = 7;
    });
    expect((await o.get("/rules")).body).toContain("每期天数 30 → 7");
    expect(await o.post("/rules/publish", { based_on: String(BASE_VERSION) })).toBe("/rules?saved=已发布");
    expect(await all("SELECT wallet_id, start_ms, end_ms FROM periods ORDER BY wallet_id")).toEqual([
      { wallet_id: ALICE, start_ms: daysAgo(10).getTime(), end_ms: NOW.getTime() },
      { wallet_id: BOB, start_ms: NOW.getTime(), end_ms: NOW.getTime() + 7 * 86_400_000 },
    ]);
    // Alice's next request opens a fresh 7-day cycle from now.
    const next = await store.open({ environment: "Production", accountId: ALICE, plan: "free", now: minutes(1), dayStart: midnight(NOW), cycleMs: 7 * 86_400_000, limit: 200 });
    expect(next).toMatchObject({ used: 0, endMs: NOW.getTime() + 7 * 86_400_000 });
  });
});

describe("accounts", () => {
  it("grants credits, gives a cycle back, overrides the allowance and blocks, each with a reason", async () => {
    const o = await owner();
    await run(ALICE, { points: 30 });
    const path = `/accounts/${ALICE}`;

    expect(await o.post(`${path}/grant`, { points: "300" })).toContain("要写原因");
    expect(await o.post(`${path}/grant`, { points: "0", note: "补偿" })).toContain("error=");
    expect(await o.post(`${path}/grant`, { points: "300", note: "补偿故障" })).toBe(`${path}?saved=已赠送`);
    expect(await o.post(`${path}/reset`, { note: "测试" })).toBe(`${path}?saved=这一期已重置`);
    expect(await o.post(`${path}/reset`, { note: "测试" })).toContain("这一期还没用过积分");
    let state = await wallet(ALICE);
    expect(state).toMatchObject({ bonus: 300, used: 0 });
    expect(await all("SELECT kind, allowance, bonus, note FROM adjust WHERE kind IN ('grant', 'reset') ORDER BY id")).toEqual([
      { kind: "grant", allowance: 0, bonus: -300, note: "补偿故障" },
      { kind: "reset", allowance: -30, bonus: 0, note: "测试" },
    ]);

    expect(await o.post(`${path}/override`, { allowance: "500", note: "内测" })).toBe(`${path}?saved=每期额度已改`);
    expect(await first("SELECT limit_points FROM periods")).toEqual({ limit_points: 500 });
    expect((await wallet(ALICE)).allowanceOverride).toBe(500);
    expect(await o.post(`${path}/override`, { allowance: "", note: "内测结束" })).toBe(`${path}?saved=每期额度已改`);
    expect(await first("SELECT limit_points FROM periods")).toEqual({ limit_points: 200 });

    expect(await o.post(`${path}/block`, { note: "滥用" })).toBe(`${path}?saved=已封禁`);
    expect((await wallet(ALICE)).blocked).toBe(true);
    expect((await o.get("/accounts?filter=blocked")).body).toContain(ALICE.slice(0, 12));
    expect(await o.post(`${path}/unblock`, { note: "误封" })).toBe(`${path}?saved=已解除封禁`);
    state = await wallet(ALICE);
    expect(state.blocked).toBe(false);

    expect(await all("SELECT old_value, new_value, note FROM admin_changes WHERE kind = 'account' ORDER BY id")).toEqual([
      { old_value: "按规则", new_value: "每期 500", note: "内测" },
      { old_value: "每期 500", new_value: "按规则", note: "内测结束" },
      { old_value: "正常", new_value: "封禁", note: "滥用" },
      { old_value: "封禁", new_value: "正常", note: "误封" },
    ]);
    expect(await o.post(`${path}/delete`, { note: "x" })).toBe("404");
    expect(await o.post("/accounts/nope/grant", { points: "5", note: "x" })).toContain("没有这个账户");
  });
});

describe("cron", () => {
  it("deletes transcripts and call detail after 30 days and runs after 13 months, and finishes idle runs", async () => {
    await addFeedback("old", daysAgo(31));
    await addFeedback("recent", daysAgo(29));
    const month = await run(ALICE, { at: daysAgo(31) });
    await run(BOB, { at: daysAgo(440) });
    const recent = await run(BOB, { at: daysAgo(1) });
    const state = await wallet(ALICE, "free", minutes(-11));
    const idle = await store.claimCall({
      runId: "30000000-0000-4000-8000-000000000001", accountId: ALICE, installId: INSTALL, wallet: state, limit: null, plan: "free",
      feature: "ask", route: { key: "*/ask", arm: "default", model: "gpt-6.1-terra", effort: "low", searches: 2 },
      conversationId: null, build: 400, now: minutes(-11), callsMax: 6, dailyRuns: 60, poolUsd: 20, version: BASE_VERSION,
    });
    if (typeof idle === "string") throw new Error(idle);

    await purge(env.DB, NOW);
    expect(await all("SELECT note FROM feedback")).toEqual([{ note: "recent" }]);
    expect(await all("SELECT run_id FROM calls")).toEqual([{ run_id: recent }]);
    expect(await all("SELECT id, status, error FROM runs ORDER BY created_at")).toEqual([
      { id: month, status: "answered", error: null },
      { id: recent, status: "answered", error: null },
      { id: idle.run.id, status: "stopped", error: "idle" },
    ]);
    // BOB's first cycle ended over 13 months ago; this one stays.
    expect((await first<{ n: number }>("SELECT count(*) AS n FROM periods WHERE wallet_id = ?1", BOB))!.n).toBe(1);
  });

  it("emails each alert once, with codes and counts only", async () => {
    const a = admin();
    await env.DB.prepare("INSERT INTO spend (day, pool, cost_usd) VALUES ('2026-12-03', 'free', 4.2)").run();
    for (let i = 0; i < 4; i++) await run(ALICE, { at: minutes(-5), status: "failed", error: "openai_529" });
    const fallback = search({ provider: "brave", fallback: true, costUsd: 0.005, error: "parallel_402" });
    await run(BOB, { at: minutes(-5), searches: [fallback, fallback, fallback] });
    await addFeedback("secret note", minutes(-1), { question: "private question" });

    await alert(a.env, ORIGIN, NOW);
    expect(a.sent.map((mail) => mail.subject)).toEqual([
      "问问：免费池今天过了上限的 80%",
      "问问：官方模型调用在失败",
      "问问：Parallel 搜索在失败，由 Brave 顶上",
      "问问：1 条新的回答反馈",
    ]);
    expect(a.sent[1].text).toContain("gpt-6.1-terra openai_529 ×4");
    expect(a.sent[2].text).toContain("parallel_402 ×3");
    expect(JSON.stringify(a.sent)).not.toMatch(/705000|secret note|private question/);

    // Nothing new within the hour; then the free pool is full and one more report arrives.
    await alert(a.env, ORIGIN, minutes(10));
    expect(a.sent).toHaveLength(4);
    await env.DB.prepare("UPDATE spend SET cost_usd = 5.2 WHERE pool = 'free'").run();
    await addFeedback(null, minutes(20));
    await alert(a.env, ORIGIN, minutes(30));
    expect(a.sent.map((mail) => mail.subject).slice(4)).toEqual(["问问：免费池今天到上限了"]);
    await alert(a.env, ORIGIN, minutes(61));
    expect(a.sent.map((mail) => mail.subject).slice(5)).toEqual(["问问：1 条新的回答反馈"]);
  });

  it("tries again next time when the email does not go out", async () => {
    await env.DB.prepare("INSERT INTO spend (day, pool, cost_usd) VALUES ('2026-12-03', 'paid', 21)").run();
    await addFeedback("n", minutes(-1));
    await alert(admin({ failMail: true }).env, ORIGIN, NOW);
    expect((await first<{ n: number }>("SELECT count(*) AS n FROM alerts"))!.n).toBe(0);
    const a = admin();
    await alert(a.env, ORIGIN, minutes(10));
    expect(a.sent.map((mail) => mail.subject)).toEqual(["问问：付费池今天到上限了", "问问：1 条新的回答反馈"]);
  });
});
