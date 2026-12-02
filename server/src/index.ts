// snuffle.ai: static assets for the site, and the ask API under /api (the only paths that reach this code).
import { type AppEnv, liveDeps } from "./deps.ts";
import { route } from "./routes.ts";

export default {
  async fetch(request, env, ctx): Promise<Response> {
    if (new URL(request.url).pathname.startsWith("/api/")) return route(request, liveDeps(env, ctx));
    return env.ASSETS.fetch(request);
  },
} satisfies ExportedHandler<AppEnv>;
