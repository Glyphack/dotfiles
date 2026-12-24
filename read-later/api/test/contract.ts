// What every home of the mailbox must do. worker.test.ts runs it on
// Cloudflare's own runtime, sqlite/server.test.ts on the server with SQLite.

import { describe, expect, it } from "vitest";
import { TOKEN } from "./token";

const URL_A = "https://example.com/a?id=1&x=%20y";

export type Ask = (path: string, init?: RequestInit) => Promise<Response>;

export function caller(ask: Ask) {
  return async (method: string, path: string, body?: unknown, token = TOKEN) => {
    const response = await ask(path, {
      method,
      headers: { Authorization: `Bearer ${token}` },
      body: body === undefined ? undefined : typeof body === "string" ? body : JSON.stringify(body),
    });
    return { status: response.status, json: (await response.json()) as any };
  };
}

export const article = (more = {}) => ({ url: URL_A, title: "A", html: "<p>Text</p>", highlights: [], ...more });
const message = (more = {}) => ({ kind: "progress", article: URL_A, body: { value: 0.5 }, ...more });

export function contract(ask: Ask) {
  const call = caller(ask);
  const inbox = async () => (await call("GET", "/inbox")).json;
  const messages = async () => (await call("GET", "/messages")).json.messages;

  describe("the token", () => {
    it("lets nobody in without the right one", async () => {
      for (const token of ["", "wrong", TOKEN + "x"]) {
        for (const [method, path, body] of [["GET", "/messages"], ["GET", "/inbox"], ["PUT", "/inbox", []], ["POST", "/messages", []]]) {
          expect((await call(method as string, path as string, body, token)).status).toBe(401);
        }
      }
      expect((await ask("/inbox")).status).toBe(401);
      expect((await call("GET", "/messages")).status).toBe(200);
    });
  });

  describe("the Inbox", () => {
    it("is empty at first", async () => {
      expect(await inbox()).toEqual({ waiting: [], articles: [] });
      expect((await call("GET", "/messages")).json).toEqual({ version: "", messages: [] });
    });

    it("is not sent again to who has it", async () => {
      const get = async (tag?: string) => {
        const headers: Record<string, string> = { Authorization: `Bearer ${TOKEN}` };
        if (tag) headers["If-None-Match"] = tag;
        const answer = await ask("/inbox", { headers });
        return { status: answer.status, tag: answer.headers.get("ETag")!, text: await answer.text() };
      };
      await call("PUT", "/inbox?version=v1", [article()]);
      const first = await get();
      expect(first.status).toBe(200);
      expect(await get(first.tag)).toEqual({ status: 304, tag: first.tag, text: "" });
      expect((await get(`W/${first.tag}`)).status).toBe(304);
      await call("POST", "/messages", [message()]);
      const second = await get(first.tag);
      expect(second.status).toBe(200);
      expect(JSON.parse(second.text).waiting).toEqual([URL_A]);
      expect((await get(second.tag)).status).toBe(304);
      await call("PUT", "/inbox?version=v2", [article({ title: "B" })]);
      expect((await get(second.tag)).status).toBe(200);
      expect((await ask("/inbox", { headers: { "If-None-Match": second.tag } })).status).toBe(401);
    });

    it("comes back as it was sent, with every script, and is replaced as a whole", async () => {
      const text = "نوشته 漢字 \u{1F4DA} e\u0301 \u200c \u00a0 \"\\\n";
      const articles = [
        article({ note: text, highlights: [{ text, context: text, note: "" }], progress: 0.42, progress_at: "p" }),
        article({ url: "https://example.com/مقاله/漢字?q=نان&é=100%#e+f", title: text, html: `<p>${text}</p>` }),
      ];
      expect((await call("PUT", "/inbox?version=v1", articles)).json).toEqual({ ok: true });
      expect((await inbox()).articles).toEqual(articles);
      expect((await call("GET", "/messages")).json.version).toBe("v1");
      await call("PUT", "/inbox?version=v2", [articles[1]]);
      expect((await inbox()).articles).toEqual([articles[1]]);
      expect((await call("GET", "/messages")).json.version).toBe("v2");
    });

    it("names once each article with messages that wait", async () => {
      const other = "https://example.com/?a=1&b=two words&url=https://x.test/?c=%26d%3D1#e+f";
      await call("PUT", "/inbox", [article()]);
      await call("POST", "/messages", [message(), message(), message({ article: other }),
        { kind: "save_link", body: { url: URL_A } }]);
      expect((await inbox()).waiting.sort()).toEqual([URL_A, other].sort());
    });

    it("takes away the messages that are in it, and no later one", async () => {
      await call("POST", "/messages", [message(), message()]);
      const [, second] = await messages();
      await call("POST", "/messages", [message({ body: { value: 0.9 } })]);
      await call("PUT", "/inbox", [article()]);
      expect(await messages()).toHaveLength(3);
      await call("PUT", `/inbox?applied=${second.id}`, [article()]);
      expect((await messages()).map((m: any) => m.body)).toEqual([{ value: 0.9 }]);
      expect((await inbox()).waiting).toEqual([URL_A]);
    });

    it("stays as it was when the new one is wrong or too large", async () => {
      await call("PUT", "/inbox?version=v1", [article()]);
      await call("POST", "/messages", [message()]);
      const [{ id }] = await messages();
      const large = (size: number) => [article({ html: "x".repeat(size) })];
      expect((await call("PUT", `/inbox?applied=${id}`, {})).status).toBe(400);
      expect((await call("PUT", `/inbox?applied=${id}`, "")).status).toBe(400);
      expect((await call("PUT", "/inbox?applied=x", [])).status).toBe(400);
      expect((await call("PUT", `/inbox?applied=${id}`, large(1_900_000))).status).toBe(413);
      expect((await inbox()).articles).toEqual([article()]);
      expect((await call("GET", "/messages")).json).toMatchObject({ version: "v1", messages: [{ id }] });
      expect((await call("PUT", "/inbox", large(1_890_000))).status).toBe(200);
      expect((await inbox()).articles).toEqual(large(1_890_000));
    });
  });

  describe("messages", () => {
    it("keep their order and text, and an id is never used again", async () => {
      const sent = Array.from({ length: 700 }, (_, i) => ({
        kind: "book_highlight", at: "2026-12-23T10:00:00Z", body: { title: "Book", text: `"${i}" \\ é\n` },
      }));
      expect((await call("POST", "/messages", sent)).json).toEqual({ ok: true });
      const all = await messages();
      expect(all.map((m: any) => m.body)).toEqual(sent.map((m) => m.body));
      expect(all[0]).toMatchObject({ kind: "book_highlight", article: "", at: sent[0].at });
      await call("PUT", `/inbox?applied=${all.at(-1).id}`, []);
      expect(await messages()).toEqual([]);
      await call("POST", "/messages", [{ kind: "save_link", body: { url: URL_A } }]);
      const [after] = await messages();
      expect(after.id).toBeGreaterThan(all.at(-1).id);
      expect(Date.parse(after.at)).toBeGreaterThan(0);
    });

    it("are all kept or none", async () => {
      for (const bad of [message({ kind: 1 }), message({ body: "x" }), null]) {
        expect((await call("POST", "/messages", [message(), bad])).status).toBe(400);
      }
      expect((await call("POST", "/messages", "{")).status).toBe(400);
      expect((await call("POST", "/messages", message())).status).toBe(400);
      expect(await messages()).toEqual([]);
    });
  });

  it("knows nothing else", async () => {
    expect((await call("GET", "/articles")).status).toBe(404);
    expect((await call("DELETE", "/messages")).status).toBe(404);
  });
}
