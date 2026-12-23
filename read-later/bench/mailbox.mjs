// The real server code on a SQLite file, with something in front of it that can go wrong.
import { spawn } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';

const WORKER = process.env.WORKER ?? path.join(import.meta.dirname, '../api');
const DATA = path.join(import.meta.dirname, `data-server-${process.env.SLOT ?? 0}`);

export class Mailbox {
	/** Made up, new each time, and good for nothing else. */
	token = randomBytes(24).toString('hex');
	/** What Dots asked: "PUT /inbox" and so on. */
	log = [];
	/** (what) => 'cut' | 'lost' | 'hold' | { status, body } | undefined */
	trouble = () => undefined;
	held = [];
	/** Every message that Obsidian got, by its number. */
	given = new Map();
	/** How many requests there are now, and were at most. */
	busy = 0;
	most = 0;

	static async start() {
		const mailbox = new Mailbox();
		fs.rmSync(DATA, { recursive: true, force: true });
		fs.mkdirSync(DATA);
		mailbox.process = spawn(process.execPath, ['--import', 'tsx', 'local/server.ts'], {
			cwd: WORKER,
			env: { ...process.env, TOKEN: mailbox.token, PORT: '0', DATABASE_FILE: path.join(DATA, 'mailbox.sqlite') },
			stdio: ['ignore', 'pipe', 'inherit'],
		});
		mailbox.real = await new Promise((resolve, reject) => {
			mailbox.process.stdout.on('data', (data) => {
				const address = /http:\/\/[\d.:]+\d/.exec(data)?.[0];
				if (address) resolve(address);
			});
			mailbox.process.on('exit', () => reject(new Error('The server does not start.')));
		});
		await mailbox.open();
		return mailbox;
	}

	async open(port = 0) {
		this.front = http.createServer((request, response) => void this.pass(request, response));
		await new Promise((done) => this.front.listen(port, '127.0.0.1', done));
		this.port = this.front.address().port;
		this.address = `http://127.0.0.1:${this.port}`;
	}

	close() {
		this.front.closeAllConnections();
		return new Promise((done) => this.front.close(done));
	}

	async pass(request, response) {
		this.most = Math.max(this.most, ++this.busy);
		response.on('close', () => this.busy--);
		const chunks = [];
		for await (const chunk of request) chunks.push(chunk);
		const what = `${request.method} ${request.url.split('?')[0]}`;
		this.log.push(what);
		const trouble = this.trouble(what);
		if (trouble === 'cut') return request.socket.destroy();
		if (trouble === 'hold') return void this.held.push(what);
		if (trouble?.status) return response.writeHead(trouble.status, { 'content-type': 'text/html' }).end(trouble.body);
		const answer = await fetch(this.real + request.url, {
			method: request.method,
			headers: { authorization: request.headers.authorization ?? '', 'content-type': 'application/json' },
			body: chunks.length ? Buffer.concat(chunks) : undefined,
		}).catch(() => null);
		if (!answer) return request.socket.destroy();
		const body = Buffer.from(await answer.arrayBuffer());
		if (trouble === 'lost') return request.socket.destroy();
		if (what === 'GET /messages') JSON.parse(body).messages?.forEach((message) => this.given.set(message.id, message));
		response.writeHead(answer.status, { 'content-type': 'application/json' }).end(body);
	}

	/** Asks the server itself, as the Kobo does. */
	async ask(method, where, body) {
		const answer = await fetch(this.real + where, {
			method,
			headers: { authorization: `Bearer ${this.token}` },
			body: body && JSON.stringify(body),
		});
		if (!answer.ok) throw new Error(`${method} ${where}: ${answer.status} ${await answer.text()}`);
		return answer.json();
	}

	send = (messages) => this.ask('POST', '/messages', [messages].flat());
	messages = async () => (await this.ask('GET', '/messages')).messages;
	inbox = () => this.ask('GET', '/inbox');
	articles = async () => (await this.inbox()).articles;
	article = async (url) => (await this.articles()).find((article) => article.url === url);

	async stop() {
		await this.close();
		this.process.kill();
	}
}
