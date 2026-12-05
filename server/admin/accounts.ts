// Accounts: who used how much of their week, and one account's weeks, runs, point movements, purchases and the
// owner's actions on it (a grant, a fresh cycle, an allowance override, a block), each with a reason.
import { environmentLabel, environmentTabs, inScope, scope } from "./environment.ts";
import { count, html, money, page, percent, short, table, time } from "./html.ts";
import { LIMIT_OF_PERIOD } from "./rules.ts";
import { KIND, RUN_HEAD, type Run, runRow } from "./runs.ts";

const PAGE = 100;

interface Listed {
  id: string;
  environment: string;
  plan: string;
  allowance_override: number | null;
  blocked_at: string | null;
  seen_at: string;
  used_points: number | null;
  limit_points: number | null;
  end_ms: number | null;
  bonus: number;
}

const FILTERS: Record<string, string> = { spent: "用完这一期的", bonus: "有加油包的", override: "改过额度的", blocked: "封禁的" };

export async function accountsPage(db: D1Database, url: URL, now: Date) {
  const q = (url.searchParams.get("q") ?? "").trim();
  const plan = url.searchParams.get("plan") ?? "";
  const filter = url.searchParams.get("filter") ?? "";
  const before = url.searchParams.get("before") ?? "";
  const env = scope(url);
  const where = [inScope(env, "a.environment")];
  const params: (string | number)[] = [now.getTime()];
  // An id prefix as a range, so the primary key finds it.
  if (q) where.push(`a.id >= ?${params.push(q)} AND a.id < ?${params.push(`${q}￿`)}`);
  if (/^(free|trial|pro|lifetime)$/.test(plan)) where.push(`a.plan = ?${params.push(plan)}`);
  if (filter === "spent") where.push("p.used_points >= p.limit_points");
  if (filter === "bonus") where.push("w.bonus > 0");
  if (filter === "override") where.push("a.allowance_override IS NOT NULL");
  if (filter === "blocked") where.push("a.blocked_at IS NOT NULL");
  if (/^\d{4}-\d{2}-\d{2}T[\d:.]+Z$/.test(before)) where.push(`a.seen_at < ?${params.push(before)}`);
  const { results } = await db.prepare(
    `SELECT a.id, a.environment, a.plan, a.allowance_override, a.blocked_at, a.seen_at, p.used_points, p.limit_points, p.end_ms, w.bonus
       FROM accounts a JOIN wallets w ON w.id = a.wallet_id
       LEFT JOIN periods p ON p.wallet_id = a.wallet_id AND p.start_ms <= ?1 AND p.end_ms > ?1
      WHERE ${where.join(" AND ")}
      ORDER BY a.seen_at DESC LIMIT ${PAGE}`,
  ).bind(...params).all<Listed>();
  const rows = results.map((row) => [
    html`<a href="/accounts/${encodeURIComponent(row.id)}">${short(row.id)}</a>`,
    html`${environmentLabel(row.environment)}`,
    html`${row.plan}${row.allowance_override !== null ? html` <span class="muted">（每期 ${count(row.allowance_override)}）</span>` : ""}`,
    row.limit_points === null
      ? html`<span class="muted">这期没用</span>`
      : html`<span class="${(row.used_points ?? 0) >= row.limit_points ? "bad" : ""}">${percent(row.used_points ?? 0, row.limit_points)}</span>
          <span class="muted">${(row.used_points ?? 0).toFixed(0)} / ${count(row.limit_points)}</span>`,
    html`${row.bonus > 0 ? row.bonus.toFixed(0) : ""}`,
    html`${time(row.seen_at)}`,
    html`<span class="bad">${row.blocked_at ? "封禁" : ""}</span>`,
  ]);
  const select = (name: string, options: Record<string, string>, current: string, all: string) =>
    html`<label>${name === "plan" ? "套餐" : "账户状态"}<select name="${name}"><option value="">${all}</option>${Object.entries(options).map(([value, label]) =>
      html`<option value="${value}"${value === current ? html` selected` : ""}>${label}</option>`)}</select></label>`;
  const more = results.length === PAGE
    ? html`<p><a href="?${new URLSearchParams({ q, plan, filter, env, before: results.at(-1)!.seen_at })}">更早 →</a></p>`
    : "";
  return page("账户", html`
    ${environmentTabs(url)}
    <form class="filters controls" method="get">
      <input type="hidden" name="env" value="${env}">
      <label>账户 ID<input type="search" name="q" placeholder="输入 ID 开头" value="${q}"></label>
      ${select("plan", { free: "free", trial: "trial", pro: "pro", lifetime: "lifetime" }, plan, "全部套餐")}
      ${select("filter", FILTERS, filter, "全部")}
      <button>筛选</button>${q || plan || filter || before ? html`<a href="/accounts?env=${env}">清除筛选</a>` : ""}</form>
    ${table(["账户", "环境", "套餐", "这一期", "加油包积分", "最近", ""], rows, "没有账户")}
    ${more}
    <p class="muted">按最近一次使用排列。套餐和环境取最近一次验证结果。</p>`, { path: "/accounts", env });
}

interface Account {
  id: string;
  wallet_id: string;
  environment: string;
  plan: string;
  allowance_override: number | null;
  blocked_at: string | null;
  created_at: string;
  seen_at: string;
  anchor_ms: number;
  bonus: number;
}

export async function accountPage(db: D1Database, id: string, url: URL, now: Date) {
  const account = await db.prepare(
    "SELECT a.*, w.anchor_ms, w.bonus FROM accounts a JOIN wallets w ON w.id = a.wallet_id WHERE a.id = ?1",
  ).bind(id).first<Account>();
  if (!account) return null;
  const nowMs = now.getTime();
  const [weeks, runs, moves, purchases, packs, feedback, changes, today] = await db.batch([
    db.prepare("SELECT * FROM periods WHERE wallet_id = ?1 ORDER BY start_ms DESC LIMIT 8").bind(account.wallet_id),
    db.prepare(`SELECT * FROM runs WHERE account_id = ?1 ORDER BY created_at DESC LIMIT ${PAGE}`).bind(id),
    db.prepare("SELECT * FROM adjust WHERE wallet_id = ?1 ORDER BY id DESC LIMIT 50").bind(account.wallet_id),
    db.prepare("SELECT * FROM purchases WHERE account_id = ?1 ORDER BY purchase_date DESC").bind(id),
    db.prepare("SELECT * FROM packs WHERE account_id = ?1 ORDER BY redeemed_at DESC").bind(id),
    db.prepare("SELECT id, note, created_at FROM feedback WHERE account_id = ?1 ORDER BY id DESC").bind(id),
    db.prepare("SELECT * FROM admin_changes WHERE kind = 'account' AND key = ?1 ORDER BY id DESC LIMIT 20").bind(id),
    db.prepare(
      `SELECT count(*) AS runs, coalesce(sum(cost_usd), 0) AS cost,
              (SELECT count(*) FROM calls WHERE account_id = ?1 AND day = ?2 AND kind = 'search' AND run_id IS NULL) AS byok
         FROM runs WHERE account_id = ?1 AND day = ?2`,
    ).bind(id, now.toISOString().slice(0, 10)),
  ]);
  const periods = weeks.results as any[];
  const week = periods.find((row) => row.start_ms <= nowMs && row.end_ms > nowMs);
  const day = today.results[0] as { runs: number; cost: number; byok: number };

  const weekRows = periods.map((row) => [
    html`${time(new Date(row.start_ms).toISOString())} → ${time(new Date(row.end_ms).toISOString())}`,
    html`${row.plan}`,
    html`<span class="${row.used_points >= row.limit_points ? "bad" : ""}">${row.used_points.toFixed(1)} / ${count(row.limit_points)}</span>`,
  ]);
  const moveRows = (moves.results as any[]).map((move) => [
    html`${time(move.at)}`, html`${KIND[move.kind] ?? move.kind}`,
    html`${move.allowance ? (-move.allowance).toFixed(1) : ""}`, html`${move.bonus ? (-move.bonus).toFixed(1) : ""}`,
    move.run_id ? html`<a href="/runs/${move.run_id}">${short(move.run_id)}</a>` : html``,
    html`<div class="wrap">${move.kind === "grant" || move.kind === "reset" ? move.note ?? "" : ""}</div>`,
  ]);
  const purchaseRows = (purchases.results as any[]).map((p) => [
    html`${p.product_id}`, html`${p.environment}`, html`${time(p.purchase_date)}`, html`${time(p.expires_at)}`,
    html`<span class="bad">${p.revoked_at ? `退款 ${time(p.revoked_at)}` : ""}</span>`, html`${p.original_transaction_id}`,
  ]);
  const packRows = (packs.results as any[]).map((p) => [
    html`${time(p.redeemed_at)}`, html`${p.environment === "test" ? "测试包" : p.environment}`, html`${count(p.points)}`,
    html`<span class="bad">${p.revoked_at ? `退款 ${time(p.revoked_at)}` : ""}</span>`, html`${p.transaction_id}`,
  ]);
  const reports = (feedback.results as any[]).map((f) => [html`<a href="/feedback/${f.id}">${time(f.created_at)}</a>`, html`<div class="wrap">${f.note ?? ""}</div>`]);
  const changeRows = (changes.results as any[]).map((c) => [
    html`${time(c.changed_at)}`, html`${String(c.old_value ?? "–")} → ${String(c.new_value ?? "–")}`, html`<div class="wrap">${c.note ?? ""}</div>`,
  ]);

  const action = (name: string, label: string, fields: unknown, danger = false) =>
    html`<form class="filters" method="post" action="/accounts/${encodeURIComponent(id)}/${name}">${fields}
      <input name="note" aria-label="${label}的原因" placeholder="原因（必填）" required maxlength="300" size="28"><button${danger ? html` class="danger"` : ""}>${label}</button></form>`;
  const error = url.searchParams.get("error");
  const saved = url.searchParams.get("saved");

  return page(`账户 ${short(id)}`, html`
    ${error ? html`<div class="note">没做成：${error}</div>` : saved ? html`<p class="notice" role="status">${saved}</p>` : ""}
    <p class="muted">${environmentLabel(account.environment)} · ${id} · 首次 ${time(account.created_at)} · 最近 ${time(account.seen_at)}</p>
    <div class="cards">
      <div class="card">套餐<b>${account.plan}</b><span class="muted">${account.allowance_override !== null ? `额度改成每期 ${count(account.allowance_override)}` : "按规则"}</span></div>
      <div class="card">这一期<b>${week ? percent(week.limit_points - week.used_points, week.limit_points) : "–"}</b>
        <span class="muted">${week ? `剩下 · 用了 ${week.used_points.toFixed(1)} / ${count(week.limit_points)} · ${time(new Date(week.end_ms).toISOString())} 恢复` : "这期还没用"}</span></div>
      <div class="card">加油包<b>${account.bonus.toFixed(0)}</b><span class="muted">积分</span></div>
      <div class="card">今天<b>${count(day.runs)} 次</b><span class="muted">${money(day.cost, 3)} · 自带模型联网 ${count(day.byok)}</span></div>
      ${account.blocked_at ? html`<div class="card">已封禁<b class="bad">${time(account.blocked_at)}</b></div>` : ""}
    </div>
    <details><summary>管理账户</summary>
    ${action("grant", "赠送积分", html`<input aria-label="赠送积分数" name="points" type="number" min="1" max="100000" step="1" placeholder="积分" required>`)}
    ${action("reset", "重置这一期", html``)}
    ${action("override", "改每期额度", html`<input aria-label="每期额度，留空恢复按规则" name="allowance" type="number" min="0" max="10000000" step="1" placeholder="留空恢复按规则" value="${account.allowance_override ?? ""}">`)}
    ${account.blocked_at ? action("unblock", "解除封禁", html``) : action("block", "封禁", html``, true)}
    <p class="muted">赠送的积分进加油包，这一期用完后再用；重置把这一期用掉的退回；封禁后不能开始新的运行和联网。</p></details>
    <h2>每期</h2>${table(["这一期", "套餐", "用了 / 额度"], weekRows, "还没有")}
    <h2>积分调整</h2>${table(["时间", "种类", "这一期 ±", "加油包 ±", "运行", "原因"], moveRows, "没有")}
    ${changeRows.length ? html`<h2>改动</h2>${table(["时间", "改动", "原因"], changeRows)}` : ""}
    <h2>Pro 购买</h2>${table(["产品", "环境", "购买", "到期", "", "原始交易"], purchaseRows, "没有")}
    <h2>加油包</h2>${table(["兑换", "种类", "积分", "", "交易"], packRows, "没有")}
    <h2>反馈</h2>${table(["时间", "备注"], reports, "没有")}
    <h2>最近的运行</h2>${table(RUN_HEAD.filter((h) => h !== "账户"), (runs.results as unknown as Run[]).map((row) => runRow(row, false)))}`, { path: "/accounts", env: account.environment });
}

/** One of the owner's actions on an account. Returns an error to show, or null. */
export async function accountAction(db: D1Database, id: string, action: string, form: FormData, now: Date): Promise<string | null> {
  const note = String(form.get("note") ?? "").trim().slice(0, 300);
  if (!note) return "要写原因";
  const account = await db.prepare("SELECT * FROM accounts WHERE id = ?1").bind(id).first<{ wallet_id: string; allowance_override: number | null; blocked_at: string | null }>();
  if (!account) return "没有这个账户";
  const at = now.toISOString();
  const nowMs = now.getTime();
  const log = (old: unknown, value: unknown) =>
    db.prepare("INSERT INTO admin_changes (kind, key, old_value, new_value, note) VALUES ('account', ?1, ?2, ?3, ?4)")
      .bind(id, old ?? null, value ?? null, note);

  if (action === "grant") {
    const points = Number(form.get("points"));
    if (!Number.isInteger(points) || points < 1 || points > 100_000) return "积分要是 1 到 100000 的整数";
    await db.prepare("INSERT INTO adjust (wallet_id, kind, bonus, note, at) VALUES (?1, 'grant', ?2, ?3, ?4)")
      .bind(account.wallet_id, -points, note, at).run();
    return null;
  }
  if (action === "reset") {
    const row = await db.prepare(
      `INSERT INTO adjust (wallet_id, period_id, kind, allowance, note, at)
       SELECT wallet_id, id, 'reset', -used_points, ?2, ?3 FROM periods
        WHERE wallet_id = ?1 AND start_ms <= ?4 AND end_ms > ?4 AND used_points > 0
       RETURNING id`,
    ).bind(account.wallet_id, note, at, nowMs).first();
    return row ? null : "这一期还没用过积分";
  }
  if (action === "override") {
    const text = String(form.get("allowance") ?? "").trim();
    const allowance = text === "" ? null : Number(text);
    if (allowance !== null && (!Number.isInteger(allowance) || allowance < 0 || allowance > 10_000_000)) return "每期额度要是非负整数，或留空";
    if (allowance === account.allowance_override) return null;
    await db.batch([
      db.prepare("UPDATE accounts SET allowance_override = ?2 WHERE id = ?1").bind(id, allowance),
      db.prepare(`UPDATE periods SET limit_points = ${LIMIT_OF_PERIOD} WHERE wallet_id = ?1 AND end_ms > ?2`).bind(account.wallet_id, nowMs),
      log(account.allowance_override === null ? "按规则" : `每期 ${account.allowance_override}`, allowance === null ? "按规则" : `每期 ${allowance}`),
    ]);
    return null;
  }
  if (action === "block" || action === "unblock") {
    const blocked = action === "block";
    if (blocked === (account.blocked_at !== null)) return null;
    await db.batch([
      db.prepare("UPDATE accounts SET blocked_at = ?2 WHERE id = ?1").bind(id, blocked ? at : null),
      log(blocked ? "正常" : "封禁", blocked ? "封禁" : "正常"),
    ]);
    return null;
  }
  return "没有这个操作";
}

export const ACTION_DONE: Record<string, string> = {
  grant: "已赠送", reset: "这一期已重置", override: "每期额度已改", block: "已封禁", unblock: "已解除封禁",
};
