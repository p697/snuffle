// Stateless App Attest challenges: a timestamp and an HMAC over it and the install id, so the server keeps nothing
// between handing one out and checking the attestation that uses it.
import { concat, fromBase64, toBase64Url, utf8 } from "../bytes.ts";

export const CHALLENGE_TTL_MS = 5 * 60_000;

function signed(stamp: Uint8Array, installId: string) {
  return concat(stamp, utf8(`attest:${installId}`));
}

export async function issueChallenge(key: CryptoKey, installId: string, now: number): Promise<string> {
  const stamp = new Uint8Array(8);
  new DataView(stamp.buffer).setBigUint64(0, BigInt(now));
  const mac = new Uint8Array(await crypto.subtle.sign("HMAC", key, signed(stamp, installId)));
  return toBase64Url(concat(stamp, mac));
}

export async function checkChallenge(key: CryptoKey, challenge: string, installId: string, now: number): Promise<boolean> {
  let bytes: Uint8Array;
  try {
    bytes = fromBase64(challenge);
  } catch {
    return false;
  }
  if (bytes.length !== 40) return false;
  const stamp = bytes.slice(0, 8);
  const issued = Number(new DataView(stamp.buffer).getBigUint64(0));
  // A little leeway for clock differences between Cloudflare locations.
  if (issued > now + 30_000 || now - issued > CHALLENGE_TTL_MS) return false;
  return crypto.subtle.verify("HMAC", key, bytes.slice(8), signed(stamp, installId));
}
