// One secret, ASK_STATE_KEY (base64 of 32 random bytes), keys both the encrypted question state and the App Attest
// challenges, through HKDF with a different label each. Rotating it invalidates states and challenges in flight.
import { fromBase64, utf8 } from "./bytes.ts";

export interface Keys {
  state: CryptoKey;
  challenge: CryptoKey;
}

const derived = new Map<string, Promise<Keys>>();

export function deriveKeys(secret: string): Promise<Keys> {
  let keys = derived.get(secret);
  if (!keys) {
    keys = derive(secret);
    derived.set(secret, keys);
    keys.catch(() => derived.delete(secret));
  }
  return keys;
}

async function derive(secret: string): Promise<Keys> {
  const bytes = fromBase64(secret.trim());
  if (bytes.length !== 32) throw new Error("ASK_STATE_KEY must be 32 bytes, base64");
  const master = await crypto.subtle.importKey("raw", bytes, "HKDF", false, ["deriveKey"]);
  const label = (info: string) => ({ name: "HKDF", hash: "SHA-256", salt: new Uint8Array(32), info: utf8(info) });
  return {
    state: await crypto.subtle.deriveKey(label("snuffle ask state v1"), master, { name: "AES-GCM", length: 256 }, false, [
      "encrypt",
      "decrypt",
    ]),
    challenge: await crypto.subtle.deriveKey(
      label("snuffle attest challenge v1"),
      master,
      { name: "HMAC", hash: "SHA-256", length: 256 },
      false,
      ["sign", "verify"],
    ),
  };
}
