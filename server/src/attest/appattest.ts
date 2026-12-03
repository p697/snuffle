// App Attest, following Apple's "Validating apps that connect to your server": an attestation proves a key lives in
// the Secure Enclave of a genuine device running our app; each later request carries an assertion signed with it.
import { X509Certificate } from "@peculiar/x509";
import { APPLE_APP_ATTESTATION_ROOT_CA } from "../apple-roots.ts";
import { type Bytes, concat, sameBytes, sha256, utf8 } from "../bytes.ts";
import { type CborMap, type CborValue, decodeCbor, isCborMap } from "./cbor.ts";

const NONCE_OID = "1.2.840.113635.100.8.2";
const AAGUIDS = {
  production: concat(utf8("appattest"), new Uint8Array(7)),
  development: utf8("appattestdevelop"),
} as const;

export type AttestEnvironment = keyof typeof AAGUIDS;

export class AttestError extends Error {}

export interface AttestedKey {
  /** Uncompressed P-256 point (65 bytes). */
  publicKey: Bytes;
  environment: AttestEnvironment;
}

export interface AttestationInput {
  attestation: Uint8Array;
  /** The key id the app reports: SHA-256 of the public key. */
  keyId: Uint8Array;
  /** The bytes the app hashed into clientDataHash (the challenge, as UTF-8). */
  clientData: Uint8Array;
  /** Team id and bundle id, e.g. C8TM82D73W.ai.snuffle.app. */
  appId: string;
  now: Date;
  /** Test hook: a different trusted root. */
  root?: X509Certificate;
}

export async function verifyAttestation(input: AttestationInput): Promise<AttestedKey> {
  const object = decode(input.attestation);
  const statement = object.attStmt;
  const authData = object.authData;
  if (object.fmt !== "apple-appattest" || !isCborMap(statement) || !(authData instanceof Uint8Array)) {
    throw new AttestError("not an App Attest attestation");
  }
  const x5c = statement.x5c;
  if (!Array.isArray(x5c) || x5c.length < 2 || !x5c.every((der) => der instanceof Uint8Array)) {
    throw new AttestError("missing certificates");
  }

  // 1. The credential certificate chains to Apple's App Attestation root, and every link is valid now.
  let leaf: X509Certificate, intermediate: X509Certificate;
  try {
    [leaf, intermediate] = (x5c as Uint8Array[]).map((der) => new X509Certificate(der as Bytes));
  } catch {
    throw new AttestError("unreadable certificate");
  }
  const root = input.root ?? new X509Certificate(APPLE_APP_ATTESTATION_ROOT_CA);
  if (!(await intermediate.verify({ publicKey: root.publicKey, signatureOnly: true }))) {
    throw new AttestError("intermediate not signed by the App Attestation root");
  }
  if (!(await leaf.verify({ publicKey: intermediate.publicKey, signatureOnly: true }))) {
    throw new AttestError("credential certificate not signed by the intermediate");
  }
  const now = input.now.getTime();
  if (![leaf, intermediate, root].every((cert) => cert.notBefore.getTime() <= now && now <= cert.notAfter.getTime())) {
    throw new AttestError("certificate outside its validity period");
  }

  // 2–4. The certificate's nonce extension is SHA256(authData || SHA256(clientData)).
  const nonce = await sha256(concat(authData, await sha256(input.clientData)));
  const extension = leaf.getExtension(NONCE_OID);
  if (!extension || !sameBytes(nonceFromExtension(new Uint8Array(extension.value)), nonce)) {
    throw new AttestError("nonce does not match");
  }

  // 5. The key id is the hash of the certified public key.
  let publicKey: Bytes;
  try {
    const key = await leaf.publicKey.export({ name: "ECDSA", namedCurve: "P-256" }, ["verify"]);
    publicKey = new Uint8Array(await crypto.subtle.exportKey("raw", key) as ArrayBuffer) as Bytes;
  } catch {
    throw new AttestError("credential key is not P-256");
  }
  if (!sameBytes(await sha256(publicKey), input.keyId)) throw new AttestError("key id does not match the certificate");

  // 6–9. Authenticator data: our App ID, a fresh key (counter 0), App Attest's aaguid, and the same key id.
  const auth = parseAuthenticatorData(authData, true);
  if (!sameBytes(auth.rpIdHash, await sha256(utf8(input.appId)))) throw new AttestError("attested for another app");
  if (auth.counter !== 0) throw new AttestError("counter is not zero");
  const environment = (Object.keys(AAGUIDS) as AttestEnvironment[]).find((name) => sameBytes(AAGUIDS[name], auth.aaguid!));
  if (!environment) throw new AttestError("unexpected aaguid");
  if (!sameBytes(auth.credentialId!, input.keyId)) throw new AttestError("credential id does not match the key id");
  return { publicKey, environment };
}

export interface AssertionInput {
  assertion: Uint8Array;
  /** The exact request body the assertion signs. */
  clientData: Uint8Array;
  publicKey: Uint8Array;
  appId: string;
  /** The stored counter; the assertion's must be higher. */
  counter: number;
}

/** Verifies an assertion and returns its counter, which the caller must store. */
export async function verifyAssertion(input: AssertionInput): Promise<number> {
  const object = decode(input.assertion);
  const { signature, authenticatorData } = object;
  if (!(signature instanceof Uint8Array) || !(authenticatorData instanceof Uint8Array)) {
    throw new AttestError("not an App Attest assertion");
  }
  const nonce = await sha256(concat(authenticatorData, await sha256(input.clientData)));
  let valid = false;
  try {
    const key = await crypto.subtle.importKey(
      "raw",
      input.publicKey as Bytes,
      { name: "ECDSA", namedCurve: "P-256" },
      false,
      ["verify"],
    );
    valid = await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, key, derToRaw(signature, 32), nonce);
  } catch {
    valid = false;
  }
  if (!valid) throw new AttestError("bad signature");
  const auth = parseAuthenticatorData(authenticatorData, false);
  if (!sameBytes(auth.rpIdHash, await sha256(utf8(input.appId)))) throw new AttestError("asserted for another app");
  if (auth.counter <= input.counter) throw new AttestError("counter did not increase");
  return auth.counter;
}

function decode(bytes: Uint8Array): CborMap {
  let value: CborValue;
  try {
    value = decodeCbor(bytes);
  } catch {
    throw new AttestError("unreadable CBOR");
  }
  if (!isCborMap(value)) throw new AttestError("unexpected CBOR");
  return value;
}

interface AuthenticatorData {
  rpIdHash: Uint8Array;
  counter: number;
  aaguid?: Uint8Array;
  credentialId?: Uint8Array;
}

// rpIdHash (32) | flags (1) | counter (4, big-endian), then in an attestation aaguid (16) | credential id length (2) |
// credential id | key. Only an attestation reads past the counter: an iOS 27 assertion sets the attested-data flag
// too but carries an extensions map instead (the app's bundle version and a validation category).
function parseAuthenticatorData(bytes: Uint8Array, attestation: boolean): AuthenticatorData {
  if (bytes.length < 37) throw new AttestError("authenticator data too short");
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const data: AuthenticatorData = { rpIdHash: bytes.subarray(0, 32), counter: view.getUint32(33) };
  if (!attestation) return data;
  if (!(bytes[32] & 0x40) || bytes.length < 55) throw new AttestError("no attested credential data");
  const length = view.getUint16(53);
  if (bytes.length < 55 + length) throw new AttestError("credential id truncated");
  data.aaguid = bytes.subarray(37, 53);
  data.credentialId = bytes.subarray(55, 55 + length);
  return data;
}

// DER walking for the two shapes App Attest uses. Each returns the content of one tag-length-value.
function readTlv(bytes: Uint8Array, offset: number): { tag: number; start: number; end: number } {
  if (offset + 2 > bytes.length) throw new AttestError("truncated DER");
  const tag = bytes[offset];
  let length = bytes[offset + 1];
  let start = offset + 2;
  if (length & 0x80) {
    const count = length & 0x7f;
    if (count === 0 || count > 3 || start + count > bytes.length) throw new AttestError("bad DER length");
    length = 0;
    for (let index = 0; index < count; index++) length = (length << 8) | bytes[start + index];
    start += count;
  }
  if (start + length > bytes.length) throw new AttestError("truncated DER");
  return { tag, start, end: start + length };
}

/** The nonce extension is SEQUENCE { [1] EXPLICIT OCTET STRING }. */
function nonceFromExtension(der: Uint8Array): Uint8Array {
  const sequence = readTlv(der, 0);
  if (sequence.tag !== 0x30) throw new AttestError("bad nonce extension");
  for (let offset = sequence.start; offset < sequence.end;) {
    const element = readTlv(der, offset);
    if (element.tag === 0xa1) {
      const octets = readTlv(der, element.start);
      if (octets.tag !== 0x04) throw new AttestError("bad nonce extension");
      return der.subarray(octets.start, octets.end);
    }
    offset = element.end;
  }
  throw new AttestError("bad nonce extension");
}

/** App Attest signs in DER (SEQUENCE { INTEGER r, INTEGER s }); WebCrypto verifies raw r || s. */
export function derToRaw(der: Uint8Array, size: number): Bytes {
  const sequence = readTlv(der, 0);
  if (sequence.tag !== 0x30) throw new AttestError("bad signature encoding");
  const r = readTlv(der, sequence.start);
  const s = readTlv(der, r.end);
  if (r.tag !== 0x02 || s.tag !== 0x02) throw new AttestError("bad signature encoding");
  const out = new Uint8Array(new ArrayBuffer(size * 2));
  for (const [index, part] of [r, s].entries()) {
    let value = der.subarray(part.start, part.end);
    while (value.length > size && value[0] === 0) value = value.subarray(1);
    if (value.length > size) throw new AttestError("bad signature encoding");
    out.set(value, index * size + size - value.length);
  }
  return out;
}
