// ASK_CHALLENGE_KEY (base64 of 32 random bytes) keys the App Attest challenges through HKDF. Rotating it only
// invalidates challenges in flight.
import { fromBase64, utf8 } from "./bytes.ts";

const derived = new Map<string, Promise<CryptoKey>>();

export function challengeKey(secret: string): Promise<CryptoKey> {
  let key = derived.get(secret);
  if (!key) {
    key = derive(secret);
    derived.set(secret, key);
    key.catch(() => derived.delete(secret));
  }
  return key;
}

async function derive(secret: string): Promise<CryptoKey> {
  const bytes = fromBase64(secret.trim());
  if (bytes.length !== 32) throw new Error("ASK_CHALLENGE_KEY must be 32 bytes, base64");
  const master = await crypto.subtle.importKey("raw", bytes, "HKDF", false, ["deriveKey"]);
  return crypto.subtle.deriveKey(
    { name: "HKDF", hash: "SHA-256", salt: new Uint8Array(32), info: utf8("snuffle attest challenge v1") },
    master,
    { name: "HMAC", hash: "SHA-256", length: 256 },
    false,
    ["sign", "verify"],
  );
}
