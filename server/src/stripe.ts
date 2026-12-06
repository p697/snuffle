import { isObject, parseJson, readBody } from "./request.ts";

// Optional secret bindings arrive with the deployment. Never send the developer key to a device.
type StripeEnv = Pick<Env, "STRIPE_LIMIT"> & {
  STRIPE_LIVE_CLIENT_ID?: string;
  STRIPE_LIVE_KEY?: string;
  STRIPE_SANDBOX_KEY?: string;
};

function reply(status: number, body: unknown = {}): Response {
  return Response.json(body, { status, headers: { "Cache-Control": "no-store" } });
}

function opaque(value: unknown): value is string {
  return typeof value === "string" && /^[\x21-\x7e]{1,2048}$/.test(value);
}

// Deliberately outside Ask's router, storage, request logs and error reporting.
export async function stripeOAuth(request: Request, env: StripeEnv): Promise<Response> {
  const live = env.STRIPE_LIVE_KEY?.startsWith("rk_live_") ? env.STRIPE_LIVE_KEY : undefined;
  const sandbox = env.STRIPE_SANDBOX_KEY?.startsWith("rk_test_") ? env.STRIPE_SANDBOX_KEY : undefined;
  const client = env.STRIPE_LIVE_CLIENT_ID;
  const enabled = live && client && /^ca_[a-zA-Z0-9]+$/.test(client);
  if (new URL(request.url).search) return reply(400);
  if (request.method === "GET") return reply(200, { clientId: enabled ? client : null, sandbox: !!sandbox });
  if (request.method !== "POST") return reply(405);
  if (!sandbox && !live) return reply(503);
  if (request.headers.get("Content-Type")?.split(";")[0] !== "application/json") return reply(415);

  let body: Record<string, unknown>;
  try {
    body = parseJson(await readBody(request, 4096));
  } catch {
    return reply(400);
  }

  const { livemode, code, refresh_token } = body;
  if (typeof livemode !== "boolean" || Object.keys(body).length !== 2) return reply(400);
  const key = livemode ? live : sandbox;
  if (!key) return reply(503);

  let form: URLSearchParams;
  if (opaque(code) && code.startsWith("ac_")) {
    if (livemode && !enabled) return reply(503);
    form = new URLSearchParams({ grant_type: "authorization_code", code });
  } else if (opaque(refresh_token)) {
    form = new URLSearchParams({ grant_type: "refresh_token", refresh_token });
  } else {
    return reply(400);
  }

  try {
    const ip = request.headers.get("CF-Connecting-IP") ?? "local";
    if (!(await env.STRIPE_LIMIT.limit({ key: ip })).success) return reply(429);
    const response = await fetch("https://api.stripe.com/v1/oauth/token", {
      method: "POST",
      headers: { Authorization: "Basic " + btoa(key + ":") },
      body: form,
      redirect: "error",
      signal: AbortSignal.timeout(15_000),
    });
    if (response.status === 429) return reply(429);
    const result: unknown = await response.json();
    if (!isObject(result)) return reply(502);
    if (!response.ok) {
      const error = isObject(result.error) ? result.error.code : result.error;
      return reply(error === "invalid_grant" ? 401 : 502);
    }
    if (result.livemode !== livemode || result.scope !== "stripe_apps" || result.token_type !== "bearer" ||
        !opaque(result.access_token) || !opaque(result.refresh_token) ||
        !opaque(result.stripe_user_id) || !result.stripe_user_id.startsWith("acct_")) return reply(502);
    return reply(200, {
      livemode, account: result.stripe_user_id, access: result.access_token, refresh: result.refresh_token,
    });
  } catch {
    return reply(502);
  }
}
