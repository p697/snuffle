// The API under /api: every endpoint is a POST carrying the install and build headers; the ask endpoints also
// carry an App Attest assertion when ASK_REQUIRE_ATTEST is on.
import { handleAccount, handleTestPack } from "./account.ts";
import { handleAsk, handleStop } from "./ask/handler.ts";
import { checkAssertion, handleAttest, handleChallenge } from "./attest/handler.ts";
import type { Deps } from "./deps.ts";
import { ApiError, fail, json } from "./http.ts";
import { type Caller, parseAccount, parseEntitlement, parseJson, parseStop, readBody, readCaller } from "./request.ts";
import type { Config } from "./store.ts";

type Handler = (caller: Caller, body: Uint8Array, config: Config, deps: Deps) => Promise<Response>;

const ROUTES: Record<string, Handler> = {
  "/api/v1/attest/challenge": (caller, _body, _config, deps) => handleChallenge(caller, deps),
  "/api/v1/attest": (caller, body, _config, deps) => handleAttest(caller, body, deps),
  "/api/v1/ask/account": async (caller, body, config, deps) => {
    await attested(caller, body, deps);
    return json(200, await handleAccount(caller.installId, parseAccount(parseJson(body)), config, deps));
  },
  "/api/v1/ask": async (caller, body, config, deps) => {
    await attested(caller, body, deps);
    return handleAsk(caller, body, config, deps);
  },
  "/api/v1/ask/stop": async (caller, body, config, deps) => {
    await attested(caller, body, deps);
    return json(200, await handleStop(caller.installId, parseStop(parseJson(body)), config, deps));
  },
  "/api/v1/ask/test-pack": async (caller, body, config, deps) => {
    await attested(caller, body, deps);
    return json(200, await handleTestPack(caller.installId, parseEntitlement(parseJson(body)), config, deps));
  },
};

async function attested(caller: Caller, body: Uint8Array, deps: Deps) {
  if (deps.requireAttest) await checkAssertion(caller, body, deps);
}

export async function route(request: Request, deps: Deps): Promise<Response> {
  const handler = ROUTES[new URL(request.url).pathname];
  if (!handler) return fail("not_found", "no such endpoint");
  if (request.method !== "POST") return fail("method", "POST only");
  try {
    const caller = readCaller(request);
    const config = await deps.store.config();
    if (caller.build < config.min_build) throw new ApiError("upgrade", "this build is too old");
    return await handler(caller, await readBody(request), config, deps);
  } catch (error) {
    if (error instanceof ApiError) return fail(error.code, error.message);
    console.error(`api: ${error instanceof Error ? error.stack : error}`);
    return fail("unavailable", "something went wrong; try again later");
  }
}
