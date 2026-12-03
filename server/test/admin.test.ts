// The admin Worker against the local D1: signing in, the pages, settings and the cron's retention and alerts.
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { alert, purge } from "../admin/cron.ts";
import { type AdminEnv, handle } from "../admin/index.ts";
import { resetDb, setConfig } from "./fixtures.ts";

const ORIGIN = "https://admin.snuffle.ai";
const NOW = new Date("2026-12-03T12:00:00.000Z");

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

const minutes = (n: number) => new Date(NOW.getTime() + n * 60_000);
const daysAgo = (n: number) => new Date(NOW.getTime() - n * 86_400_000).toISOString();

async function addQuestion(id: string, fields: Record<string, unknown> = {}) {
  const row = {
    question_id: id, account_id: "acct-1", install_id: "install-1", source: "trial", status: "answered", day: "2026-12-03",
    build: 300, model: "gpt-6.1-terra", effort: "low", created_at: NOW.toISOString(), active_at: NOW.toISOString(), ...fields,
  };
  const keys = Object.keys(row);
  await env.DB.prepare(`INSERT INTO questions (${keys.join(", ")}) VALUES (${keys.map((_, i) => `?${i + 1}`).join(", ")})`)
    .bind(...Object.values(row)).run();
}

async function addFeedback(note: string | null, createdAt: string, transcript: unknown = { question: "Q", model: "official", steps: [], answer: { answer: "A" } }) {
  await env.DB.prepare("INSERT INTO feedback (account_id, question_id, note, transcript, created_at) VALUES ('acct-1', 'q1', ?1, ?2, ?3)")
    .bind(note, JSON.stringify(transcript), createdAt).run();
}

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
    const unsigned = await handle(request("/config", { method: "POST", form: { key: "daily_usd_ceiling", value: "99" } }), a.env, NOW);
    expect(unsigned.status).toBe(403);
    const cookie = await signIn(a);
    const crossSite = await handle(request("/config", { method: "POST", cookie, origin: "https://evil.example", form: { key: "daily_usd_ceiling", value: "99" } }), a.env, NOW);
    expect(crossSite.status).toBe(403);
    expect((await env.DB.prepare("SELECT value FROM app_config WHERE key = 'daily_usd_ceiling'").first<{ value: number }>())!.value).toBe(10);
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
    const a = admin();
    const cookie = await signIn(a);
    await addQuestion("q1", { cost_usd: 0.004, latency_ms: 9000, tools: "events,web_search" });
    await addQuestion("q2", { status: "failed", error: "openai_500", source: "pack" });
    await env.DB.prepare(
      `INSERT INTO model_calls (question_id, call, started_at, ms, outcome, input_tokens, cached_tokens, written_tokens, output_tokens, reasoning_tokens, cost_usd)
       VALUES ('q1', 1, ?1, 4000, 'answered', 1000, 0, 0, 200, 50, 0.002)`,
    ).bind(NOW.toISOString()).run();
    await env.DB.prepare(
      `INSERT INTO searches (day, account_id, question_id, byok, provider, fallback, outcome, results, ms, cost_usd, error, created_at)
       VALUES ('2026-12-03', 'acct-1', 'q1', 0, 'brave', 1, 'ok', 3, 900, 0.005, 'parallel_402', ?1)`,
    ).bind(NOW.toISOString()).run();
    await addFeedback("<script>alert(1)</script>", NOW.toISOString(), {
      question: "<img src=x onerror=alert(2)>",
      context: "{\"projects\":[]}",
      model: "official",
      steps: [{ name: "events", arguments: { "</pre><b>": 1 }, output: "<iframe>" }],
      answer: { answer: "</pre><script>", cards: [], followUps: ["<a href=javascript:1>"], links: [] },
    });
    const { id } = (await env.DB.prepare("SELECT id FROM feedback").first<{ id: number }>())!;

    for (const path of ["/", "/questions", "/questions?status=failed&day=2026-12-03", "/questions/q1", "/accounts/acct-1", "/feedback", `/feedback/${id}`, "/config"]) {
      const response = await handle(request(path, { cookie }), a.env, NOW);
      expect(response.status, path).toBe(200);
      expect(response.headers.get("content-security-policy")).toContain("default-src 'none'");
      expect(response.headers.get("referrer-policy")).toBe("same-origin");
      const body = await response.text();
      expect(body, path).not.toMatch(/<script|<img|<iframe|<a href=javascript/i);
    }
    const detail = await (await handle(request(`/feedback/${id}`, { cookie }), a.env, NOW)).text();
    expect(detail).toContain("&lt;script&gt;alert(1)&lt;/script&gt;");
    const question = await (await handle(request("/questions/q1", { cookie }), a.env, NOW)).text();
    expect(question).toContain("parallel_402");
    expect((await handle(request("/questions/nope", { cookie }), a.env, NOW)).status).toBe(404);

    await handle(request(`/feedback/${id}/delete`, { method: "POST", cookie }), a.env, NOW);
    expect(await env.DB.prepare("SELECT count(*) AS n FROM feedback").first("n")).toBe(0);
  });
});

describe("settings", () => {
  it("saves valid values, logs each change and refuses the rest", async () => {
    const a = admin();
    const cookie = await signIn(a);
    const save = (key: string, value: string) =>
      handle(request("/config", { method: "POST", cookie, form: { key, value } }), a.env, NOW).then((r) => r.headers.get("location")!);

    expect(await save("daily_usd_ceiling", "25.5")).toBe("/config?saved=daily_usd_ceiling");
    expect(await save("trial_questions", "2.5")).toContain("error=");
    expect(await save("search_provider", "google")).toContain("error=");
    expect(await save("official_model", "nope")).toContain("error=");
    expect(await save("official_effort", "max")).toContain("error=");
    expect(await save("missing", "1")).toContain("error=");
    expect(await save("search_provider", "brave")).toBe("/config?saved=search_provider");

    const config = await env.DB.prepare("SELECT key, value FROM app_config WHERE key IN ('daily_usd_ceiling', 'search_provider')").all<{ key: string; value: unknown }>();
    expect(Object.fromEntries(config.results.map((row) => [row.key, row.value]))).toEqual({ daily_usd_ceiling: 25.5, search_provider: "brave" });
    const changes = await env.DB.prepare("SELECT key, old_value, new_value FROM config_changes ORDER BY id").all();
    expect(changes.results).toEqual([
      { key: "daily_usd_ceiling", old_value: 10, new_value: 25.5 },
      { key: "search_provider", old_value: "parallel", new_value: "brave" },
    ]);
  });

  it("adds models, moves the effort with the model and keeps the official one", async () => {
    const a = admin();
    const cookie = await signIn(a);
    const post = (path: string, form: Record<string, string>) =>
      handle(request(path, { method: "POST", cookie, form }), a.env, NOW).then((r) => r.headers.get("location")!);
    const model = { id: "test-model-x", provider: "anthropic", input_usd: "3", cached_usd: "0.3", written_usd: "3.75", output_usd: "15", efforts: "high" };

    expect(await post("/models", { ...model, provider: "google" })).toContain("error=");
    expect(await post("/models", model)).toBe("/config?saved=test-model-x");
    expect(await post("/config", { key: "official_model", value: "test-model-x" })).toBe("/config?saved=official_model");
    const config = await env.DB.prepare("SELECT key, value FROM app_config WHERE key IN ('official_model', 'official_effort')").all<{ key: string; value: string }>();
    expect(Object.fromEntries(config.results.map((row) => [row.key, row.value]))).toEqual({ official_model: "test-model-x", official_effort: "high" });

    expect(await post("/models", { ...model, efforts: "low" })).toContain("error=");
    expect(await post("/models/delete", { id: "test-model-x" })).toContain("error=");
    await setConfig("official_model", "gpt-6.1-terra");
    await setConfig("official_effort", "low");
    expect(await post("/models/delete", { id: "test-model-x" })).toBe("/config");
    expect(await env.DB.prepare("SELECT count(*) AS n FROM models WHERE id = 'test-model-x'").first("n")).toBe(0);
    const logged = await env.DB.prepare("SELECT key FROM config_changes ORDER BY id").all<{ key: string }>();
    expect(logged.results.map((row) => row.key)).toEqual(["model:test-model-x", "official_model", "official_effort", "model:test-model-x"]);
  });
});

describe("cron", () => {
  it("deletes feedback after 30 days and detail after 90, and finishes idle questions", async () => {
    await addFeedback("old", daysAgo(31));
    await addFeedback("recent", daysAgo(29));
    await addQuestion("idle", { status: "running", active_at: new Date(NOW.getTime() - 11 * 60_000).toISOString() });
    await addQuestion("busy", { status: "running", active_at: new Date(NOW.getTime() - 60_000).toISOString() });
    await env.DB.prepare(
      `INSERT INTO model_calls (question_id, call, started_at, ms, outcome, input_tokens, cached_tokens, written_tokens, output_tokens, reasoning_tokens, cost_usd)
       VALUES ('idle', 1, ?1, 1, 'tools', 0, 0, 0, 0, 0, 0), ('busy', 1, ?2, 1, 'tools', 0, 0, 0, 0, 0, 0)`,
    ).bind(daysAgo(91), daysAgo(1)).run();

    await purge(env.DB, NOW);
    expect((await env.DB.prepare("SELECT note FROM feedback").all()).results).toEqual([{ note: "recent" }]);
    expect((await env.DB.prepare("SELECT question_id FROM model_calls").all()).results).toEqual([{ question_id: "busy" }]);
    const statuses = await env.DB.prepare("SELECT question_id, status, error FROM questions ORDER BY question_id").all();
    expect(statuses.results).toEqual([
      { question_id: "busy", status: "running", error: null },
      { question_id: "idle", status: "stopped", error: "idle" },
    ]);
  });

  it("emails each alert once, with codes and counts only", async () => {
    const a = admin();
    await env.DB.prepare("INSERT INTO daily_spend (day, cost_usd) VALUES ('2026-12-03', 8.5)").run();
    for (let call = 1; call <= 4; call++) {
      await env.DB.prepare(
        `INSERT INTO model_calls (question_id, call, started_at, ms, outcome, input_tokens, cached_tokens, written_tokens, output_tokens, reasoning_tokens, cost_usd, error)
         VALUES ('q', ?1, ?2, 1, 'failed', 0, 0, 0, 0, 0, 0, 'anthropic_529')`,
      ).bind(call, minutes(-5).toISOString()).run();
    }
    for (let i = 0; i < 3; i++) {
      await env.DB.prepare(
        `INSERT INTO searches (day, account_id, byok, provider, fallback, outcome, results, error, created_at)
         VALUES ('2026-12-03', 'acct-1', 0, 'brave', 1, 'ok', 3, 'parallel_402', ?1)`,
      ).bind(minutes(-5).toISOString()).run();
    }
    await addFeedback("secret note", minutes(-1).toISOString(), { question: "private question" });

    await alert(a.env, ORIGIN, NOW);
    expect(a.sent.map((mail) => mail.subject)).toEqual([
      "问问：今天的花费过了上限的 80%",
      "问问：官方模型调用在失败",
      "问问：Parallel 搜索在失败，由 Brave 顶上",
      "问问：1 条新的回答反馈",
    ]);
    expect(a.sent[1].text).toContain("anthropic_529 ×4");
    expect(a.sent[2].text).toContain("parallel_402 ×3");
    expect(JSON.stringify(a.sent)).not.toMatch(/acct-1|secret note|private question/);

    // Nothing new within the hour; then the ceiling is reached and one more report arrives.
    await alert(a.env, ORIGIN, minutes(10));
    expect(a.sent).toHaveLength(4);
    await env.DB.prepare("UPDATE daily_spend SET cost_usd = 10.2").run();
    await addFeedback(null, minutes(20).toISOString());
    await alert(a.env, ORIGIN, minutes(30));
    expect(a.sent.map((mail) => mail.subject).slice(4)).toEqual(["问问：今天的花费到上限了"]);
    await alert(a.env, ORIGIN, minutes(61));
    expect(a.sent.map((mail) => mail.subject).slice(5)).toEqual(["问问：1 条新的回答反馈"]);
  });

  it("marks preview's emails", async () => {
    const a = admin();
    await addFeedback("n", minutes(-1).toISOString());
    await alert({ ...a.env, ADMIN_ORIGIN: "https://admin-preview.snuffle.ai" }, "https://admin-preview.snuffle.ai", NOW);
    expect(a.sent.map((mail) => mail.subject)).toEqual(["[preview] 问问：1 条新的回答反馈"]);
  });

  it("tries again next time when the email does not go out", async () => {
    await env.DB.prepare("INSERT INTO daily_spend (day, cost_usd) VALUES ('2026-12-03', 11)").run();
    await addFeedback("n", minutes(-1).toISOString());
    await alert(admin({ failMail: true }).env, ORIGIN, NOW);
    expect(await env.DB.prepare("SELECT count(*) AS n FROM alerts").first("n")).toBe(0);
    const a = admin();
    await alert(a.env, ORIGIN, minutes(10));
    expect(a.sent.map((mail) => mail.subject)).toEqual(["问问：今天的花费到上限了", "问问：1 条新的回答反馈"]);
  });
});
