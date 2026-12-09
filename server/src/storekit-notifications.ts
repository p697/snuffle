import type { Deps } from "./deps.ts";
import { ApiError, fail } from "./http.ts";
import { parseJson, readBody } from "./request.ts";
import { InvalidTransaction, PACK_PRODUCT, PRO_PRODUCTS, verifyRefundNotice } from "./storekit.ts";

/** Apple posts signed V2 envelopes directly, independent of an install, wallet refresh or App Attest. */
export async function storeKitNotification(request: Request, deps: Deps): Promise<Response> {
  if (request.method !== "POST") return fail("method", "POST only");
  try {
    const { signedPayload } = parseJson(await readBody(request, 128 * 1024));
    if (typeof signedPayload !== "string") throw new InvalidTransaction("missing signed payload");
    const notice = await verifyRefundNotice(signedPayload, deps.storeKit(deps.now()));
    if (notice && (notice.transaction.productId === PACK_PRODUCT || PRO_PRODUCTS.has(notice.transaction.productId))) {
      await deps.store.recordRefund(notice.transaction, notice.eventMs);
    }
    return new Response(null, { status: 200 });
  } catch (error) {
    if (error instanceof ApiError || error instanceof InvalidTransaction) return fail("invalid", "invalid notification");
    deps.log({ event: "storekit_notification", result: "failed" });
    return fail("unavailable", "try again later");
  }
}
