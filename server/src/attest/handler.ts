// POST /api/v1/attest/challenge and /api/v1/attest, and the assertion check every ask request passes when
// ASK_REQUIRE_ATTEST is on.
import { fromBase64, toBase64, utf8 } from "../bytes.ts";
import type { Deps } from "../deps.ts";
import { ApiError, json } from "../http.ts";
import { type Caller, parseAttest, parseJson } from "../request.ts";
import { AttestError, verifyAssertion, verifyAttestation } from "./appattest.ts";
import { checkChallenge, issueChallenge } from "./challenge.ts";

const attestFailure = (message: string) => new ApiError("attest", message);

async function challengeKey(deps: Deps): Promise<CryptoKey> {
  const keys = await deps.keys();
  if (!keys) throw new ApiError("unavailable", "the server is not configured");
  return keys.challenge;
}

export async function handleChallenge(caller: Caller, deps: Deps): Promise<Response> {
  const challenge = await issueChallenge(await challengeKey(deps), caller.installId, deps.now().getTime());
  return json(200, { challenge });
}

export async function handleAttest(caller: Caller, body: Uint8Array, deps: Deps): Promise<Response> {
  const request = parseAttest(parseJson(body));
  const now = deps.now();
  if (!(await checkChallenge(await challengeKey(deps), request.challenge, caller.installId, now.getTime()))) {
    throw attestFailure("challenge expired or not issued to this install");
  }
  let keyId: Uint8Array, attestation: Uint8Array;
  try {
    keyId = fromBase64(request.keyId);
    attestation = fromBase64(request.attestation);
  } catch {
    throw new ApiError("invalid", "keyId and attestation must be base64");
  }
  try {
    const attested = await verifyAttestation({
      attestation,
      keyId,
      clientData: utf8(request.challenge),
      appId: deps.appId,
      now,
      root: deps.attestRoot,
    });
    await deps.store.saveKey(caller.installId, toBase64(keyId), toBase64(attested.publicKey), attested.environment, now);
    deps.log({ event: "attest", result: "ok", environment: attested.environment });
    return new Response(null, { status: 204 });
  } catch (error) {
    if (!(error instanceof AttestError)) throw error;
    deps.log({ event: "attest", result: "refused", reason: error.message });
    throw attestFailure(error.message);
  }
}

/** Checks the request's assertion over its exact body and stores the new counter. Throws 403 `attest` otherwise. */
export async function checkAssertion(caller: Caller, body: Uint8Array, deps: Deps): Promise<void> {
  if (!caller.keyId || !caller.assertion) throw attestFailure("App Attest assertion required");
  const stored = await deps.store.key(caller.installId);
  let keyId: string, assertion: Uint8Array;
  try {
    keyId = toBase64(fromBase64(caller.keyId));
    assertion = fromBase64(caller.assertion);
  } catch {
    throw attestFailure("unreadable assertion headers");
  }
  if (!stored || stored.key_id !== keyId) throw attestFailure("no attested key for this install");
  let counter: number;
  try {
    counter = await verifyAssertion({
      assertion,
      clientData: body,
      publicKey: fromBase64(stored.public_key),
      appId: deps.appId,
      counter: stored.counter,
    });
  } catch (error) {
    if (!(error instanceof AttestError)) throw error;
    deps.log({ event: "assertion", result: "refused", reason: error.message });
    throw attestFailure(error.message);
  }
  if (!(await deps.store.advanceCounter(caller.installId, keyId, counter, deps.now()))) {
    throw attestFailure("assertion replayed");
  }
}
