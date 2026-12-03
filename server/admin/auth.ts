// Signing in: the owner asks for a link, it is emailed to ADMIN_EMAIL (the only address that can receive one), and
// opening it starts a session cookie signed with ADMIN_SESSION_KEY. Rotating that secret signs everyone out.

const COOKIE = "__Host-snuffle-admin";
const SESSION_MS = 14 * 86_400_000;
const LINK_MS = 15 * 60_000;
/** Anyone can ask for a link, so asking is capped: 3 in any 15 minutes, 20 a day. */
const LINKS_PER_WINDOW = 3;
const LINKS_PER_DAY = 20;

const encoder = new TextEncoder();

function base64url(bytes: ArrayBuffer | Uint8Array): string {
  const view = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
  return btoa(String.fromCharCode(...view)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

async function sha256(text: string) {
  return base64url(await crypto.subtle.digest("SHA-256", encoder.encode(text)));
}

/** Without a session key of 32+ characters nobody can sign in, so no link is sent either. */
export const canSignIn = (secret: string | undefined): secret is string => (secret?.length ?? 0) >= 32;

async function sessionKey(secret: string | undefined): Promise<CryptoKey | null> {
  if (!canSignIn(secret)) return null;
  return crypto.subtle.importKey("raw", encoder.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign", "verify"]);
}

/** The cookie that keeps the owner signed in until `now` + 14 days. */
export async function startSession(secret: string | undefined, now: Date): Promise<string | null> {
  const key = await sessionKey(secret);
  if (!key) return null;
  const expires = now.getTime() + SESSION_MS;
  const signature = base64url(await crypto.subtle.sign("HMAC", key, encoder.encode(`session:${expires}`)));
  return `${COOKIE}=${expires}.${signature}; Path=/; Max-Age=${SESSION_MS / 1000}; HttpOnly; Secure; SameSite=Strict`;
}

export const endSession = `${COOKIE}=; Path=/; Max-Age=0; HttpOnly; Secure; SameSite=Strict`;

export async function signedIn(request: Request, secret: string | undefined, now: Date): Promise<boolean> {
  const cookie = (request.headers.get("cookie") ?? "").split(/;\s*/).find((part) => part.startsWith(`${COOKIE}=`));
  const match = cookie?.slice(COOKIE.length + 1).match(/^(\d{13})\.([A-Za-z0-9_-]{43})$/);
  if (!match || Number(match[1]) <= now.getTime()) return false;
  const key = await sessionKey(secret);
  if (!key) return false;
  const signature = Uint8Array.from(atob(match[2].replace(/-/g, "+").replace(/_/g, "/") + "="), (c) => c.charCodeAt(0));
  return crypto.subtle.verify("HMAC", key, signature, encoder.encode(`session:${match[1]}`));
}

/** A new single-use link token, or null when too many were asked for. Only its hash is stored. */
export async function createLink(db: D1Database, now: Date): Promise<string | null> {
  const token = base64url(crypto.getRandomValues(new Uint8Array(32)));
  const row = await db.prepare(
    `INSERT INTO admin_links (id, expires_at)
     SELECT ?1, ?2
      WHERE (SELECT count(*) FROM admin_links WHERE expires_at > ?3) < ${LINKS_PER_WINDOW}
        AND (SELECT count(*) FROM admin_links WHERE expires_at > ?4) < ${LINKS_PER_DAY}
     RETURNING id`,
  ).bind(
    await sha256(token),
    new Date(now.getTime() + LINK_MS).toISOString(),
    now.toISOString(),
    new Date(now.getTime() - 86_400_000 + LINK_MS).toISOString(),
  ).first();
  return row ? token : null;
}

/** Uses a link once, within its 15 minutes. */
export async function useLink(db: D1Database, token: string, now: Date): Promise<boolean> {
  if (!/^[A-Za-z0-9_-]{43}$/.test(token)) return false;
  const row = await db.prepare(
    `UPDATE admin_links SET used_at = ?2 WHERE id = ?1 AND used_at IS NULL AND expires_at > ?2 RETURNING id`,
  ).bind(await sha256(token), now.toISOString()).first();
  return row !== null;
}

/** Forms post only from these pages: the browser's Origin must be the admin's own. */
export function sameOrigin(request: Request): boolean {
  return request.headers.get("origin") === new URL(request.url).origin;
}
