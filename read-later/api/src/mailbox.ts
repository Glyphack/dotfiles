// The mailbox between Obsidian and the Kobo. It stores what it gets and hands
// it back; it has no sync logic and never looks inside the articles. Only Dots
// writes the Inbox and reads messages, only the Kobo writes messages.

type Json = Record<string, unknown>;
export type Statement = [sql: string, ...values: unknown[]];

// All it needs of a database: Cloudflare's D1 in src/index.ts, a SQLite file
// in sqlite/server.ts.
export interface Database {
	all(...statement: Statement): Promise<Json[]>;
	/** All of them are done, or none. */
	run(...statements: Statement[]): Promise<unknown>;
}

// D1 takes at most 2 MB in one value.
const MAX_BYTES = 1_900_000;
const MIN_TOKEN = 32;

class BadRequest extends Error {
	constructor(message: string, readonly status = 400) {
		super(message);
	}
}

export async function handle(request: Request, db: Database, token: string | undefined): Promise<Response> {
	if (!(await authorized(request, token))) {
		return reply({ error: 'The token is missing or wrong.' }, 401);
	}
	const url = new URL(request.url);
	try {
		switch (`${request.method} ${url.pathname}`) {
			case 'GET /inbox':
				return await unlessKnown(request, json(await getInbox(db)));
			case 'PUT /inbox':
				await putInbox(db, url.searchParams, await readBody(request));
				return reply({ ok: true });
			case 'GET /messages':
				return json(await getMessages(db));
			case 'POST /messages':
				await addMessages(db, await readBody(request));
				return reply({ ok: true });
			default:
				return reply({ error: 'There is nothing here.' }, 404);
		}
	} catch (error) {
		if (error instanceof BadRequest) {
			return reply({ error: error.message }, error.status);
		}
		console.error(error instanceof Error ? error.message : String(error));
		return reply({ error: 'Something went wrong in the Worker.' }, 500);
	}
}

// What is stored as JSON is put in the answer as it is, without parsing it.

/** `waiting`: the articles with messages that Dots has not applied yet. One query, so both are of the same moment. */
async function getInbox(db: Database): Promise<string> {
	const [row] = await db.all(
		`SELECT articles, (SELECT json_group_array(DISTINCT article) FROM messages WHERE article <> '') AS waiting
		FROM inbox`,
	);
	return `{"waiting":${row.waiting},"articles":${row.articles}}`;
}

/** Replaces the whole Inbox, and deletes the messages up to `applied`: what they say is in it. */
async function putInbox(db: Database, params: URLSearchParams, articles: string): Promise<void> {
	const applied = Number(params.get('applied') ?? 0);
	if (!Number.isInteger(applied)) {
		throw new BadRequest('applied must be the number of a message.');
	}
	if (!articles.startsWith('[')) {
		throw new BadRequest('The body must be a list of articles.');
	}
	await db.run(
		['UPDATE inbox SET articles = ?, version = ?', articles, params.get('version') ?? ''],
		['DELETE FROM messages WHERE id <= ?', applied],
	);
}

async function getMessages(db: Database): Promise<string> {
	const [{ version }] = await db.all('SELECT version FROM inbox');
	const messages = (await db.all('SELECT id, kind, article, body, at FROM messages ORDER BY id')).map(
		({ body, ...message }) => `${JSON.stringify(message).slice(0, -1)},"body":${body}}`,
	);
	return `{"version":${JSON.stringify(version)},"messages":[${messages}]}`;
}

async function addMessages(db: Database, body: string): Promise<void> {
	const messages = parse(body);
	if (!Array.isArray(messages) || !messages.every(isMessage)) {
		throw new BadRequest('The body must be a list of messages, each with a kind and a body.');
	}
	await db.run([
		`INSERT INTO messages (kind, article, body, at)
		SELECT value ->> 'kind', coalesce(value ->> 'article', ''), value -> 'body', coalesce(value ->> 'at', ?)
		FROM json_each(?) ORDER BY key`,
		new Date().toISOString(),
		body,
	]);
}

function isMessage(message: Json | null): boolean {
	return typeof message?.kind === 'string' && typeof message.body === 'object' && message.body !== null;
}

async function readBody(request: Request): Promise<string> {
	const body = await request.arrayBuffer();
	if (body.byteLength > MAX_BYTES) {
		throw new BadRequest('This is too large, the limit is 1.9 MB.', 413);
	}
	return new TextDecoder().decode(body);
}

function parse(text: string): unknown {
	try {
		return JSON.parse(text);
	} catch {
		throw new BadRequest('The body is not JSON.');
	}
}

// verify() compares in the same time for every wrong token, on Cloudflare and
// in Node. It compares signatures, so the length does not show either. A server
// without a good token lets nobody in.
async function authorized(request: Request, token: string | undefined): Promise<boolean> {
	const given = request.headers.get('Authorization')?.match(/^Bearer (.+)$/)?.[1];
	if (!given || !goodToken(token)) {
		return false;
	}
	const random = crypto.getRandomValues(new Uint8Array(32));
	const key = await crypto.subtle.importKey('raw', random, { name: 'HMAC', hash: 'SHA-256' }, false, ['sign', 'verify']);
	const signature = await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(given));
	return crypto.subtle.verify('HMAC', key, signature, new TextEncoder().encode(token));
}

export function goodToken(token: string | undefined): token is string {
	return token !== undefined && token.length >= MIN_TOKEN;
}

function reply(value: unknown, status = 200): Response {
	return json(JSON.stringify(value), status);
}

/** The Kobo keeps the last answer and sends its ETag. When that is still the answer it gets only a 304. */
async function unlessKnown(request: Request, response: Response): Promise<Response> {
	const hash = await crypto.subtle.digest('SHA-256', await response.clone().arrayBuffer());
	const etag = `"${[...new Uint8Array(hash)].map((byte) => byte.toString(16).padStart(2, '0')).join('')}"`;
	response.headers.set('ETag', etag);
	// Cloudflare may put W/ in front of it on the way.
	return request.headers.get('If-None-Match')?.replace(/^W\//, '') === etag
		? new Response(null, { status: 304, headers: response.headers })
		: response;
}

function json(text: string, status = 200): Response {
	return new Response(text, {
		status,
		headers: { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' },
	});
}
