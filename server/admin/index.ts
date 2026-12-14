// admin.snuffle.ai: the owner's view of 问问 on the same D1 as the ask Worker. Signed-in pages for usage, the rules,
// runs, accounts, feedback and settings; a cron for retention and alert emails.
import { ACTION_DONE, accountAction, accountPage, accountsPage } from "./accounts.ts";
import { canSignIn, createLink, endSession, sameOrigin, signedIn, startSession, useLink } from "./auth.ts";
import { configPage, deleteModel, saveModel, saveMultiplier, saveValve } from "./config.ts";
import { maintain, sendMail } from "./cron.ts";
import { deleteFeedback, feedbackDetail, feedbackList } from "./feedback.ts";
import { html, page, redirect } from "./html.ts";
import { modelPage, switchModel } from "./models.ts";
import { overview } from "./overview.ts";
import { discardDraft, publish, rulesPage, saveDraft } from "./rules.ts";
import { runPage, runsPage } from "./runs.ts";

export interface AdminEnv {
  DB: D1Database;
  EMAIL: SendEmail;
  /** This admin's own address, for links in emails. */
  ADMIN_ORIGIN: string;
  /** Secrets: where sign-in links and alerts go, and the key that signs sessions (32+ characters). */
  ADMIN_EMAIL?: string;
  ADMIN_SESSION_KEY?: string;
}

export default {
  fetch: (request, env) => handle(request, env, new Date()),
  scheduled(controller, env, ctx) {
    ctx.waitUntil(maintain(env, env.ADMIN_ORIGIN, new Date(controller.scheduledTime)));
  },
} satisfies ExportedHandler<AdminEnv>;

const text = (status: number, body: string) =>
  new Response(body, { status, headers: { "content-type": "text/plain; charset=utf-8", "cache-control": "no-store" } });

export async function handle(request: Request, env: AdminEnv, now: Date): Promise<Response> {
  const url = new URL(request.url);
  const path = url.pathname;
  const post = request.method === "POST";
  if (!post && request.method !== "GET") return text(405, "Method not allowed");
  if (post && !sameOrigin(request)) return text(403, "Forbidden");
  // The rules draft is the one large form.
  if (post && Number(request.headers.get("content-length") ?? 0) > (path === "/rules/draft" ? 65_536 : 16_384)) return text(413, "Too large");

  try {
    if (path === "/login") return post ? await sendLink(env, url, now) : loginPage(url);
    if (path === "/login/confirm") return await confirm(request, env, url, now);
    if (path === "/logout" && post) return redirect("/login", { "set-cookie": endSession });
    if (path === "/favicon.ico") return redirect("/icon.png");
    if (!(await signedIn(request, env.ADMIN_SESSION_KEY, now))) return post ? text(403, "Sign in again") : redirect("/login");
    return (await signedInRoute(request, env, url, now)) ?? page("没有这一页", html`<p><a href="/">回概览</a></p>`, null, 404);
  } catch (error) {
    console.error(JSON.stringify({ event: "admin", path, result: "error", detail: String(error).slice(0, 300) }));
    return page("出错了", html`<p class="muted">${String(error).slice(0, 300)}</p>`, null, 500);
  }
}

async function signedInRoute(request: Request, env: AdminEnv, url: URL, now: Date): Promise<Response | null> {
  const db = env.DB;
  const path = url.pathname;
  const [, section, id, action] = path.split("/");
  const key = id ? decodeURIComponent(id) : "";
  if (request.method === "GET") {
    if (path === "/") return overview(db, url, now);
    if (path === "/rules") return rulesPage(db, url, now);
    if (path === "/runs") return runsPage(db, url, now);
    if (section === "runs" && id && !action) return runPage(db, key);
    if (path === "/accounts") return accountsPage(db, url, now);
    if (section === "accounts" && id && !action) return accountPage(db, key, url, now);
    if (path === "/feedback") return feedbackList(db);
    if (section === "feedback" && /^\d+$/.test(id ?? "") && !action) return feedbackDetail(db, Number(id));
    if (path === "/models") return modelPage(db, url, now);
    if (path === "/config") return configPage(db, url);
    return null;
  }
  if (section === "feedback" && /^\d+$/.test(id ?? "") && action === "delete") {
    await deleteFeedback(db, Number(id));
    return redirect("/feedback");
  }
  const form = await request.formData();
  const back = (to: string, error: string | null, saved = "") =>
    redirect(error ? `${to}?${new URLSearchParams({ error })}` : saved ? `${to}?${new URLSearchParams({ saved })}` : to);
  if (path === "/config") return back("/config", await saveValve(db, form, now), String(form.get("key") ?? ""));
  if (path === "/models") return back("/models", await saveModel(db, form, now), String(form.get("id") ?? ""));
  if (path === "/models/switch") return back("/models", await switchModel(db, form, now), "模型变更已发布");
  if (path === "/models/delete") return back("/models", await deleteModel(db, form));
  if (path === "/models/multiplier") return back("/models", await saveMultiplier(db, form), `${String(form.get("id") ?? "")} 倍率`);
  if (path === "/alerts/test") {
    const sent = await sendMail(env, { subject: "问问：测试邮件", text: `后台的告警邮件能收到。\n\n${env.ADMIN_ORIGIN}/config` });
    return back("/config", sent ? null : "邮件没发出去，看 Worker 日志", "测试邮件");
  }
  if (path === "/rules/draft") return back("/rules", await saveDraft(db, form, now), "草稿已保存");
  if (path === "/rules/discard") {
    await discardDraft(db);
    return redirect("/rules");
  }
  if (path === "/rules/publish") return back("/rules", await publish(db, form, now), "已发布");
  if (section === "accounts" && id && action && action in ACTION_DONE) {
    return back(`/accounts/${encodeURIComponent(key)}`, await accountAction(db, key, action, form, now), ACTION_DONE[action]);
  }
  return null;
}

function loginPage(url: URL, status = 200) {
  const sent = url.searchParams.get("sent") === "1";
  return page("登录", sent
    ? html`<p>登录链接已发到负责人的邮箱，15 分钟内有效，只能用一次。</p>`
    : html`<p class="muted">使用负责人邮箱的登录链接进入后台。</p><form method="post" action="/login"><button>把登录链接发到邮箱</button></form>`, null, status);
}

async function sendLink(env: AdminEnv, url: URL, now: Date) {
  if (!env.ADMIN_EMAIL || !canSignIn(env.ADMIN_SESSION_KEY)) return page("登录", html`<p>后台还没配置好（缺少密钥）。</p>`, null, 503);
  const token = await createLink(env.DB, now);
  if (!token) return page("登录", html`<p>链接要得太频繁了，过一会儿再试。</p>`, null, 429);
  const link = `${url.origin}/login/confirm?${new URLSearchParams({ t: token })}`;
  const sent = await sendMail(env, {
    subject: "Snuffle 后台登录链接",
    text: `点开登录 Snuffle 后台（15 分钟内有效，只能用一次）：\n\n${link}\n\n不是你要的就忽略这封邮件。`,
  });
  if (!sent) return page("登录", html`<p>邮件没发出去，看 Worker 日志。</p>`, null, 502);
  return redirect("/login?sent=1");
}

/** GET shows a button and only the POST uses the link, so mail scanners that open links cannot spend it. */
async function confirm(request: Request, env: AdminEnv, url: URL, now: Date) {
  if (request.method === "GET") {
    const token = url.searchParams.get("t") ?? "";
    return page("登录", html`<form method="post" action="/login/confirm"><input type="hidden" name="t" value="${token}">
      <button>登录 Snuffle 后台</button></form>`, null);
  }
  const form = await request.formData();
  if (!(await useLink(env.DB, String(form.get("t") ?? ""), now))) {
    return page("登录", html`<p>链接过期或已经用过了。</p><form method="post" action="/login"><button>再发一个</button></form>`, null, 403);
  }
  const cookie = await startSession(env.ADMIN_SESSION_KEY, now);
  if (!cookie) return page("登录", html`<p>后台还没配置好（缺少密钥）。</p>`, null, 503);
  return redirect("/", { "set-cookie": cookie });
}
