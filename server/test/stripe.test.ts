import { afterEach, expect, it, vi } from "vitest";
import { stripeOAuth } from "../src/stripe.ts";

const endpoint = "https://snuffle.ai/api/v1/stripe/oauth";
const env = {
  STRIPE_LIVE_KEY: "rk_live_fixture",
  STRIPE_LIVE_CLIENT_ID: "ca_fixture",
  STRIPE_SANDBOX_KEY: "rk_test_fixture",
  STRIPE_LIMIT: { limit: async () => ({ success: true }) },
};

function request(body: unknown) {
  return new Request(endpoint, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });
}

afterEach(() => vi.unstubAllGlobals());

it("offers only configured sign-in and rejects ambiguous or oversized grants before calling Stripe", async () => {
  const upstream = vi.fn();
  vi.stubGlobal("fetch", upstream);
  const off = { STRIPE_LIMIT: env.STRIPE_LIMIT };
  expect(await (await stripeOAuth(new Request(endpoint), off)).json()).toEqual({ clientId: null, sandbox: false });
  expect(await (await stripeOAuth(new Request(endpoint), env)).json()).toEqual({ clientId: "ca_fixture", sandbox: true });
  for (const fields of [{ code: "ac_test", refresh_token: "test" }, { code: "ac_" + "x".repeat(4096) }, { code: "other" }]) {
    expect((await stripeOAuth(request({ livemode: true, ...fields }), env)).status).toBe(400);
  }
  expect(upstream).not.toHaveBeenCalled();
});

it("separates grants by mode, forwards only OAuth fields and never echoes Stripe errors", async () => {
  const upstream = vi.fn(async () => Response.json({
    livemode: false, access_token: "access", refresh_token: "next", stripe_user_id: "acct_fixture",
    scope: "stripe_apps", token_type: "bearer", stripe_publishable_key: "unused",
  }));
  vi.stubGlobal("fetch", upstream);
  const refresh = await stripeOAuth(request({ livemode: false, refresh_token: "old" }), env);
  expect(refresh.headers.get("cache-control")).toBe("no-store");
  expect(await refresh.json()).toEqual({ livemode: false, access: "access", refresh: "next", account: "acct_fixture" });
  expect(upstream).toHaveBeenCalledWith("https://api.stripe.com/v1/oauth/token", expect.objectContaining({
    headers: { Authorization: "Basic " + btoa("rk_test_fixture:") },
    body: new URLSearchParams({ grant_type: "refresh_token", refresh_token: "old" }),
    redirect: "error",
  }));
  const exchange = () => stripeOAuth(request({ livemode: true, code: "ac_test" }), env);
  expect((await exchange()).status).toBe(502);
  upstream.mockResolvedValueOnce(Response.json({ error: "invalid_grant", error_description: "private" }, { status: 400 }));
  const refused = await exchange();
  expect(refused.status).toBe(401);
  expect(await refused.text()).toBe("{}");
});
