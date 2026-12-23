// The same mailbox without Cloudflare: a plain server on a SQLite file.

import { readdirSync, readFileSync } from 'node:fs';
import { createServer, type IncomingMessage } from 'node:http';
import type { AddressInfo } from 'node:net';
import SQLite from 'better-sqlite3';
import { goodToken, handle, type Database } from '../src/mailbox';

const { TOKEN, ADDRESS = '127.0.0.1', PORT = '8790', DATABASE_FILE = 'mailbox.sqlite' } = process.env;
const MIGRATIONS = new URL('../migrations/', import.meta.url);

function sqlite(file: string): Database {
	const db = new SQLite(file);
	migrate(db);
	return {
		all: async (sql, ...values) => db.prepare<unknown[], Record<string, unknown>>(sql).all(...values),
		run: async (...statements) =>
			db.transaction(() => statements.forEach(([sql, ...values]) => db.prepare(sql).run(...values)))(),
	};
}

// The file itself counts how many migrations it has had.
function migrate(db: SQLite.Database): void {
	const files = readdirSync(MIGRATIONS).filter((name) => name.endsWith('.sql')).sort();
	db.transaction(() => {
		const done = db.pragma('user_version', { simple: true }) as number;
		for (let i = done; i < files.length; i++) {
			db.exec(readFileSync(new URL(files[i], MIGRATIONS), 'utf8'));
			db.pragma(`user_version = ${i + 1}`);
		}
	}).immediate();
}

async function toRequest(incoming: IncomingMessage): Promise<Request> {
	const chunks: Buffer[] = [];
	for await (const chunk of incoming) {
		chunks.push(chunk);
	}
	return new Request(`http://local${incoming.url}`, {
		method: incoming.method,
		headers: incoming.headers as Record<string, string>,
		body: chunks.length ? Buffer.concat(chunks) : undefined,
	});
}

if (!goodToken(TOKEN)) {
	console.error('Put a token of at least 32 characters in TOKEN.');
	process.exit(1);
}
const db = sqlite(DATABASE_FILE);
const server = createServer(async (incoming, outgoing) => {
	try {
		const response = await handle(await toRequest(incoming), db, TOKEN);
		outgoing.statusCode = response.status;
		outgoing.setHeaders(response.headers);
		outgoing.end(Buffer.from(await response.arrayBuffer()));
	} catch {
		// Not a request the web's Request can hold, or one that was cut off.
		outgoing.writeHead(400).end();
	}
});
server.listen(Number(PORT), ADDRESS, () => {
	const { address, port } = server.address() as AddressInfo;
	console.log(`The mailbox is on http://${address}:${port}, its database is ${DATABASE_FILE}.`);
});
