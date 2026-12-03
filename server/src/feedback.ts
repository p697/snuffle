// POST /api/v1/ask/feedback: an answer the person chose to send, with their note. The transcript is the only
// question text the server keeps; the admin Worker deletes it after 30 days.
import { identify } from "./account.ts";
import type { Deps } from "./deps.ts";
import { ApiError } from "./http.ts";
import { type Caller, parseFeedback, parseJson } from "./request.ts";
import type { Config } from "./store.ts";

export async function handleFeedback(caller: Caller, body: Uint8Array, config: Config, deps: Deps): Promise<Response> {
  const request = parseFeedback(parseJson(body));
  const { accountId } = await identify(request, caller, deps);
  const kept = await deps.store.addFeedback({ accountId, ...request, now: deps.now(), daily: config.feedback_daily });
  deps.log({ event: "feedback", result: kept ? "kept" : "limit", note: request.note !== null, bytes: request.transcript.length });
  if (!kept) throw new ApiError("busy", "too much feedback today");
  return new Response(null, { status: 204 });
}
