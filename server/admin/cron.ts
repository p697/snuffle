// Every 10 minutes: keep the retention promises, finish idle questions, and email the owner when something needs them.
// Emails carry counts, codes and links only: never question, answer or feedback text, and never account ids.
import { sweepIdle, utcDay } from "../src/store.ts";
import type { AdminEnv } from "./index.ts";

const DAY_MS = 86_400_000;
/** Failures are judged over this window, and an alert of a kind goes out at most once an hour. */
const WINDOW_MS = 30 * 60_000;

export async function maintain(env: AdminEnv, origin: string, now: Date) {
  await purge(env.DB, now);
  await alert(env, origin, now);
}

/** Feedback transcripts after 30 days (the privacy promise); per-call and per-search detail after 90. */
export async function purge(db: D1Database, now: Date) {
  const ago = (days: number) => new Date(now.getTime() - days * DAY_MS).toISOString();
  await db.batch([
    db.prepare("DELETE FROM feedback WHERE created_at < ?1").bind(ago(30)),
    db.prepare("DELETE FROM model_calls WHERE started_at < ?1").bind(ago(90)),
    db.prepare("DELETE FROM searches WHERE created_at < ?1").bind(ago(90)),
    db.prepare("DELETE FROM admin_links WHERE expires_at < ?1").bind(ago(1)),
    db.prepare("DELETE FROM alerts WHERE sent_at < ?1").bind(ago(90)),
    sweepIdle(db, now),
  ]);
}

export interface Mail {
  subject: string;
  text: string;
}

/** Sends to the owner; false (and logged) when it did not go out. */
export async function sendMail(env: AdminEnv, mail: Mail): Promise<boolean> {
  if (!env.ADMIN_EMAIL) {
    console.error(JSON.stringify({ event: "mail", result: "no_address" }));
    return false;
  }
  try {
    // Preview's emails say so: they reach the same inbox as production's.
    const preview = new URL(env.ADMIN_ORIGIN).hostname !== "admin.snuffle.ai";
    const subject = preview ? `[preview] ${mail.subject}` : mail.subject;
    await env.EMAIL.send({ from: { name: "Snuffle", email: "admin@snuffle.ai" }, to: env.ADMIN_EMAIL, subject, text: mail.text });
    return true;
  } catch (error) {
    console.error(JSON.stringify({ event: "mail", result: "failed", detail: String(error).slice(0, 200) }));
    return false;
  }
}

/** Sends `mail` once per `key`: claimed first, released again when sending fails so the next run retries. */
async function once(env: AdminEnv, key: string, now: Date, mail: () => Promise<Mail | null> | Mail | null) {
  const claimed = await env.DB.prepare("INSERT INTO alerts (key, sent_at) VALUES (?1, ?2) ON CONFLICT DO NOTHING RETURNING key")
    .bind(key, now.toISOString()).first();
  if (!claimed) return;
  const message = await mail();
  if (message && (await sendMail(env, message))) return;
  await env.DB.prepare("DELETE FROM alerts WHERE key = ?1").bind(key).run();
}

const codes = (rows: { code: string | null; n: number }[]) => rows.map((row) => `${row.code ?? "未知"} ×${row.n}`).join("，");

export async function alert(env: AdminEnv, origin: string, now: Date) {
  const db = env.DB;
  const day = utcDay(now);
  const hour = now.toISOString().slice(0, 13);
  const since = new Date(now.getTime() - WINDOW_MS).toISOString();

  // Spend against the daily ceiling (model calls and searches of everyone, booked by triggers).
  const spend = await db.prepare(
    `SELECT coalesce((SELECT cost_usd FROM daily_spend WHERE day = ?1), 0) AS spent,
            (SELECT value FROM app_config WHERE key = 'daily_usd_ceiling') AS ceiling`,
  ).bind(day).first<{ spent: number; ceiling: number }>();
  if (spend && spend.ceiling > 0 && spend.spent >= spend.ceiling * 0.8) {
    const full = spend.spent >= spend.ceiling;
    await once(env, `spend_${full ? 100 : 80}:${day}`, now, () => ({
      subject: full ? "问问：今天的花费到上限了" : "问问：今天的花费过了上限的 80%",
      text: `UTC ${day} 已花 $${spend.spent.toFixed(2)}，每日上限 $${spend.ceiling}。\n\n`
        + (full ? "新的官方提问和搜索会被拒绝，到 UTC 0 点恢复。" : "到上限后新的官方提问和搜索会被拒绝。")
        + `\n\n调整上限：${origin}/config`,
    }));
  }

  // The official model failing.
  const calls = await db.prepare(
    "SELECT count(*) AS calls, coalesce(sum(outcome = 'failed'), 0) AS failed FROM model_calls WHERE started_at >= ?1",
  ).bind(since).first<{ calls: number; failed: number }>();
  if (calls && calls.failed >= 3 && calls.failed >= calls.calls * 0.3) {
    await once(env, `model:${hour}`, now, async () => {
      const { results } = await db.prepare(
        `SELECT error AS code, count(*) AS n FROM model_calls WHERE started_at >= ?1 AND outcome = 'failed'
          GROUP BY error ORDER BY n DESC LIMIT 5`,
      ).bind(since).all<{ code: string | null; n: number }>();
      return {
        subject: "问问：官方模型调用在失败",
        text: `最近 30 分钟 ${calls.calls} 次调用里失败 ${calls.failed} 次：${codes(results)}。\n\n`
          + "401/403 是密钥问题，429 是限流或额度，5xx 是服务商故障。可以在后台换官方模型。"
          + `\n\n${origin}/config`,
      };
    });
  }

  // Web search failing, or Parallel failing and Brave (five times the price) answering instead.
  const searches = await db.prepare(
    `SELECT count(*) AS total, coalesce(sum(fallback), 0) AS fallbacks, coalesce(sum(outcome = 'failed'), 0) AS failed
       FROM searches WHERE created_at >= ?1 AND outcome <> 'running'`,
  ).bind(since).first<{ total: number; fallbacks: number; failed: number }>();
  if (searches && (searches.failed >= 3 || searches.fallbacks >= 3)) {
    const down = searches.failed >= 3;
    await once(env, `${down ? "search" : "search_fallback"}:${hour}`, now, async () => {
      const { results } = await db.prepare(
        `SELECT error AS code, count(*) AS n FROM searches WHERE created_at >= ?1 AND error IS NOT NULL
          GROUP BY error ORDER BY n DESC LIMIT 5`,
      ).bind(since).all<{ code: string | null; n: number }>();
      return {
        subject: down ? "问问：网页搜索在失败" : "问问：Parallel 搜索在失败，由 Brave 顶上",
        text: `最近 30 分钟 ${searches.total} 次搜索：失败 ${searches.failed}，改用 Brave ${searches.fallbacks}。原因：${codes(results)}。\n\n`
          + "402 通常是余额用完，401/403 是密钥问题，429 是限流。可以在后台切换搜索服务。"
          + `\n\n${origin}/config`,
      };
    });
  }

  // New feedback, at most once an hour: the alert row's time is how far the owner has been told.
  const told = await db.prepare("SELECT sent_at FROM alerts WHERE key = 'feedback'").first<{ sent_at: string }>();
  if (!told || now.getTime() - Date.parse(told.sent_at) >= 60 * 60_000) {
    const fresh = await db.prepare("SELECT count(*) AS n FROM feedback WHERE created_at > ?1")
      .bind(told?.sent_at ?? "").first<{ n: number }>();
    if (fresh && fresh.n > 0) {
      await db.prepare("INSERT INTO alerts (key, sent_at) VALUES ('feedback', ?1) ON CONFLICT (key) DO UPDATE SET sent_at = ?1")
        .bind(now.toISOString()).run();
      const sent = await sendMail(env, {
        subject: `问问：${fresh.n} 条新的回答反馈`,
        text: `有 ${fresh.n} 条新的回答反馈，记录保留 30 天。\n\n${origin}/feedback`,
      });
      if (!sent) {
        await db.prepare(told ? "UPDATE alerts SET sent_at = ?1 WHERE key = 'feedback'" : "DELETE FROM alerts WHERE key = 'feedback'")
          .bind(...(told ? [told.sent_at] : [])).run();
      }
    }
  }
}
