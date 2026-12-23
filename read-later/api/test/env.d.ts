declare module "cloudflare:test" {
  interface ProvidedEnv {
    DB: D1Database;
    TOKEN: string;
    TEST_MIGRATIONS: D1Migration[];
  }
}
