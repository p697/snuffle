// Answers people chose to report, with everything the phone had: question, context, what was attached, each step and
// the answer. They are kept 30 days (cron.ts) and can be deleted sooner here.
import { html, page, pretty, short, table, time } from "./html.ts";

export async function feedbackList(db: D1Database) {
  const { results } = await db.prepare(
    `SELECT id, account_id, run_id, note, created_at, json_extract(transcript, '$.model') AS model,
            substr(json_extract(transcript, '$.question'), 1, 140) AS question
       FROM feedback ORDER BY id DESC LIMIT 200`,
  ).all<{ id: number; account_id: string; run_id: string; note: string | null; created_at: string; model: string | null; question: string | null }>();
  const rows = results.map((row) => [
    html`<a href="/feedback/${row.id}">${time(row.created_at)}</a>`,
    html`<a href="/accounts/${encodeURIComponent(row.account_id)}">${short(row.account_id)}</a>`,
    html`${row.model ?? ""}`,
    html`<div class="wrap">${row.note ?? ""}</div>`,
    html`<div class="wrap">${row.question ?? ""}</div>`,
  ]);
  return page("反馈", html`
    ${table(["时间", "账户", "模型", "备注", "问题"], rows, "没有反馈")}
    <p class="muted">用户主动发来的整段记录，保留 30 天。</p>`, "/feedback");
}

interface Transcript {
  question?: string;
  context?: string;
  /** The `<attached>` block: what the person attached to the question in the app. */
  attached?: string | null;
  model?: string;
  steps?: { name?: string; arguments?: unknown; output?: string }[];
  answer?: { answer?: string; cards?: unknown[]; followUps?: string[]; choices?: { label?: string }[]; links?: unknown[] } | null;
}

export async function feedbackDetail(db: D1Database, id: number) {
  const row = await db.prepare("SELECT * FROM feedback WHERE id = ?1").bind(id)
    .first<{ id: number; account_id: string; run_id: string; note: string | null; transcript: string; created_at: string }>();
  if (!row) return null;
  let transcript: Transcript = {};
  try {
    transcript = JSON.parse(row.transcript);
  } catch {
    // Shown raw below.
  }
  const official = transcript.model === "official";
  const steps = (transcript.steps ?? []).map((step, index) => html`<div class="step">
    <b>${index + 1}. ${step.name ?? "?"}</b> <code>${JSON.stringify(step.arguments ?? {})}</code>
    <details><summary>结果（${(step.output ?? "").length} 字符）</summary><pre>${pretty(step.output)}</pre></details></div>`);
  const answer = transcript.answer;
  return page(`反馈 #${row.id}`, html`
    ${row.note ? html`<blockquote class="feedback-note">${row.note}</blockquote>` : ""}
    <p class="muted">${time(row.created_at)} UTC · <a href="/accounts/${encodeURIComponent(row.account_id)}">${short(row.account_id)}</a>
      · ${transcript.model ?? "?"}${official ? html` · <a href="/runs/${row.run_id}">这次运行</a>` : ""}</p>
    <h2>问题</h2><pre>${transcript.question ?? ""}</pre>
    ${transcript.attached ? html`<details open><summary>用户附上的图表和数字</summary><pre>${transcript.attached}</pre></details>` : ""}
    <details><summary>上下文（App 给模型的项目和口径）</summary><pre>${pretty(transcript.context)}</pre></details>
    <h2>步骤</h2>${steps.length ? steps : html`<p class="muted">没有调用工具</p>`}
    <h2>回答</h2><pre>${answer?.answer ?? ""}</pre>
    ${answer?.cards?.length ? html`<details><summary>卡片 ${answer.cards.length} 张</summary><pre>${JSON.stringify(answer.cards, null, 2)}</pre></details>` : ""}
    ${answer?.followUps?.length ? html`<p class="muted">追问：${answer.followUps.join(" / ")}</p>` : ""}
    ${answer?.choices?.length ? html`<p class="muted">选项：${answer.choices.map((choice) => choice.label ?? "").join(" / ")}</p>` : ""}
    ${answer?.links?.length ? html`<details><summary>链接</summary><pre>${JSON.stringify(answer.links, null, 2)}</pre></details>` : ""}
    ${transcript.question === undefined ? html`<h2>原始记录</h2><pre>${pretty(row.transcript)}</pre>` : ""}
    <details><summary>管理反馈</summary>
    <form method="post" action="/feedback/${row.id}/delete"><button class="danger">删除这条反馈</button></form></details>`, "/feedback");
}

export async function deleteFeedback(db: D1Database, id: number) {
  await db.prepare("DELETE FROM feedback WHERE id = ?1").bind(id).run();
}
