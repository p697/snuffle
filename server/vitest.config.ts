import { cloudflareTest, readD1Migrations } from "@cloudflare/vitest-plugin";
import { defineConfig } from "vitest/config";

export default defineConfig(async () => {
  const migrations = await readD1Migrations("./migrations");
  return {
    plugins: [
      cloudflareTest({
        wrangler: { configPath: "./wrangler.jsonc" },
        miniflare: {
          // Tests sign their own transactions and run without App Attest unless a test turns it on. They never reach
          // OpenAI: the key is blanked even when a local .dev.vars holds a real one.
          bindings: {
            SNUFFLE_OPENAI_API_KEY: "",
            TEST_MIGRATIONS: migrations,
            SNUFFLE_ALLOW_XCODE_TRANSACTIONS: "true",
            ASK_REQUIRE_ATTEST: "false",
            ASK_STATE_KEY: "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=",
          },
        },
      }),
    ],
    test: { setupFiles: ["./test/apply-migrations.ts"] },
  };
});
