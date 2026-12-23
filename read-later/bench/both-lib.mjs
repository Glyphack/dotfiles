// The real Obsidian, the real server code and the real plugin in KOReader, side by side.
import { execFileSync, spawn } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { Mailbox } from './mailbox.mjs';
import { Obsidian, SLOT, sleep } from './lib.mjs';

// Not in this folder: the path of the server's control socket must stay short.
const WORK = path.join(os.tmpdir(), `read-later-bench-${SLOT}`);

/** The Kobo. Every function of kobo/hand.lua: `await kobo.do('sync')`. */
export class Kobo {
	/** Where the server is, for Obsidian. New each time KOReader starts. */
	address = '';
	deaths = 0;
	/** Folders of other plugins next to this one. */
	also = [];
	/** How often each thing was done, and in how many ms. */
	spent = {};

	/** `setup` gets the folder of the run, before anything starts in it. */
	static async start(setup, also = []) {
		const kobo = new Kobo();
		kobo.also = also;
		fs.rmSync(WORK, { recursive: true, force: true });
		execFileSync(path.join(import.meta.dirname, 'kobo/prepare.sh'), [WORK]);
		setup?.(WORK);
		kobo.server = http.createServer((request, response) => void kobo.answer(request, response));
		await new Promise((done) => kobo.server.listen(0, '127.0.0.1', done));
		fs.mkdirSync(path.join(WORK, 'run/out'), { recursive: true });
		fs.writeFileSync(path.join(WORK, 'run/out/hand.txt'), `http://127.0.0.1:${kobo.server.address().port}/`);
		await kobo.open();
		return kobo;
	}

	/** Also after it died: with the same library, books and server database. */
	async open() {
		const bench = path.join(WORK, 'read-later/kobo/bench');
		const hello = new Promise((resolve) => (this.onHello = resolve));
		this.process = spawn(
			path.join(bench, 'run.sh'),
			['--quiet', '--home', path.join(WORK, 'run'), ...this.also.flatMap((folder) => ['--also', folder]), path.join(bench, 'scenarios/hand.lua')],
			{ env: { ...process.env, BENCH_WORKER_DIR: path.join(WORK, 'worker') }, stdio: ['ignore', 'pipe', 'pipe'] },
		);
		let said = '';
		this.process.stdout.on('data', (data) => (said += data));
		this.process.stderr.on('data', (data) => (said += data));
		this.ended = new Promise((done) =>
			this.process.on('exit', (code) => {
				this.said = said;
				const { job } = this;
				this.job = null;
				job?.resolve({ died: true, code });
				done(code);
			}),
		);
		this.address = await Promise.race([hello, this.ended.then(() => null)]);
		if (!this.address) throw new Error(`KOReader does not start: ${this.said.slice(-1500)}`);
	}

	async answer(request, response) {
		const chunks = [];
		for await (const chunk of request) chunks.push(chunk);
		const { hello, answer } = JSON.parse(Buffer.concat(chunks).toString());
		if (hello) this.onHello(hello);
		if (answer && this.job?.isSent) {
			const { job } = this;
			this.job = null;
			job.resolve(answer);
		}
		for (let i = 0; i < 4 && !this.job; i++) await sleep(5);
		const next = this.job && !this.job.isSent ? this.job : null;
		if (next) next.isSent = true;
		response.end(JSON.stringify(next ? next.request : { what: 'wait' }));
	}

	/** What it answers. A Kobo that dies on purpose is started again: { died: true }. */
	async do(what, request = {}) {
		const began = Date.now();
		const answer = await new Promise((resolve) => (this.job = { request: { ...request, what }, resolve }));
		const spent = (this.spent[what] ??= [0, 0]);
		spent[0]++;
		spent[1] += Date.now() - began;
		if (!answer.died) return answer;
		if (!this.mayDie) throw new Error(`KOReader stopped at ${what}: ${this.said.slice(-2500)}`);
		this.mayDie = false;
		this.deaths++;
		await this.ended;
		await this.open();
		this.onRestart?.(this.address);
		return answer;
	}

	async stop() {
		if (this.process.exitCode === null) {
			void this.do('stop').catch(() => undefined);
			await Promise.race([this.ended, sleep(15000)]);
			this.process.kill();
		}
		this.server.closeAllConnections();
		this.server.close();
	}
}

const READING = 'app.plugins.plugins.dots.reading';

/** Obsidian, with the line to the server that can be cut (mailbox.mjs). */
export class Desk {
	line = new Mailbox();
	kills = 0;

	static async start(address) {
		const desk = new Desk();
		await desk.line.open();
		desk.connect(address);
		desk.app = await Obsidian.start();
		await desk.app.eval(`(async () => {
			const { dots } = app.plugins.plugins;
			app.secretStorage.setSecret('reading-server', 'the bench adds the real one');
			Object.assign(dots.settings, { readingServer: '${desk.line.address}', readingSecret: 'reading-server' });
			await dots.saveSettings();
		})()`);
		return desk;
	}

	connect(address) {
		this.line.real = address;
	}

	run(code) {
		return this.app.eval(`(async () => { const reading = ${READING}; ${code} })()`);
	}

	async idle() {
		await this.run('await reading.sync.queue;');
		if (!(await this.app.until(`!${READING}.isFetching`, 90000))) {
			throw new Error('Obsidian does not finish its sync');
		}
	}

	/** Returns why it failed, or nothing. */
	async sync() {
		await this.idle();
		const failure = await this.run(`
			const { sync } = reading;
			return sync.sync(sync.account()).then(() => '', (error) => String(error.message));`);
		await this.idle();
		return failure;
	}

	/** Another app comes to the front. */
	async leave() {
		await this.idle();
		await this.run('await reading.sync.leave();');
	}

	/** The app is stopped dead while a request is on its way. */
	async kill(what) {
		this.line.held = [];
		this.line.trouble = (asked) => (asked === what ? 'hold' : undefined);
		void this.run('const { sync } = reading; sync.sync(sync.account()).catch(() => undefined);').catch(() => undefined);
		for (let i = 0; i < 50 && !this.line.held.length; i++) await sleep(100);
		const isHeld = this.line.held.length > 0;
		this.app.process.kill('SIGKILL');
		await this.app.stop();
		this.line.trouble = () => undefined;
		this.kills++;
		this.app = await Obsidian.start();
		await this.app.until(`!!${READING}?.sync`);
		await this.idle();
		return isHeld;
	}

	async stop() {
		await this.app?.stop();
		await this.line.close();
	}
}
