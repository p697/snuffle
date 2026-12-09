// snuffle.ai: static assets for the site, and the Stripe OAuth and Ask endpoints under /api (the only paths that reach this code).
import { liveDeps } from "./deps.ts";
import { storeKitNotification } from "./storekit-notifications.ts";
import { stripeOAuth } from "./stripe.ts";
import { route } from "./routes.ts";

export default {
  async fetch(request, env, ctx): Promise<Response> {
    const path = new URL(request.url).pathname;
    if (path === "/api/v1/storekit/notifications") return storeKitNotification(request, liveDeps(env, ctx));
    if (path === "/api/v1/stripe/oauth") return stripeOAuth(request, env);
    if (path.startsWith("/api/")) return route(request, liveDeps(env, ctx));
    return env.ASSETS.fetch(request);
  },
} satisfies ExportedHandler<Env>;
