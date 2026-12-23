// The plugin in the real KOReader and the local server (../server) on the vault of the bench.
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import https from 'node:https';
import path from 'node:path';
import { Kobo } from './both-lib.mjs';
import { VAULT } from './lib.mjs';

process.env.SERVER = path.join(import.meta.dirname, 'kobo/computer-server');
// The stand-in of the Kobo bench shows the certificate of the reading server behind it.
process.env.BENCH_WORKER_TLS = 'secrets';

const SERVER = path.join(import.meta.dirname, '../server/reading-server.mjs');
let work;

/** The folder with the server's certificate and its paired Kobos. */
export const secrets = () => path.join(work, 'run/worker/secrets');

/** `pair`, `kobos` or `forget` in a terminal of the computer. `type(text)` types a line; `said` is what it printed. */
export function terminal(...args) {
	const child = spawn(process.execPath, [SERVER, ...args], { env: { ...process.env, READING_SERVER_FOLDER: secrets(), vault: VAULT }, stdio: ['pipe', 'pipe', 'pipe'] });
	const it = { said: '', type: (text) => child.stdin.write(`${text}\n`), ended: new Promise((done) => child.on('exit', done)), stop: () => child.kill() };
	child.stdout.on('data', (data) => (it.said += data));
	child.stderr.on('data', (data) => (it.said += data));
	it.until = async (text, ms = 15000) => {
		for (const end = Date.now() + ms; Date.now() < end && !it.said.includes(text); ) await new Promise((done) => setTimeout(done, 50));
		if (!it.said.includes(text)) throw new Error(`The terminal does not say "${text}": ${it.said}`);
	};
	return it;
}

/** Pairs as you do: `pair` on the computer, Pair on the Kobo, the code typed over. Returns what the Kobo says at the end. */
export async function pair(kobo, { type = (code) => [code], base } = {}) {
	const window = terminal('pair');
	await window.until('Pairing is open');
	const started = await kobo.do('pair_start', { base });
	if (started.code) {
		await window.until('asks to pair');
		for (const line of type(started.code)) {
			window.type(line);
			await new Promise((done) => setTimeout(done, 300));
		}
	}
	const result = started.code ? await kobo.do('pair_result') : started;
	// The Kobo found the server itself; from here on the bench listens in between.
	if (result.paired) await kobo.do('address', { base: (await kobo.do('address', {})).front });
	window.stop();
	await window.ended;
	return { ...result, code: started.code, said: window.said };
}

/** KOReader with the computer side, not paired yet. `also`: folders of other plugins. */
export async function startKobo(also) {
	const kobo = await Kobo.start((folder) => {
		work = folder;
		fs.mkdirSync(path.join(folder, 'run/out'), { recursive: true });
		fs.writeFileSync(path.join(folder, 'vault.txt'), VAULT);
		fs.writeFileSync(path.join(folder, 'run/out/computer.txt'), '');
	}, also);
	/** Asks the stand-in of the bench, not the server. */
	kobo.ask = async (method, where, body) => {
		const answer = await fetch(kobo.address + where, { method, body: body && JSON.stringify(body) });
		return answer.json();
	};
	/** What the plugin asked since the last time: "POST /messages" and so on. */
	kobo.asked = async () => {
		const log = await kobo.ask('GET', '/__log');
		await kobo.ask('DELETE', '/__log');
		return log;
	};
	/** Tells the server something once more, as another paired Kobo with the same words would. */
	let secret;
	kobo.tell = async (messages) => {
		const { Devices } = await import(SERVER);
		secret ??= new Devices(secrets()).add('Bench');
		const port = fs.readFileSync(path.join(work, 'run/worker/server.port'), 'utf8').trim();
		const body = JSON.stringify(messages);
		return new Promise((resolve, reject) => {
			const sent = https.request({ host: '127.0.0.1', port, path: '/messages', method: 'POST', rejectUnauthorized: false, agent: false, headers: { authorization: `Bearer ${secret}`, 'content-length': Buffer.byteLength(body) } }, (answer) => {
				answer.resume();
				answer.on('end', () => (answer.statusCode === 200 ? resolve() : reject(new Error(`The server says ${answer.statusCode}.`))));
			});
			sent.on('error', reject);
			sent.end(body);
		});
	};
	/** The server stops dead. KOReader goes too, and both start again on the same files. */
	kobo.killServer = () => process.kill(Number(fs.readFileSync(path.join(work, 'run/worker/server.pid'), 'utf8')), 'SIGKILL');
	kobo.restart = async () => {
		kobo.process.kill();
		await kobo.ended;
		await kobo.open();
	};
	return kobo;
}

const READING = 'app.plugins.plugins.dots.reading';

/** The real Obsidian on the same vault, with Dots and without a sync of its own. */
export class Desk {
	static async start() {
		const desk = new Desk();
		const { Obsidian } = await import('./lib.mjs');
		desk.app = await Obsidian.start();
		await desk.app.until(`!!${READING}`);
		return desk;
	}

	run(code) {
		return this.app.eval(`(async () => { const reading = ${READING}; ${code} })()`);
	}

	/** Waits until Obsidian has seen what the server wrote: every note as it is on disk. */
	async seen() {
		const files = fs.readdirSync(VAULT, { recursive: true }).filter((file) => /^(Reading|Clippings)\/.*\.md$/.test(file) && !path.basename(file).startsWith('.'));
		const disk = Object.fromEntries(files.map((file) => [file, fs.readFileSync(path.join(VAULT, file), 'utf8')]));
		const isSame = `(async () => {
			const disk = ${JSON.stringify(disk)};
			const known = app.vault.getMarkdownFiles().filter(({ path }) => /^(Reading|Clippings)\\//.test(path));
			if (known.length !== Object.keys(disk).length) return false;
			for (const file of known) {
				if (!app.metadataCache.getFileCache(file) || (await app.vault.cachedRead(file)) !== disk[file.path]) return false;
			}
			return true;
		})()`;
		if (!(await this.app.until(isSame, 20000))) throw new Error('Obsidian does not see what is on disk.');
		// The properties are read a moment after the text.
		await new Promise((done) => setTimeout(done, 300));
	}

	stop() {
		return this.app.stop();
	}
}
