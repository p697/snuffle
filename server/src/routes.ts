// The API under /api: every endpoint is a POST carrying the install and build headers; the ask endpoints also
// carry an App Attest assertion when ASK_REQUIRE_ATTEST is on. Each request is logged as one line of metadata
// (Cloudflare's own invocation logs are off, so URLs and headers are not kept).
import { handleAccount, handleRate, handleStop, handleTestPack } from "./account.ts";
import { checkAssertion, handleAttest, handleChallenge } from "./attest/handler.ts";
import type { Deps } from "./deps.ts";
import { handleFeedback } from "./feedback.ts";
import { ApiError, fail, json } from "./http.ts";
import { handleModel } from "./relay/handler.ts";
import { type Caller, LIMITS, parseAccount, parseJson, parseRate, parseRun, parseSigned, readBody, readCaller } from "./request.ts";
import { handleSearch } from "./search.ts";
import type { Config } from "./store.ts";

type Handler = (caller: Caller, body: Uint8Array, config: Config, deps: Deps) => Promise<Response>;

/** Ask endpoints: attested when App Attest is required. */
const ASK: Record<string, Handler> = {
  "/api/v1/ask/account": async (caller, body, config, deps) =>
    json(200, await handleAccount(caller, parseAccount(parseJson(body)), config, deps)),
  "/api/v1/ask/test-pack": async (caller, body, config, deps) =>
    json(200, await handleTestPack(caller, parseSigned(parseJson(body)), config, deps)),
  "/api/v1/ask/model": handleModel,
  "/api/v1/ask/stop": async (caller, body, config, deps) =>
    json(200, await handleStop(caller, parseRun(parseJson(body)), config, deps)),
  "/api/v1/ask/rate": (caller, body, _config, deps) => handleRate(caller, parseRate(parseJson(body)), deps),
  "/api/v1/ask/search": handleSearch,
  "/api/v1/ask/feedback": handleFeedback,
};

const ROUTES: Record<string, Handler> = {
  "/api/v1/attest/challenge": (caller, _body, _config, deps) => handleChallenge(caller, deps),
  "/api/v1/attest": (caller, body, _config, deps) => handleAttest(caller, body, deps),
  ...Object.fromEntries(Object.entries(ASK).map(([path, handler]): [string, Handler] => [
    path,
    async (caller, body, config, deps) => {
      if (deps.requireAttest) await checkAssertion(caller, body, deps);
      return handler(caller, body, config, deps);
    },
  ])),
};

export async function route(request: Request, deps: Deps): Promise<Response> {
  const path = new URL(request.url).pathname;
  const started = Date.now();
  const handler = ROUTES[path];
  let build: number | null = null;
  let response: Response;
  if (!handler) response = fail("not_found", "no such endpoint");
  else if (request.method !== "POST") response = fail("method", "POST only");
  else {
    try {
      const caller = readCaller(request);
      build = caller.build;
      const config = await deps.store.config();
      if (caller.build < config.min_build) throw new ApiError("upgrade", "this build is too old");
      response = await handler(caller, await readBody(request, path === "/api/v1/ask/model" ? LIMITS.modelBody : LIMITS.body), config, deps);
    } catch (error) {
      if (error instanceof ApiError) response = fail(error.code, error.message, error.extra);
      else {
        console.error(`api: ${error instanceof Error ? error.stack : error}`);
        response = fail("unavailable", "something went wrong; try again later");
      }
    }
  }
  deps.log({ event: "request", path, status: response.status, ms: Date.now() - started, build });
  return response;
}
