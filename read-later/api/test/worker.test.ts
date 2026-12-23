import { applyD1Migrations, env, SELF } from "cloudflare:test";
import { contract } from "./contract";

await applyD1Migrations(env.DB, env.TEST_MIGRATIONS);

contract((path, init) => SELF.fetch(`https://mailbox.test${path}`, init));
