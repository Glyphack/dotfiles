// The contract over real HTTP with a real SQLite file: every test gets its own
// server, started as `npm start` does.

import { type ChildProcess, spawn } from "node:child_process";
import { once } from "node:events";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, expect, it } from "vitest";
import { article, caller, contract, type Ask } from "../test/contract";
import { TOKEN } from "../test/token";

let folder: string;
let server: ChildProcess;
let address: string;
let printed: string;

async function start(token = TOKEN) {
  printed = "";
  server = spawn(process.execPath, ["--import", "tsx", "sqlite/server.ts"], {
    env: { ...process.env, TOKEN: token, PORT: "0", DATABASE_FILE: join(folder, "mailbox.sqlite") },
  });
  const ready = new Promise<void>((resolve) => {
    for (const stream of [server.stdout!, server.stderr!]) {
      stream.on("data", (data) => {
        printed += data;
        address = printed.match(/http:\/\/[\d.:]+/)?.[0] ?? "";
        if (address) resolve();
      });
    }
  });
  await Promise.race([ready, once(server, "close")]);
}

async function stop() {
  if (server.exitCode === null) {
    server.kill("SIGKILL");
    await once(server, "close");
  }
}

beforeEach(async () => {
  folder = mkdtempSync(join(tmpdir(), "mailbox-"));
  await start();
});
afterEach(async () => {
  await stop();
  rmSync(folder, { recursive: true });
});

const ask: Ask = (path, init) => fetch(address + path, init);
const call = caller(ask);

contract(ask);

it("keeps everything when it is killed and started again", async () => {
  await call("PUT", "/inbox?version=v1", [article({ note: "n" })]);
  await call("POST", "/messages", [{ kind: "move", article: article().url, body: { to: "later" } }]);
  const before = [await call("GET", "/inbox"), await call("GET", "/messages")];
  for (let i = 0; i < 2; i++) {
    await stop();
    await start();
    expect([await call("GET", "/inbox"), await call("GET", "/messages")]).toEqual(before);
  }
});

it("answers a body that is far too large, and the next request", async () => {
  expect((await call("PUT", "/inbox", "x".repeat(20_000_000))).status).toBe(413);
  expect((await call("PUT", "/inbox", "x".repeat(20_000_000), "wrong")).status).toBe(401);
  expect((await call("GET", "/inbox")).status).toBe(200);
});

it("does not start with a short token, and never prints it", async () => {
  await call("GET", "/inbox");
  await call("PUT", "/inbox", "{");
  expect(printed).not.toContain(TOKEN);
  await stop();
  await start("too-short");
  expect(server.exitCode).toBe(1);
  expect(printed).toContain("32 characters");
  expect(printed).not.toContain("too-short");
});
