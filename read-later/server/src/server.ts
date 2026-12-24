/**
 * A small server on the computer that has the vault. A paired Kobo asks it for
 * the Inbox and tells it what you did; it reads and writes the files of the
 * vault at once, so there is nothing in between that can be out of date.
 *
 *   GET  /inbox         { waiting: [], articles: [...] }: the Inbox as it is now.
 *                       304 without it when the ETag the Kobo sends is still right
 *   POST /messages      a JSON list of changes (DESIGN.md), applied before it answers
 *   POST /pair          a Kobo asks to pair; only in the three minutes after `pair`
 *   POST /pair/result   its proof, and then whether you typed its code
 *
 * Always TLS, with a certificate of its own that the Kobo keeps at pairing.
 * Everything but pairing needs the secret of a paired Kobo.
 */
import { createHash } from 'node:crypto';
import dgram from 'node:dgram';
import fs from 'node:fs';
import https from 'node:https';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import readline from 'node:readline';
import type { Readable, Writable } from 'node:stream';
import { fileURLToPath } from 'node:url';
import type { Message } from '@dots/reading/server';
import { Files, NotDownloaded } from './files';
import { htmlOf } from './html';
import { BadMessage, Reading } from './reading';
import * as safe from '@dots/reading/safe';
import { Devices, Identity, Pairing, Refused, cleanName, identityIn, normalizeCode, proof, secretFolder } from './secure';

export { Devices, Files, Pairing, htmlOf, identityIn, normalizeCode, proof, safe };
// For the tests.
export { parseHighlights } from '@dots/reading/highlights';
export { propertiesOf } from './files';

const PORT = 7323;
/** The Kobo sends at most 1.8 MB at a time. */
const MAX_BYTES = 2_000_000;
const MAX_PAIR_BYTES = 2000;
const MAX_CONNECTIONS = 16;
const REQUEST_MS = 30_000;
/** Answers to Kobos that look for this computer, in ten seconds at most. */
const MAX_FOUND = 40;

export interface Options {
	vault: string;
	/** The folder with the certificate and the paired Kobos. */
	folder: string;
}

export interface Server {
	web: https.Server;
	pairing: Pairing;
	identity: Identity;
	devices: Devices;
	/** Also answers Kobos that look for this computer, and `pair` from another window. */
	listen(port: number, address: string): Promise<number>;
	close(): void;
}

export function serve({ vault, folder }: Options): Server {
	const identity = identityIn(secretFolder(folder));
	const devices = new Devices(folder);
	const name = cleanName(os.hostname().replace(/\.local$/, ''));
	const pairing = new Pairing(identity.fingerprint, devices, name);
	const reading = new Reading(new Files(vault));
	const json = (text: string): Record<string, unknown> => {
		const value: unknown = JSON.parse(text);
		return value && typeof value === 'object' ? (value as Record<string, unknown>) : {};
	};
	// One request is handled in one go, so two never work on the same files.
	const answer = (what: string, authorization: string | undefined, body: string): [number, unknown] => {
		if (what === 'POST /pair' || what === 'POST /pair/result') {
			if (body.length > MAX_PAIR_BYTES) {
				return [413, { error: 'This is too large.' }];
			}
			const { name, nonce, proof } = json(body);
			const result = what === 'POST /pair' ? pairing.start(name, nonce) : pairing.result(nonce, proof);
			return result ? [200, result] : [202, { waiting: true }];
		}
		if (!devices.knows(authorization)) {
			return [401, { error: 'This Kobo is not paired with this computer.' }];
		}
		switch (what) {
			case 'GET /inbox':
				return [200, { waiting: [], articles: reading.inbox() }];
			case 'POST /messages': {
				const messages: unknown = JSON.parse(body);
				if (!Array.isArray(messages) || !messages.every(isMessage)) {
					throw new BadMessage('The body must be a list of messages, each with a kind and a body.');
				}
				reading.applyAll(messages as Message[]);
				return [200, { ok: true }];
			}
			default:
				return [404, { error: 'There is nothing here.' }];
		}
	};
	const web = https.createServer({ key: identity.key, cert: identity.cert, minVersion: 'TLSv1.2', connectionsCheckingInterval: 2000 }, (request, response) => {
		const chunks: Buffer[] = [];
		let size = 0;
		request.on('data', (chunk: Buffer) => {
			size += chunk.length;
			if (size <= MAX_BYTES) {
				chunks.push(chunk);
			}
		});
		request.on('end', () => {
			let result: [number, unknown];
			const what = `${request.method} ${request.url?.split('?')[0]}`;
			try {
				result =
					size > MAX_BYTES
						? [413, { error: 'This is too large.' }]
						: answer(what, request.headers.authorization, Buffer.concat(chunks).toString('utf8'));
			} catch (error) {
				const message = error instanceof Error ? error.message : String(error);
				if (error instanceof Refused) {
					result = [403, { error: message, reason: error.reason }];
				} else if (error instanceof BadMessage || error instanceof SyntaxError) {
					result = [400, { error: message }];
				} else if (error instanceof NotDownloaded) {
					result = [503, { error: message }];
				} else {
					// The place and the kind of the fault, never what was sent.
					console.error(`${what}: ${message}`);
					result = [500, { error: 'Something went wrong in the server.' }];
				}
			}
			const text = JSON.stringify(result[1]);
			const headers = { 'Content-Type': 'application/json', 'Cache-Control': 'no-store', Connection: 'close' };
			const etag = what === 'GET /inbox' && result[0] === 200 ? `"${createHash('sha256').update(text).digest('hex')}"` : null;
			if (etag && request.headers['if-none-match'] === etag) {
				response.writeHead(304, { ...headers, ETag: etag }).end();
				return;
			}
			response.writeHead(result[0], { ...headers, 'Content-Length': Buffer.byteLength(text), ...(etag && { ETag: etag }) });
			response.end(text);
		});
	});
	web.maxConnections = MAX_CONNECTIONS;
	web.headersTimeout = 10_000;
	web.requestTimeout = REQUEST_MS;
	web.setTimeout(REQUEST_MS, (socket) => socket.destroy());
	web.on('tlsClientError', () => undefined);

	// A Kobo calls out on the network, and gets back who is here. The answer is
	// a hint only: the certificate decides, on the connection that follows.
	const finder = dgram.createSocket({ type: 'udp4', reuseAddr: true });
	let found = { since: 0, count: 0 };
	finder.on('error', () => undefined);
	finder.on('message', (data, from) => {
		const now = Date.now();
		found = now - found.since > 10_000 ? { since: now, count: 0 } : found;
		const nonce = data.length < 200 && /^\{"t":"reading_find","n":"([0-9a-f]{16})"\}$/.exec(data.toString('utf8'))?.[1];
		if (nonce && from.port >= 1024 && found.count++ < MAX_FOUND) {
			const reply = JSON.stringify({ t: 'reading_server', n: nonce, name, fp: identity.fingerprint, pair: pairing.isOpen() });
			finder.send(reply, from.port, from.address);
		}
	});

	// `pair` in another window of this computer talks to the server that runs,
	// through a socket that only you can open.
	const control = net.createServer((socket) => {
		socket.on('error', () => undefined);
		void pairDialog(pairing, socket, socket).then(() => socket.end());
	});
	const controlPath = path.join(folder, 'control.sock');
	// Kobos that are paired can still sync.
	const noControl = () => console.error('To pair a Kobo, stop this server and run pair: a second window cannot reach it.');
	control.on('error', noControl);

	return {
		web,
		pairing,
		identity,
		devices,
		async listen(port, address) {
			await new Promise<void>((done, fail) => web.once('error', fail).listen(port, address, done));
			const used = (web.address() as net.AddressInfo).port;
			finder.bind(used, address === '127.0.0.1' ? address : undefined);
			fs.rmSync(controlPath, { force: true });
			// The system cuts off a longer path, and then the socket is somewhere else.
			if (Buffer.byteLength(controlPath) > 100) {
				noControl();
			} else {
				control.listen(controlPath);
			}
			return used;
		},
		close() {
			web.closeAllConnections();
			web.close();
			finder.close();
			control.close();
			fs.rmSync(controlPath, { force: true });
		},
	};
}

function isMessage(message: unknown): boolean {
	const { kind, body } = (message ?? {}) as Record<string, unknown>;
	return typeof kind === 'string' && typeof body === 'object' && body !== null;
}

/**
 * Opens pairing and asks for the code of the Kobo that comes, on the terminal
 * or for `pair` in another window. Ends when a Kobo is paired or pairing closed.
 */
export async function pairDialog(pairing: Pairing, input: Readable, output: Writable): Promise<boolean> {
	const say = (text: string) => void output.write(`${text}\n`);
	const lines = readline.createInterface({ input });
	const typed: string[] = [];
	let wake = () => undefined as void;
	lines.on('line', (line) => (typed.push(line), wake()));
	// The window with the terminal is gone: nobody can type the code any more.
	let asking = true;
	lines.on('close', () => (asking && pairing.close(), wake()));
	pairing.onAsk = (name) => (say(`"${name}" asks to pair. Type the code it shows, or press Enter to say no:`), wake());
	pairing.open();
	say('Pairing is open for three minutes. On the Kobo: Read later, Settings, Sync with: Computer. Then Settings, Pair with your computer.');
	try {
		while (pairing.isOpen()) {
			await new Promise<void>((done) => {
				wake = done;
				setTimeout(done, 1000);
			});
			const line = typed.shift();
			if (line === undefined || !pairing.asking()) {
				continue;
			}
			const result = pairing.answer(line);
			if (result === 'paired') {
				say('Paired. The Kobo can sync now.');
				return true;
			}
			say({
				again: 'That is not the code. Type it once more:',
				failed: 'That is not the code. Start again on the Kobo.',
				declined: 'Not paired.',
				nobody: '',
			}[result]);
		}
		say('Pairing is closed. Run pair again to open it.');
		return false;
	} finally {
		asking = false;
		pairing.onAsk = () => undefined;
		lines.close();
	}
}

/** The addresses of this computer on the network at home. */
function addresses(): string[] {
	return Object.values(os.networkInterfaces())
		.flatMap((list) => list ?? [])
		.filter(({ family, internal }) => family === 'IPv4' && !internal)
		.map(({ address }) => address);
}

function vaultOf(): string {
	const vault = process.env.vault ?? '';
	if (!fs.existsSync(path.join(vault, '.obsidian'))) {
		throw new Error(vault ? `${vault} is not an Obsidian vault.` : 'The vault is not set. Run: vault=~/path/to/your/vault ./server/start.sh');
	}
	return vault;
}

async function main(command = 'run', which?: string): Promise<void> {
	const folder = secretFolder(process.env.READING_SERVER_FOLDER ?? path.join(os.homedir(), '.config', 'read-later'));
	const port = Number(process.env.PORT ?? PORT);
	if (command === 'kobos') {
		const list = new Devices(folder).list();
		console.log(list.length ? list.map(({ id, name, paired }) => `${id}  ${name}  paired ${paired.slice(0, 10)}`).join('\n') : 'No Kobo is paired.');
		return;
	}
	if (command === 'forget') {
		const gone = new Devices(folder).remove(which ?? '');
		console.log(gone.length ? gone.map(({ name }) => `${name} is not paired any more.`).join('\n') : 'No Kobo has that name or id. See: kobos');
		return;
	}
	if (command !== 'run' && command !== 'pair') {
		throw new Error('Use: run (default), pair, kobos, forget <name or id>');
	}
	// A server runs already: `pair` asks that one.
	if (command === 'pair' && (await remotePair(path.join(folder, 'control.sock')))) {
		return;
	}
	const vault = vaultOf();
	const server = serve({ vault, folder });
	try {
		await server.listen(port, process.env.ADDRESS ?? '0.0.0.0');
	} catch (error) {
		throw new Error((error as NodeJS.ErrnoException).code === 'EADDRINUSE' ? `Port ${port} is taken: the server runs already.` : String(error));
	}
	const stop = () => (server.close(), process.exit(0));
	process.on('SIGINT', stop).on('SIGTERM', stop);
	console.log(`Reading server for ${fs.realpathSync(vault)}`);
	console.log(`Kobos find it by themselves. If one does not, type this address there: ${(process.env.ADDRESS ? [process.env.ADDRESS] : addresses()).map((address) => `${address}:${port}`).join(' or ')}`);
	console.log(`${server.devices.list().length} Kobo paired. Stop with Ctrl+C. The Kobo can sync while this runs and the computer is awake.`);
	if (command === 'pair') {
		await pairDialog(server.pairing, process.stdin, process.stdout);
		process.stdin.pause();
		console.log('The server keeps running.');
	}
}

/** True when a running server did the pairing. */
function remotePair(controlPath: string): Promise<boolean> {
	return new Promise((done) => {
		const socket = net.connect(controlPath);
		socket.on('error', () => done(false));
		socket.on('connect', () => {
			process.stdin.pipe(socket);
			socket.pipe(process.stdout);
			socket.on('close', () => (process.stdin.destroy(), done(true)));
		});
	});
}

if (process.argv[1] && fs.realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
	main(...process.argv.slice(2)).catch((error: unknown) => {
		console.error(error instanceof Error ? error.message : String(error));
		process.exit(1);
	});
}
