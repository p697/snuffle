// App Attest against a synthetic chain shaped like Apple's: attestation, assertions, the stateless challenge.
import { describe, expect, it } from "vitest";
import { AttestError, derToRaw, verifyAssertion, verifyAttestation } from "../src/attest/appattest.ts";
import { decodeCbor } from "../src/attest/cbor.ts";
import { checkChallenge, issueChallenge } from "../src/attest/challenge.ts";
import { utf8 } from "../src/bytes.ts";
import { deriveKeys } from "../src/keys.ts";
import { APP_ID, assertion, attest, cbor, makeAttestChain, now } from "./fixtures.ts";

const chain = await makeAttestChain();
const challenge = "c2FtcGxlLWNoYWxsZW5nZQ";

function verify(attestation: Uint8Array, keyId: Uint8Array, overrides: Partial<Parameters<typeof verifyAttestation>[0]> = {}) {
  return verifyAttestation({ attestation, keyId, clientData: utf8(challenge), appId: APP_ID, now, root: chain.root, ...overrides });
}

describe("CBOR", () => {
  it("decodes what App Attest sends and refuses what it does not", () => {
    expect(decodeCbor(cbor({ a: 1, b: -2, c: "x", d: new Uint8Array([7]), e: [1, 2], f: 1000, g: 70000 }))).toEqual({
      a: 1, b: -2, c: "x", d: new Uint8Array([7]), e: [1, 2], f: 1000, g: 70000,
    });
    expect(() => decodeCbor(new Uint8Array([0x5f]))).toThrow(/indefinite/); // indefinite byte string
    expect(() => decodeCbor(new Uint8Array([0x44, 1, 2]))).toThrow(/truncated/);
    expect(() => decodeCbor(new Uint8Array([0x9a, 0xff, 0xff, 0xff, 0xff]))).toThrow(/truncated/); // absurd array length
    expect(() => decodeCbor(new Uint8Array([0x01, 0x02]))).toThrow(/trailing/);
    expect(() => decodeCbor(new Uint8Array([0xf9, 0, 0]))).toThrow(/float/);
  });
});

describe("attestation", () => {
  it("accepts a development key and a production key, and reports which", async () => {
    const development = await attest(chain, { challenge });
    const key = await verify(development.attestation, development.keyId);
    expect(key.environment).toBe("development");
    expect(key.publicKey.length).toBe(65);

    const production = await attest(chain, { challenge, aaguid: "appattest" });
    expect((await verify(production.attestation, production.keyId)).environment).toBe("production");
  });

  it("refuses a wrong nonce, another app, a used key, a foreign root and a mismatched key id", async () => {
    const wrongNonce = await attest(chain, { challenge, nonceChallenge: "another" });
    await expect(verify(wrongNonce.attestation, wrongNonce.keyId)).rejects.toThrow(/nonce/);

    const otherApp = await attest(chain, { challenge, appId: "ABCDE12345.com.other" });
    await expect(verify(otherApp.attestation, otherApp.keyId)).rejects.toThrow(/another app/);

    const counted = await attest(chain, { challenge, counter: 3 });
    await expect(verify(counted.attestation, counted.keyId)).rejects.toThrow(/counter/);

    const unknownAaguid = await attest(chain, { challenge, aaguid: "somethingelse" });
    await expect(verify(unknownAaguid.attestation, unknownAaguid.keyId)).rejects.toThrow(/aaguid/);

    const good = await attest(chain, { challenge });
    const foreign = await makeAttestChain();
    await expect(verify(good.attestation, good.keyId, { root: foreign.root })).rejects.toThrow(/root/);
    // Without a test root, the real Apple root is used, which never signed this chain.
    await expect(verify(good.attestation, good.keyId, { root: undefined })).rejects.toThrow(AttestError);
    await expect(verify(good.attestation, new Uint8Array(32))).rejects.toThrow(/key id/);
    await expect(verify(good.attestation, good.keyId, { clientData: utf8("other challenge") })).rejects.toThrow(/nonce/);
    await expect(verify(good.attestation, good.keyId, { now: new Date("2031-01-01T00:00:00Z") })).rejects.toThrow(/validity/);
    await expect(verify(new Uint8Array([1, 2, 3]), good.keyId)).rejects.toThrow(/CBOR/);
  });
});

describe("assertions", () => {
  it("verify over the exact body, and the counter must increase", async () => {
    const { attestation, keyId, credential } = await attest(chain, { challenge });
    const { publicKey } = await verify(attestation, keyId);
    const body = utf8('{"entitlement":null}');
    const input = (assertionBytes: Uint8Array, overrides = {}) =>
      verifyAssertion({ assertion: assertionBytes, clientData: body, publicKey, appId: APP_ID, counter: 1, ...overrides });

    expect(await input(await assertion(credential, body, 2))).toBe(2);
    await expect(input(await assertion(credential, body, 1))).rejects.toThrow(/counter/); // replayed
    await expect(input(await assertion(credential, utf8("{}"), 5))).rejects.toThrow(/signature/); // other body
    await expect(input(await assertion(credential, body, 5, "ABCDE12345.com.other"))).rejects.toThrow(/another app/);
    const stranger = await attest(chain, { challenge });
    await expect(input(await assertion(stranger.credential, body, 5))).rejects.toThrow(/signature/);
  });

  it("converts DER signatures with and without leading zero bytes", () => {
    const der = new Uint8Array([0x30, 0x08, 0x02, 0x02, 0x00, 0x80, 0x02, 0x02, 0x01, 0x02]);
    const raw = derToRaw(der, 4);
    expect([...raw]).toEqual([0, 0, 0, 0x80, 0, 0, 1, 2]);
  });
});

describe("challenges", () => {
  it("are bound to the install and expire after five minutes", async () => {
    const { challenge: key } = await deriveKeys("AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=");
    const install = "0f1e2d3c-4b5a-4968-8776-655443322110";
    const issued = await issueChallenge(key, install, now.getTime());
    expect(await checkChallenge(key, issued, install, now.getTime() + 60_000)).toBe(true);
    expect(await checkChallenge(key, issued, "00000000-0000-4000-8000-000000000000", now.getTime())).toBe(false);
    expect(await checkChallenge(key, issued, install, now.getTime() + 5 * 60_000 + 1)).toBe(false);
    expect(await checkChallenge(key, `${issued.slice(0, -2)}AA`, install, now.getTime())).toBe(false);
    expect(await checkChallenge(key, "not base64!", install, now.getTime())).toBe(false);
  });
});
