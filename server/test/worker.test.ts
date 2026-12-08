// The deployed shape: requests through the Worker's fetch handler, with the built site's assets and the local D1.
import { SELF } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { resetDb } from "./fixtures.ts";

const headers = { "content-type": "application/json", "x-snuffle-install": "0f1e2d3c-4b5a-4968-8776-655443322110", "x-snuffle-build": "1" };

beforeEach(resetDb);

describe("site", () => {
  it("serves the static pages and the PostHog client metadata", async () => {
    const home = await SELF.fetch("https://snuffle.ai/");
    expect(home.status).toBe(200);
    expect(await home.text()).toContain("Snuffle");

    const client = await SELF.fetch("https://snuffle.ai/oauth/posthog-client.json");
    expect(client.status).toBe(200);
    // Installed clients can reconnect with the original read grant even as Ask gains new capabilities.
    expect(await client.json()).toMatchObject({
      client_id: "https://snuffle.ai/oauth/posthog-client.json",
      "com.posthog": {
        scopes: ["user:read", "organization:read", "project:read", "query:read", "dashboard:read", "insight:read"],
        optional_scopes: expect.arrayContaining(["dashboard:write", "insight:write", "annotation:write", "project:write"]),
      },
    });

    expect((await SELF.fetch("https://snuffle.ai/no-such-page")).status).toBe(404);
  });
});

describe("API", () => {
  it("answers unknown paths and methods with JSON", async () => {
    const unknown = await SELF.fetch("https://snuffle.ai/api/v2/anything");
    expect(unknown.status).toBe(404);
    expect(await unknown.json()).toMatchObject({ code: "not_found" });
    const get = await SELF.fetch("https://snuffle.ai/api/v1/ask/model");
    expect(get.status).toBe(405);
  });

  it("hands out App Attest challenges", async () => {
    const response = await SELF.fetch("https://snuffle.ai/api/v1/attest/challenge", { method: "POST", headers, body: "{}" });
    expect(response.status).toBe(200);
    expect((await response.json<{ challenge: string }>()).challenge).toMatch(/^[\w-]{54}$/);
  });

  it("is unavailable for questions until the model's key is set", async () => {
    const response = await SELF.fetch("https://snuffle.ai/api/v1/ask/model", {
      method: "POST",
      headers,
      body: JSON.stringify({
        runId: "6b2b6e8a-0b4e-4f7a-9c1d-5e0b6b5d1a09", appTransaction: null, entitlement: null, protocol: "responses",
        request: { input: [] },
      }),
    });
    expect(response.status).toBe(503);
    expect(await response.json()).toMatchObject({ code: "unavailable" });
  });
});
