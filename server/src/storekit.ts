// Verifies the StoreKit 2 JWS the app sends: its AppTransaction (the account) and signed transactions (Pro, packs).
// The certificate chain in the header must end in Apple Root CA - G3, each link must be signed by the next,
// carry Apple's marker extensions and be valid now; then the JWS signature is checked with the leaf key.
import { X509Certificate } from "@peculiar/x509";
import { APPLE_ROOT_CA_G3 } from "./apple-roots.ts";
import { fromBase64, sameBytes } from "./bytes.ts";

const INTERMEDIATE_MARKER = "1.2.840.113635.100.6.2.1";
const LEAF_MARKER = "1.2.840.113635.100.6.11.1";

export interface SignedTransaction {
  appTransactionId: string;
  originalTransactionId: string;
  transactionId: string;
  productId: string;
  bundleId: string;
  environment: string;
  purchaseDate: Date;
  expiresDate: Date | null;
  revocationDate: Date | null;
  refundMilli: number;
  /** A subscription's free trial: an introductory offer (offerType 1) that is free. */
  trial: boolean;
}

export class InvalidTransaction extends Error {}

export interface VerifyOptions {
  bundleId: string;
  now: Date;
  /** Local StoreKit testing in Xcode signs with a certificate that does not chain to Apple. Never on in production. */
  allowXcode: boolean;
  /** Test hook: a different trusted root. */
  root?: X509Certificate;
}

function validAt(cert: X509Certificate, now: Date): boolean {
  return cert.notBefore.getTime() <= now.getTime() && now.getTime() <= cert.notAfter.getTime();
}

/** The app's AppTransaction: one per Apple Account and app, the same on every device. */
export interface AppTransaction {
  appTransactionId: string;
  environment: string;
}

/** Checks the JWS's chain and signature and returns its payload. The caller checks the bundle in the object it expects. */
async function verifiedPayload(jws: string, options: VerifyOptions): Promise<any> {
  const parts = jws.split(".");
  if (parts.length !== 3) throw new InvalidTransaction("not a JWS");
  let header: { alg?: string; x5c?: string[] };
  let payload: any;
  try {
    header = JSON.parse(new TextDecoder().decode(fromBase64(parts[0])));
    payload = JSON.parse(new TextDecoder().decode(fromBase64(parts[1])));
  } catch {
    throw new InvalidTransaction("unreadable JWS");
  }
  if (header.alg !== "ES256" || !Array.isArray(header.x5c) || header.x5c.length < 1) {
    throw new InvalidTransaction("unexpected JWS header");
  }

  let chain: X509Certificate[];
  try {
    chain = header.x5c.map((der) => new X509Certificate(der));
  } catch {
    throw new InvalidTransaction("unreadable certificate");
  }
  const leaf = chain[0];
  // Transactions name their environment `environment`, the AppTransaction `receiptType`.
  const xcode = (payload.environment ?? payload.receiptType) === "Xcode";
  if (xcode && !options.allowXcode) throw new InvalidTransaction("Xcode transactions are not accepted here");
  if (!xcode) {
    if (chain.length !== 3) throw new InvalidTransaction("expected a three-certificate chain");
    const [, intermediate, presentedRoot] = chain;
    const root = options.root ?? new X509Certificate(APPLE_ROOT_CA_G3);
    if (!sameBytes(presentedRoot.rawData, root.rawData)) {
      throw new InvalidTransaction("chain does not end in Apple's root");
    }
    if (!(await intermediate.verify({ publicKey: root.publicKey, signatureOnly: true }))) {
      throw new InvalidTransaction("intermediate not signed by the root");
    }
    if (!(await leaf.verify({ publicKey: intermediate.publicKey, signatureOnly: true }))) {
      throw new InvalidTransaction("leaf not signed by the intermediate");
    }
    if (!intermediate.getExtension(INTERMEDIATE_MARKER) || !leaf.getExtension(LEAF_MARKER)) {
      throw new InvalidTransaction("certificates are not App Store certificates");
    }
    if (![leaf, intermediate, root].every((cert) => validAt(cert, options.now))) {
      throw new InvalidTransaction("certificate outside its validity period");
    }
  }

  const key = await leaf.publicKey.export({ name: "ECDSA", namedCurve: "P-256" }, ["verify"]);
  const signed = new TextEncoder().encode(`${parts[0]}.${parts[1]}`);
  const valid = await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, key, fromBase64(parts[2]), signed);
  if (!valid) throw new InvalidTransaction("bad signature");

  return payload;
}

export async function verifyAppTransaction(jws: string, options: VerifyOptions): Promise<AppTransaction> {
  const payload = await verifiedPayload(jws, options);
  if (payload.bundleId !== options.bundleId) throw new InvalidTransaction("transaction is for another app");
  // Transactions carry the buyer's appTransactionId too; only the AppTransaction has a receiptType.
  if (typeof payload.appTransactionId !== "string" || !payload.appTransactionId || typeof payload.receiptType !== "string") {
    throw new InvalidTransaction("not an app transaction");
  }
  return { appTransactionId: payload.appTransactionId, environment: payload.receiptType };
}

export async function verifySignedTransaction(jws: string, options: VerifyOptions): Promise<SignedTransaction> {
  const payload = await verifiedPayload(jws, options);
  if (payload.bundleId !== options.bundleId) throw new InvalidTransaction("transaction is for another app");
  if (typeof payload.appTransactionId !== "string" || !payload.appTransactionId ||
      typeof payload.transactionId !== "string" || !payload.transactionId ||
      typeof payload.originalTransactionId !== "string" || !payload.originalTransactionId || typeof payload.productId !== "string") {
    throw new InvalidTransaction("transaction is missing fields");
  }
  const revocationDate = payload.revocationDate == null ? null : new Date(payload.revocationDate);
  const refundMilli = revocationDate ? payload.revocationPercentage ?? 100_000 : 0;
  if ((revocationDate && !Number.isFinite(revocationDate.getTime())) ||
      !Number.isInteger(refundMilli) || refundMilli < 0 || refundMilli > 100_000) {
    throw new InvalidTransaction("invalid revocation");
  }
  return {
    appTransactionId: payload.appTransactionId,
    originalTransactionId: payload.originalTransactionId,
    transactionId: payload.transactionId,
    productId: payload.productId,
    bundleId: payload.bundleId,
    environment: String(payload.environment ?? ""),
    purchaseDate: new Date(Number(payload.purchaseDate ?? 0)),
    expiresDate: payload.expiresDate ? new Date(Number(payload.expiresDate)) : null,
    revocationDate,
    refundMilli,
    // offerDiscountType names the kind of introductory offer (iOS 17.2+); older payloads only say the price was 0.
    trial: Number(payload.offerType) === 1
      && (payload.offerDiscountType === "FREE_TRIAL" || (payload.offerDiscountType === undefined && Number(payload.price) === 0)),
  };
}

/** The consumable that adds points (`prices.pack` in the rules). */
export const PACK_PRODUCT = "ai.snuffle.ask.pack";

export const PRO_PRODUCTS = new Set(["ai.snuffle.pro.monthly", "ai.snuffle.pro.yearly", "ai.snuffle.pro.lifetime"]);

/** Pro is active for an unrevoked lifetime purchase or an unrevoked subscription that has not expired. */
export function grantsPro(transaction: SignedTransaction, now: Date): boolean {
  if (!PRO_PRODUCTS.has(transaction.productId) || transaction.revocationDate) return false;
  if (transaction.productId === "ai.snuffle.pro.lifetime") return true;
  return transaction.expiresDate !== null && transaction.expiresDate.getTime() > now.getTime();
}

/** Only a verified Apple notification may undo a refund. Other notification types need no bookkeeping. */
export async function verifyRefundNotice(jws: string, options: VerifyOptions) {
  const strict = { ...options, allowXcode: false };
  const payload = await verifiedPayload(jws, strict);
  if (payload.version !== "2.0" || typeof payload.notificationType !== "string") throw new InvalidTransaction("not a V2 notice");
  const data = payload.data;
  if (data && (data.bundleId !== options.bundleId || !["Production", "Sandbox"].includes(data.environment))) {
    throw new InvalidTransaction("invalid notification destination");
  }
  if (!["REFUND", "REFUND_REVERSED", "REVOKE"].includes(payload.notificationType)) return null;
  if (typeof data?.signedTransactionInfo !== "string" || !Number.isSafeInteger(payload.signedDate) || payload.signedDate <= 0) {
    throw new InvalidTransaction("missing notification data");
  }
  const transaction = await verifySignedTransaction(data.signedTransactionInfo, strict);
  if (transaction.environment !== data.environment ||
      (transaction.revocationDate === null) !== (payload.notificationType === "REFUND_REVERSED")) {
    throw new InvalidTransaction("inconsistent refund");
  }
  return { transaction, eventMs: Number(payload.signedDate) };
}
