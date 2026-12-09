// Signed App Store fixtures through the account and notification handlers against local D1.
import { env } from "cloudflare:test";
import { beforeAll, beforeEach, expect, it } from "vitest";
import { handleAccount, handleTestPack } from "../src/account.ts";
import { storeKitNotification } from "../src/storekit-notifications.ts";
import { PACK_PRODUCT } from "../src/storekit.ts";
import { harness, makeChain, now, purchaseOwner, resetDb, sign, yearly } from "./fixtures.ts";

let chain: Awaited<ReturnType<typeof makeChain>>;
beforeAll(async () => { chain = await makeChain(); });
const deps = harness(undefined, {
  installAccounts: false, now: () => now,
  storeKit: () => ({ bundleId: yearly.bundleId, now, allowXcode: false, root: chain.root }),
}).deps;
const config = () => deps.store.config();
const caller = { installId: "first-device", build: 300, keyId: null, assertion: null, signal: new AbortController().signal };
const signed = (fields: Record<string, unknown>) => sign(fields, chain);
const pack = { ...yearly, productId: PACK_PRODUCT, transactionId: "pack-1" };
const app = (receiptType: string, appTransactionId = purchaseOwner) => signed({ bundleId: yearly.bundleId, receiptType, appTransactionId });
async function read(appTransaction: string, entitlement: string | null, packs: string[], installId = caller.installId) {
  return handleAccount({ ...caller, installId }, { appTransaction, entitlement, packs, dayStart: null }, await config(), deps);
}
async function notice(type: string, fields: Record<string, unknown>, time: number, environment = "Production") {
  const data = { bundleId: yearly.bundleId, environment, signedTransactionInfo: await signed(fields) };
  const signedPayload = await signed({ version: "2.0", notificationType: type, data, signedDate: time });
  return storeKitNotification(new Request("https://snuffle.ai/api/v1/storekit/notifications", {
    method: "POST", body: JSON.stringify({ signedPayload }),
  }), deps);
}

beforeEach(resetDb);

it.each(["Production", "Sandbox"])("matches both signed proofs in %s and restores across installs", async (environment) => {
  const owner = await app(environment);
  const pro = await signed({ ...yearly, environment });
  const receipt = await signed({ ...pack, environment });
  const denied = { plan: "free", redeemed: [], credits: { bonus: 0 } };
  expect(await read(await app(environment, "other"), pro, [receipt])).toMatchObject(denied);
  const otherEnvironment = environment === "Sandbox" ? "Production" : "Sandbox";
  expect(await read(await app(otherEnvironment), pro, [receipt])).toMatchObject(denied);
  expect(await read(owner, await signed({ ...yearly, environment, appTransactionId: undefined }),
    [await signed({ ...pack, environment, appTransactionId: undefined })])).toMatchObject(denied);
  const granted = { plan: "pro", redeemed: [pack.transactionId], credits: { bonus: 1000 } };
  expect(await read(owner, pro, [receipt])).toMatchObject(granted);
  expect(await read(owner, pro, [receipt], "second-device")).toMatchObject(granted);
  const request = { appTransaction: owner, entitlement: pro, dayStart: null };
  if (environment === "Production") {
    await expect(handleTestPack(caller, request, await config(), deps)).rejects.toMatchObject({ code: "not_found" });
  } else {
    expect((await handleTestPack(caller, request, await config(), deps)).credits.bonus).toBe(2000);
  }
});

it("applies a finished pack's partial or full refund and its reversal exactly once", async () => {
  const owner = await app("Production");
  const bought = await signed(pack);
  const t = now.getTime();
  expect((await read(owner, null, [bought])).credits.bonus).toBe(1000);
  const partial = { ...pack, revocationDate: t, revocationPercentage: 25_000 };
  expect((await notice("REFUND", partial, t)).status).toBe(200);
  expect((await read(owner, null, [])).credits.bonus).toBe(750);
  const full = { ...pack, revocationDate: t + 1 };
  expect((await notice("REFUND", full, t + 1)).status).toBe(200);
  expect((await notice("REFUND", full, t + 1)).status).toBe(200);
  expect((await read(owner, null, [bought])).credits.bonus).toBe(0);
  expect((await notice("REFUND_REVERSED", pack, t + 2)).status).toBe(200);
  expect((await notice("REFUND", full, t + 1)).status).toBe(200);
  expect((await read(owner, null, [await signed(full)])).credits.bonus).toBe(1000);
  expect(await env.DB.prepare("SELECT count(*) FROM adjust").first("count(*)")).toBe(4);
});

it("honors a refund delivered before redemption, even for a previously signed Pro proof", async () => {
  const t = now.getTime();
  const owner = await app("Production");
  expect((await notice("REFUND", { ...pack, revocationDate: t }, t, "Sandbox")).status).toBe(400);
  expect((await read(owner, await signed(yearly), [])).plan).toBe("pro");
  for (const tx of [pack, yearly]) expect((await notice("REFUND", { ...tx, revocationDate: t }, t)).status).toBe(200);
  expect(await read(owner, await signed(yearly), [await signed(pack)])).toMatchObject({
    plan: "free", credits: { bonus: 0 }, redeemed: [pack.transactionId],
  });
  expect(await env.DB.prepare("SELECT revoked_at FROM purchases").first("revoked_at")).toBe(now.toISOString());
  expect((await notice("REFUND_REVERSED", yearly, t + 1)).status).toBe(200);
  expect((await read(owner, await signed(yearly), [])).plan).toBe("pro");
});
