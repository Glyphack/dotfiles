import path from "node:path";
import { defineWorkersProject, readD1Migrations } from "@cloudflare/vitest-pool-workers/config";
import { defineConfig } from "vitest/config";
import { TOKEN } from "./test/token";

const worker = defineWorkersProject(async () => ({
  test: {
    name: "worker",
    include: ["test/*.test.ts"],
    poolOptions: {
      workers: {
        wrangler: { configPath: "./wrangler.jsonc" },
        miniflare: {
          bindings: {
            TOKEN,
            TEST_MIGRATIONS: await readD1Migrations(path.join(__dirname, "migrations")),
          },
        },
      },
    },
  },
}));

export default defineConfig({
  test: { workspace: [worker, { test: { name: "sqlite", include: ["sqlite/*.test.ts"] } }] },
});
