// The Cloudflare side of the mailbox: the Worker, on a D1 database.

import { handle, type Database, type Statement } from './mailbox';

export interface Env {
	DB: D1Database;
	TOKEN: string;
}

function d1(db: D1Database): Database {
	const prepare = ([sql, ...values]: Statement) => db.prepare(sql).bind(...values);
	return {
		all: async (...statement) => (await prepare(statement).all()).results,
		run: (...statements) => db.batch(statements.map(prepare)),
	};
}

export default {
	fetch: (request, env) => handle(request, d1(env.DB), env.TOKEN),
} satisfies ExportedHandler<Env>;
