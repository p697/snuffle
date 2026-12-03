// The admin Worker against the local D1: signing in, the pages, settings, publishing rules, account actions and the
// cron's retention and alerts. Runs are made through the real Store, so the rows are the ones the ask Worker writes.
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { alert, purge } from "../admin/cron.ts";
import { type AdminEnv, handle } from "../admin/index.ts";
import type { PlanName } from "../src/policy.ts";
import { type Finish, type SearchRecord, Store } from "../src/store.ts";
import { publishRules, resetDb } from "./fixtures.ts";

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

function wallet(account: string, plan: PlanName = "free", at = NOW) {
  return store.open({ accountId: account, plan, now: at, dayStart: midnight(at), version: 1, limit: plan === "free" ? 150 : 1500 });
}

let counter = 0;

/** A run of one model call (and its searches) that ends `status`; returns its id. */
async function run(account: string, options: {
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
  const state = await wallet(account, plan, at);
  const claimed = await store.claimCall({
    runId: `20000000-0000-4000-8000-${String(++counter).padStart(12, "0")}`,
    accountId: account,
    installId: INSTALL,
    wallet: state,
    limit: null,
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
  provider: "parallel", fallback: false, outcome: "ok", results: 5, ms: 800, costUsd: 0.001, points: 15, error: null, ...overrides,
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
  it("renders every page and escapes what people sent", async () => {
    const o = await owner();
    const answered = await run(ALICE, { searches: [search({ provider: "brave", fallback: true, error: "parallel_402" })], conversationId: "c0000000-0000-4000-8000-000000000001" });
    await run(ALICE, { at: minutes(1), conversationId: "c0000000-0000-4000-8000-000000000001" });
    await run(BOB, { plan: "pro", status: "failed", error: "openai_500" });
    await store.rate(answered, ALICE, 1);
    await addFeedback("<script>alert(1)</script>", NOW, {
      question: "<img src=x onerror=alert(2)>",
      context: "{\"projects\":[]}",
      model: "official",
      steps: [{ name: "events", arguments: { "</pre><b>": 1 }, output: "<iframe>" }],
      answer: { answer: "</pre><script>", cards: [], followUps: ["<a href=javascript:1>"], links: [] },
    });
    const { id } = (await first<{ id: number }>("SELECT id FROM feedback"))!;

    const paths = ["/", "/rules", "/runs", "/runs?status=failed&day=2026-12-03&feature=ask", `/runs/${answered}`, "/accounts",
      "/accounts?filter=spent&plan=pro&q=7050", `/accounts/${ALICE}`, "/feedback", `/feedback/${id}`, "/config"];
    for (const path of paths) {
      const response = await o.get(path);
      expect(response.status, path).toBe(200);
      expect(response.headers.get("content-security-policy")).toContain("default-src 'none'");
      expect(response.headers.get("referrer-policy")).toBe("same-origin");
      expect(response.body, path).not.toMatch(/<script|<img|<iframe|<a href=javascript/i);
    }
    expect((await o.get(`/feedback/${id}`)).body).toContain("&lt;script&gt;alert(1)&lt;/script&gt;");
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
    // The paywall promises 10 free weeks a week; the rules cannot promise 20.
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
    expect(await o.post("/models", { ...model, eval_score: "82.5", eval_usd: "0.004", eval_ms: "9000" })).toBe("/config?saved=test-model-x");
    expect(await first("SELECT efforts, eval_score, eval_usd, eval_ms, eval_at FROM models WHERE id = 'test-model-x'"))
      .toEqual({ efforts: "low,high", eval_score: 82.5, eval_usd: 0.004, eval_ms: 9000, eval_at: "2026-12-03" });
    // Updating prices keeps the evaluation.
    expect(await o.post("/models", { ...model, output_usd: "16" })).toBe("/config?saved=test-model-x");
    expect((await first<{ eval_score: number }>("SELECT eval_score FROM models WHERE id = 'test-model-x'"))!.eval_score).toBe(82.5);

    await publishRules((rules) => {
      rules.routes["pro/ask"] = { model: "test-model-x", effort: "high", searches: 2 };
      rules.prices.models["test-model-x"] = 2;
    });
    expect(await o.post("/models", { ...model, efforts: "low" })).toContain("high");
    expect(await o.post("/models/delete", { id: "test-model-x" })).toContain("error=");
    expect((await o.get("/config")).body).toContain("在用");

    await publishRules(() => {});
    expect(await o.post("/models/delete", { id: "test-model-x" })).toBe("/config");
    expect((await first<{ n: number }>("SELECT count(*) AS n FROM models WHERE id = 'test-model-x'"))!.n).toBe(0);
    expect((await all("SELECT key FROM admin_changes WHERE kind = 'model' ORDER BY id")).map((row) => row.key))
      .toEqual(["test-model-x", "test-model-x", "test-model-x"]);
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
      rules.plans.free.weekly = 200;
      rules.routes["*/ask"][0].model = "no-such-model";
    });
    page = (await o.get("/rules")).body;
    expect(page).toContain("不到免费版的 10 倍");
    expect(page).toContain("不在模型目录里");
    expect(await o.post("/rules/publish", { rule: "next", based_on: "1" })).toContain("草稿有问题");

    expect(await o.post("/rules/discard")).toBe("/rules");
    expect(await first("SELECT * FROM policy_draft")).toBeNull();
    expect(await o.post("/rules/publish", { rule: "next", based_on: "1" })).toContain("没有草稿");
  });

  it("re-prices the last week of real runs under the draft", async () => {
    const o = await owner();
    await run(ALICE, { costUsd: 0.002 });
    await run(BOB, { costUsd: 0.004, searches: [search()] });
    await draft(o, (rules) => {
      rules.prices.models["gpt-6.1-terra"] = 2;
    });
    const page = (await o.get("/rules")).body;
    // (0.006 × 10,000 × multiplier + one search of 15) ÷ 2 runs.
    expect(page).toContain("37.5 → <b>67.5</b>");
    // free asks: 150 ÷ 37.5 = 4 a week, then 150 ÷ 67.5 = 2.
    expect(page).toMatch(/≈ 4 → <b>≈ 2<\/b>/);
    expect(page).toContain("模型 gpt-6.1-terra 倍率 1 → 2");
  });

  it("publishes what takes nothing away to every open week at once", async () => {
    const o = await owner();
    await run(ALICE, { plan: "pro" });
    await run(BOB);
    await draft(o, (rules) => {
      rules.plans.pro.weekly = 2000;
    });
    expect((await o.get("/rules")).body).toContain("pro 每周点数 1500 → 2000");
    expect(await o.post("/rules/publish", { rule: "now", based_on: "1", note: "多给一点" })).toBe("/rules?saved=已发布");

    expect(await version()).toBe(2);
    expect(await first("SELECT rule, note FROM policies WHERE version = 2")).toEqual({ rule: "now", note: "多给一点" });
    expect(await all("SELECT wallet_id, policy_version, limit_points FROM periods ORDER BY wallet_id")).toEqual([
      { wallet_id: ALICE, policy_version: 2, limit_points: 2000 },
      { wallet_id: BOB, policy_version: 2, limit_points: 150 },
    ]);
    expect(await first("SELECT * FROM policy_draft")).toBeNull();
    expect(await first("SELECT kind, key, old_value, new_value, note FROM admin_changes"))
      .toEqual({ kind: "policy", key: "v2", old_value: 1, new_value: 2, note: "立即：多给一点" });
    // The ask Worker reads the new version.
    expect((await store.config()).policy.plans.pro.weekly).toBe(2000);
    // Publishing the same rules again is refused.
    await draft(o, () => {});
    expect(await o.post("/rules/publish", { rule: "now", based_on: "2" })).toContain("一样");
  });

  it("lets a tighter version reach people at their next week, or at once only as an emergency with a reason", async () => {
    const o = await owner();
    await run(ALICE);
    await draft(o, (rules) => {
      rules.plans.free.weekly = 100;
      rules.plans.pro.weekly = 1000;
    });
    expect((await o.get("/rules")).body).toContain("free 每周点数 150 → 100");
    expect(await o.post("/rules/publish", { rule: "now", based_on: "1" })).toContain("只能下周起或紧急发布");
    expect(await o.post("/rules/publish", { rule: "emergency", based_on: "1" })).toContain("要写原因");
    expect(await o.post("/rules/publish", { rule: "next", based_on: "0" })).toContain("规则刚变成 v1");
    expect(await o.post("/rules/publish", { rule: "next", based_on: "1" })).toBe("/rules?saved=已发布");
    expect(await first("SELECT policy_version, limit_points FROM periods")).toEqual({ policy_version: 1, limit_points: 150 });
    // The next week opens on version 2. (Read from the table: this isolate's Store cached another test's version 2.)
    const current = (await first<{ version: number; body: string }>("SELECT version, body FROM policies ORDER BY version DESC LIMIT 1"))!;
    expect(current.version).toBe(2);
    const limit = JSON.parse(current.body).plans.free.weekly;
    const next = await store.open({ accountId: ALICE, plan: "free", now: daysAgo(-8), dayStart: midnight(daysAgo(-8)), version: 2, limit });
    expect(next).toMatchObject({ version: 2, limit: 100 });

    await draft(o, (rules) => {
      rules.plans.free.weekly = 50;
      rules.plans.pro.weekly = 500;
    });
    expect(await o.post("/rules/publish", { rule: "emergency", based_on: "2", note: "模型涨价" })).toBe("/rules?saved=已发布");
    expect(await all("SELECT policy_version, limit_points FROM periods ORDER BY start_ms")).toEqual([
      { policy_version: 3, limit_points: 50 },
      { policy_version: 3, limit_points: 50 },
    ]);
  });
});

describe("accounts", () => {
  it("grants points, gives a week back, overrides the limit and blocks, each with a reason", async () => {
    const o = await owner();
    await run(ALICE, { points: 30 });
    const path = `/accounts/${ALICE}`;

    expect(await o.post(`${path}/grant`, { points: "300" })).toContain("要写原因");
    expect(await o.post(`${path}/grant`, { points: "0", note: "补偿" })).toContain("error=");
    expect(await o.post(`${path}/grant`, { points: "300", note: "补偿故障" })).toBe(`${path}?saved=已赠送`);
    expect(await o.post(`${path}/reset`, { note: "测试" })).toBe(`${path}?saved=这一周已重置`);
    expect(await o.post(`${path}/reset`, { note: "测试" })).toContain("这一周还没用过点数");
    let state = await wallet(ALICE);
    expect(state).toMatchObject({ bonus: 300, used: 0 });
    expect(await all("SELECT kind, weekly, bonus, note FROM adjust WHERE kind IN ('grant', 'reset') ORDER BY id")).toEqual([
      { kind: "grant", weekly: 0, bonus: -300, note: "补偿故障" },
      { kind: "reset", weekly: -30, bonus: 0, note: "测试" },
    ]);

    expect(await o.post(`${path}/override`, { weekly: "500", note: "内测" })).toBe(`${path}?saved=每周额度已改`);
    expect(await first("SELECT limit_points FROM periods")).toEqual({ limit_points: 500 });
    expect((await wallet(ALICE)).weeklyOverride).toBe(500);
    expect(await o.post(`${path}/override`, { weekly: "", note: "内测结束" })).toBe(`${path}?saved=每周额度已改`);
    expect(await first("SELECT limit_points FROM periods")).toEqual({ limit_points: 150 });

    expect(await o.post(`${path}/block`, { note: "滥用" })).toBe(`${path}?saved=已封禁`);
    expect((await wallet(ALICE)).blocked).toBe(true);
    expect((await o.get("/accounts?filter=blocked")).body).toContain(ALICE.slice(0, 12));
    expect(await o.post(`${path}/unblock`, { note: "误封" })).toBe(`${path}?saved=已解除封禁`);
    state = await wallet(ALICE);
    expect(state.blocked).toBe(false);

    expect(await all("SELECT old_value, new_value, note FROM admin_changes WHERE kind = 'account' ORDER BY id")).toEqual([
      { old_value: "按规则", new_value: "每周 500", note: "内测" },
      { old_value: "每周 500", new_value: "按规则", note: "内测结束" },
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
    await run(BOB, { at: daysAgo(410) });
    const recent = await run(BOB, { at: daysAgo(1) });
    const state = await wallet(ALICE, "free", minutes(-11));
    const idle = await store.claimCall({
      runId: "30000000-0000-4000-8000-000000000001", accountId: ALICE, installId: INSTALL, wallet: state, limit: null, plan: "free",
      feature: "ask", route: { key: "*/ask", arm: "default", model: "gpt-6.1-terra", effort: "low", searches: 2 },
      conversationId: null, build: 400, now: minutes(-11), callsMax: 6, dailyRuns: 60, poolUsd: 20,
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
    // BOB's first week ended over 13 months ago; this week stays.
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
