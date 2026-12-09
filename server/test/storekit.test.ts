import * as x509 from "@peculiar/x509";
import { expect, it } from "vitest";
import { grantsPro, verifyAppTransaction, verifySignedTransaction } from "../src/storekit.ts";
import { APPLE_ROOT_CA_G3 } from "../src/apple-roots.ts";
import { b64url, makeChain, now, sign, yearly } from "./fixtures.ts";

it("a valid App Store transaction verifies and grants Pro", async () => {
  const chain = await makeChain();
  const transaction = await verifySignedTransaction(await sign(yearly, chain), {
    bundleId: "ai.snuffle.app",
    now,
    allowXcode: false,
    root: chain.root,
  });
  expect(transaction.originalTransactionId).toBe("2000000123");
  expect(grantsPro(transaction, now)).toBe(true);
  expect(grantsPro(transaction, new Date("2028-01-01T00:00:00Z"))).toBe(false);
});

it("tampering, foreign roots, missing markers and other apps are refused", async () => {
  const chain = await makeChain();
  const options = { bundleId: "ai.snuffle.app", now, allowXcode: false, root: chain.root };
  const jws = await sign(yearly, chain);

  const [header, , signature] = jws.split(".");
  const forged = `${header}.${
    b64url(new TextEncoder().encode(JSON.stringify({ ...yearly, productId: "ai.snuffle.pro.lifetime" })))
  }.${signature}`;
  await expect(verifySignedTransaction(forged, options)).rejects.toThrow(/signature/);

  await expect(verifySignedTransaction(jws, { ...options, root: new x509.X509Certificate(APPLE_ROOT_CA_G3) })).rejects.toThrow(/root/);

  const plain = await makeChain(false);
  const unmarked = await sign(yearly, plain);
  await expect(verifySignedTransaction(unmarked, { ...options, root: plain.root })).rejects.toThrow(/App Store certificates/);

  const otherApp = await sign({ ...yearly, bundleId: "com.other" }, chain);
  await expect(verifySignedTransaction(otherApp, options)).rejects.toThrow(/another app/);

  await expect(verifySignedTransaction(jws, { ...options, now: new Date("2031-01-01T00:00:00Z") })).rejects.toThrow(/validity/);
});

it("a free introductory offer is a trial; a paid one or a plain renewal is not", async () => {
  const chain = await makeChain();
  const options = { bundleId: "ai.snuffle.app", now, allowXcode: false, root: chain.root };
  const read = async (fields: Record<string, unknown>) => (await verifySignedTransaction(await sign({ ...yearly, ...fields }, chain), options)).trial;
  expect(await read({ offerType: 1, offerDiscountType: "FREE_TRIAL" })).toBe(true);
  expect(await read({ offerType: 1, price: 0 })).toBe(true);
  expect(await read({ offerType: 1, offerDiscountType: "PAY_AS_YOU_GO", price: 990 })).toBe(false);
  expect(await read({ offerType: 2, offerDiscountType: "FREE_TRIAL" })).toBe(false);
  expect(await read({})).toBe(false);
});

it("Xcode test transactions only pass where explicitly allowed", async () => {
  const chain = await makeChain(false);
  const jws = await sign({ ...yearly, environment: "Xcode" }, chain);
  await expect(verifySignedTransaction(jws, { bundleId: "ai.snuffle.app", now, allowXcode: false })).rejects.toThrow(/Xcode/);
  const transaction = await verifySignedTransaction(jws, { bundleId: "ai.snuffle.app", now, allowXcode: true });
  expect(transaction.environment).toBe("Xcode");
});

it("revoked or unknown products never grant Pro", () => {
  const base = {
    appTransactionId: "1",
    originalTransactionId: "1",
    transactionId: "1",
    bundleId: "ai.snuffle.app",
    environment: "Production",
    purchaseDate: now,
    expiresDate: null,
    revocationDate: null,
    refundMilli: 0,
    trial: false,
  };
  expect(grantsPro({ ...base, productId: "ai.snuffle.pro.lifetime" }, now)).toBe(true);
  expect(grantsPro({ ...base, productId: "ai.snuffle.pro.lifetime", revocationDate: now }, now)).toBe(false);
  expect(grantsPro({ ...base, productId: "ai.snuffle.coins" }, now)).toBe(false);
  expect(grantsPro({ ...base, productId: "ai.snuffle.pro.monthly" }, now)).toBe(false);
});

it("the AppTransaction names the account; a transaction cannot stand in for it", async () => {
  const chain = await makeChain();
  const options = { bundleId: "ai.snuffle.app", now, allowXcode: false, root: chain.root };
  const app = await sign({ bundleId: "ai.snuffle.app", appTransactionId: "705000000000001", receiptType: "Production" }, chain);
  expect(await verifyAppTransaction(app, options)).toEqual({ appTransactionId: "705000000000001", environment: "Production" });
  const transaction = await sign({ ...yearly, appTransactionId: "705000000000001" }, chain);
  await expect(verifyAppTransaction(transaction, options)).rejects.toThrow(/not an app transaction/);
  const xcode = await sign({ bundleId: "ai.snuffle.app", appTransactionId: "1", receiptType: "Xcode" }, await makeChain(false));
  await expect(verifyAppTransaction(xcode, options)).rejects.toThrow(/Xcode/);
});
