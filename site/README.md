# snuffle.ai

Static files only, served by a Cloudflare Worker with no code (`wrangler.jsonc`): the home page, privacy policy,
terms, and what the PostHog OAuth sign-in needs (`oauth/posthog-client.json`, the `oauth/posthog` https redirect,
and `.well-known/apple-app-site-association` that hands it back to the app). Headers are in `public/_headers`.

```bash
cd site
pnpm install
pnpm run check   # bundles the site the way a deploy would, without uploading
pnpm run dev     # serves it at http://localhost:8787
```

Deploys go through CI (`.github/workflows/deploy.yml`) on merge to `main`.
