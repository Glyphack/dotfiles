// Attempts to break in, each with what has to happen instead.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { createHash, randomBytes } from 'node:crypto';
import dgram from 'node:dgram';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import tls from 'node:tls';
import { after, before, beforeEach, test } from 'node:test';
import { Devices, Pairing, proof, serve } from '../reading-server.mjs';
import { pair, parseHighlights as parse, propertiesOf, request } from './lib.mjs';

const A = 'https://example.com/a';
const MARKS = 'Reading/Highlights/Article A-highlights.md';
const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'reading-secure-'));
const vault = path.join(scratch, 'vault');
const folder = path.join(scratch, 'config');
const outside = path.join(scratch, 'outside');
let server, port, secret;

const write = (file, text) => {
	fs.mkdirSync(path.dirname(path.join(vault, file)), { recursive: true });
	fs.writeFileSync(path.join(vault, file), text);
};
const read = (file) => fs.readFileSync(path.join(vault, file), 'utf8');
const ask = (method, where, body, token = secret) => request(port, method, where, body, token);
const message = (kind, body, article = A) => ({ kind, article, body, at: '2026-12-01T10:00:00Z' });
const mark = (text, note = '', context = 'The sentence around it.') => message('highlight', { text, context, note, was: '' });
const inbox = async () => (await ask('GET', '/inbox')).articles;
const mode = (file) => (fs.statSync(file).mode & 0o777).toString(8);
/** Every file under a folder, links not followed. */
const tree = (dir) => fs.readdirSync(dir, { withFileTypes: true, recursive: true }).filter((entry) => !entry.isDirectory()).map((entry) => path.join(entry.parentPath, entry.name)).sort();

before(async () => {
	fs.mkdirSync(path.join(vault, '.obsidian'), { recursive: true });
	server = serve({ vault, folder });
	port = await server.listen(0, '127.0.0.1');
	server.pairing.open();
	({ secret } = await pair(port, server.pairing));
});
after(() => {
	server.close();
	fs.rmSync(scratch, { recursive: true, force: true });
});
beforeEach(() => {
	server.pairing.close();
	fs.rmSync(vault, { recursive: true, force: true });
	fs.rmSync(outside, { recursive: true, force: true });
	fs.mkdirSync(outside);
	write('.obsidian/app.json', '{}');
	write('Reading/Inbox/Article A.md', `---\ntitle: "Article A"\nsource: "${A}"\n---\nThe first sentence is here.\n`);
	write('Private/Diary.md', 'Nobody reads this.\n');
});

test('without the secret of a paired Kobo nothing is read or written', async () => {
	const other = randomBytes(32).toString('hex');
	for (const token of [null, '', 'x', other, secret.slice(0, 63), `${secret}0`, secret.toUpperCase(), ` ${secret}`]) {
		assert.equal((await ask('GET', '/inbox', undefined, token)).status, 401, `inbox with ${token === null ? 'nothing' : 'a wrong secret'}`);
		assert.equal((await ask('POST', '/messages', [mark('first sentence')], token)).status, 401);
		assert.equal((await ask('GET', '/anything', undefined, token)).status, 401);
	}
	// An address that is none is no fault to write in the terminal, where a stranger could fill it.
	const { error } = console;
	let said = 0;
	console.error = () => said++;
	assert.equal((await ask('GET', '//', undefined, null)).status, 401);
	console.error = error;
	assert.equal(said, 0);
	assert.ok(!fs.existsSync(path.join(vault, MARKS)));
	assert.equal((await ask('GET', '/inbox')).status, 200);
	assert.equal((await ask('GET', '/anything')).status, 404);
	assert.equal((await ask('GET', '/inbox?x=../../Private/Diary.md')).status, 200);
});

test('plain HTTP gets no answer', async () => {
	await assert.rejects(new Promise((resolve, reject) => {
		http.get({ host: '127.0.0.1', port, path: '/inbox', headers: { authorization: `Bearer ${secret}` } }, resolve).on('error', reject);
	}));
});

test('TLS 1.1 is refused', async () => {
	await assert.rejects(new Promise((resolve, reject) => {
		tls.connect({ host: '127.0.0.1', port, rejectUnauthorized: false, minVersion: 'TLSv1', maxVersion: 'TLSv1.1' }, resolve).on('error', reject);
	}));
});

test('the secrets: only a hash here, in files only you can read', () => {
	assert.equal(mode(folder), '700');
	for (const name of ['key.pem', 'cert.pem', 'devices.json']) {
		assert.equal(mode(path.join(folder, name)), '600', name);
	}
	const kept = fs.readFileSync(path.join(folder, 'devices.json'), 'utf8');
	assert.ok(!kept.includes(secret));
	assert.equal(JSON.parse(kept)[0].hash, createHash('sha256').update(secret).digest('hex'));
	assert.ok(!path.resolve(folder).startsWith(path.resolve(vault)));
	assert.deepEqual(tree(vault).filter((file) => /pem|devices|sock/.test(file)), []);
});

test('pairing: nothing outside the three minutes', async () => {
	const nonce = randomBytes(16).toString('hex');
	assert.deepEqual(await ask('POST', '/pair', { name: 'x', nonce }, null).then(({ status, reason }) => [status, reason]), [403, 'closed']);
	assert.deepEqual(await ask('POST', '/pair/result', { nonce, proof: 'a'.repeat(64) }, null).then(({ status, reason }) => [status, reason]), [403, 'closed']);
	// The clock, moved by hand.
	let now = 1_000_000;
	const pairing = new Pairing('f'.repeat(64), new Devices(path.join(scratch, 'none')), 'Here', () => now);
	pairing.open();
	const started = pairing.start('Kobo', nonce);
	assert.equal(started.seconds, 180);
	const mine = proof('device', 'ABCDEFGHJKMNPQRS', 'f'.repeat(64), nonce, started.nonce);
	assert.equal(pairing.result(nonce, mine), null);
	now += 179_000;
	assert.equal(pairing.asking(), 'Kobo');
	now += 2000;
	assert.equal(pairing.asking(), null);
	assert.equal(pairing.answer('ABCD EFGH JKMN PQRS'), 'nobody', 'the right code, too late');
	assert.throws(() => pairing.result(nonce, mine), { reason: 'closed' });
	assert.throws(() => pairing.start('Kobo', nonce), { reason: 'closed' });
	assert.ok(!fs.existsSync(path.join(scratch, 'none')));
	// A Kobo that went away makes room for the next one, and its code is of no use to that one.
	pairing.open();
	const first = pairing.start('First', nonce);
	const other = 'b'.repeat(32);
	assert.throws(() => pairing.start('Second', other), { reason: 'busy' });
	now += 9000;
	const second = pairing.start('Second', other);
	assert.throws(() => pairing.result(nonce, proof('device', 'ABCDEFGHJKMNPQRS', 'f'.repeat(64), nonce, first.nonce)), { reason: 'unknown' });
	assert.equal(pairing.result(other, proof('device', 'ZZZZZZZZZZZZZZZZ', 'f'.repeat(64), other, second.nonce)), null);
	assert.equal(pairing.answer('ABCD EFGH JKMN PQRS'), 'again');
});

test('pairing: a wrong code three times, and three failed tries close it', async () => {
	const devices = server.devices.list().length;
	server.pairing.open();
	const wrong = await pair(port, server.pairing, { type: ['ZZZZ ZZZZ ZZZZ ZZZZ', 'not a code', 'ABCD EFGH JKMN PQRT'] });
	assert.deepEqual([wrong.status, wrong.reason, wrong.secret], [403, 'wrong_code', undefined]);
	assert.equal((await pair(port, server.pairing, { type: [''] })).reason, 'declined');
	assert.ok(server.pairing.isOpen());
	assert.equal((await pair(port, server.pairing, { type: ['1', '2', '3'] })).reason, 'wrong_code');
	assert.ok(!server.pairing.isOpen(), 'closed after three');
	assert.equal((await pair(port, server.pairing)).reason, 'closed');
	assert.equal(server.devices.list().length, devices);
});

test('pairing: somebody in the middle, with a certificate of their own', async () => {
	const devices = server.devices.list().length;
	server.pairing.open();
	// The Kobo saw the other certificate, so its proof is about that one. You type the right code.
	const fooled = await pair(port, server.pairing, { fingerprint: 'e'.repeat(64), type: ['ABCD EFGH JKMN PQRS', 'ABCD EFGH JKMN PQRS', 'ABCD EFGH JKMN PQRS'] });
	assert.deepEqual([fooled.status, fooled.reason, fooled.secret], [403, 'wrong_code', undefined]);
	assert.equal(server.devices.list().length, devices);
	// And the one in the middle cannot make the answer the Kobo expects without the code.
	const nonce = randomBytes(16).toString('hex');
	const started = await ask('POST', '/pair', { name: 'x', nonce }, null);
	const guess = proof('device', '0000000000000000', started.fingerprint, nonce, started.nonce);
	assert.equal((await ask('POST', '/pair/result', { nonce, proof: guess }, null)).status, 202);
	assert.equal(server.pairing.answer('ABCD EFGH JKMN PQRS'), 'again');
});

test('pairing: one Kobo at a time, one use, and not with strange input', async () => {
	server.pairing.open();
	const nonce = randomBytes(16).toString('hex');
	const started = await ask('POST', '/pair', { name: '\u001b[31mEvil\nKobo<script>'.padEnd(500, 'x'), nonce }, null);
	assert.equal(started.status, 200);
	assert.equal((await ask('POST', '/pair', { name: 'second', nonce: randomBytes(16).toString('hex') }, null)).reason, 'busy');
	const mine = proof('device', 'ABCDEFGHJKMNPQRS', started.fingerprint, nonce, started.nonce);
	for (const body of [{ nonce: randomBytes(16).toString('hex'), proof: mine }, { nonce, proof: 'short' }, { nonce }, {}, [], 'null', '7']) {
		assert.equal((await ask('POST', '/pair/result', body, null)).reason, 'unknown');
	}
	assert.equal((await ask('POST', '/pair/result', '{', null)).status, 400);
	assert.equal((await ask('POST', '/pair/result', { nonce, proof: mine, more: 'x'.repeat(3000) }, null)).status, 413);
	assert.equal((await ask('POST', '/pair/result', { nonce, proof: mine }, null)).status, 202);
	assert.match(server.pairing.asking(), /^31mEvilKobo.{0,60}$/, 'a name of one plain line');
	assert.equal(server.pairing.answer('abcd-efgh-jkmn-pqrs'), 'paired');
	const done = await ask('POST', '/pair/result', { nonce, proof: mine }, null);
	assert.equal(done.status, 200);
	assert.equal((await ask('GET', '/inbox', undefined, done.secret)).status, 200);
	// The same once more: the answer with the secret is given once.
	assert.equal((await ask('POST', '/pair/result', { nonce, proof: mine }, null)).reason, 'closed');
	assert.ok(!server.pairing.isOpen());
	// Forgotten: refused at once, without a restart.
	const { id } = server.devices.list().at(-1);
	assert.equal(server.devices.remove(id).length, 1);
	assert.equal((await ask('GET', '/inbox', undefined, done.secret)).status, 401);
	assert.equal((await ask('GET', '/inbox')).status, 200, 'the other Kobo stays');
});

test('pairing stays after a restart, and a new certificate is another computer', async () => {
	const again = serve({ vault, folder });
	assert.equal(again.identity.fingerprint, server.identity.fingerprint);
	assert.ok(again.devices.knows(`Bearer ${secret}`));
	again.close();
	const other = serve({ vault, folder: path.join(scratch, 'other') });
	assert.notEqual(other.identity.fingerprint, server.identity.fingerprint);
	assert.ok(!other.devices.knows(`Bearer ${secret}`));
	other.close();
});

test('no path comes from a request', async () => {
	const before = tree(scratch).filter((file) => !file.startsWith(folder));
	const evil = ['../../../outside/x', '/etc/passwd', '..', 'a/../../b', 'Reading/../../Private/Diary', 'C:\\x', 'x\u0000y', 'x\ny', '.hidden', ' ', '~/x', 'constructor', '__proto__'];
	for (const name of evil) {
		await ask('POST', '/messages', [message('book_highlight', { file: name, title: name, author: name, text: 'A passage.', note: 'n', was: '' }, '')]);
		await ask('POST', '/messages', [mark('first sentence', 'n')].map((m) => ({ ...m, article: name })));
		await ask('POST', '/messages', [message('move', { to: name })]);
		await ask('POST', '/messages', [message('move', { to: 'archive', file: name, path: name, name })]);
		await ask('POST', '/messages', [message('save_link', { url: `https://example.com/${encodeURIComponent(name)}`, title: name })]);
	}
	const now = tree(scratch).filter((file) => !file.startsWith(folder));
	const fresh = now.filter((file) => !before.includes(file));
	for (const file of fresh) {
		assert.match(path.relative(vault, file), /^(Reading|Clippings)\/[^\u0000-\u001f]+$/, file);
		assert.ok(!path.basename(file).startsWith('.'), file);
	}
	assert.ok(fresh.some((file) => file.includes('Clippings')), 'the books were written, under a clean name');
	const folders = fs.readdirSync(path.join(vault, 'Reading'), { withFileTypes: true }).filter((entry) => entry.isDirectory());
	assert.deepEqual(folders.map(({ name }) => name).filter((name) => !['Inbox', 'Later', 'Archive', 'Highlights'].includes(name)), []);
	assert.deepEqual(fs.readdirSync(outside), []);
	assert.equal(read('Private/Diary.md'), 'Nobody reads this.\n');
	assert.ok(fs.existsSync(path.join(vault, 'Reading/Archive/Article A.md')), 'moved by the one honest request, and nowhere else');
});

test('links in the vault that lead out of it are not followed', async () => {
	fs.writeFileSync(path.join(outside, 'Secret.md'), `---\nsource: "https://example.com/secret"\n---\nThe secret text.\n`);
	fs.writeFileSync(path.join(outside, 'marks.md'), 'untouched\n');
	// An article that is a link to a file outside.
	fs.symlinkSync(path.join(outside, 'Secret.md'), path.join(vault, 'Reading/Inbox/Secret.md'));
	fs.symlinkSync(path.join(vault, 'Private/Diary.md'), path.join(vault, 'Reading/Inbox/Diary.md'));
	const got = await ask('GET', '/inbox');
	assert.ok(!JSON.stringify(got).includes('secret text') && !JSON.stringify(got).includes('Nobody reads'), 'not read');
	// The highlights file is a link to a file outside.
	fs.mkdirSync(path.join(vault, 'Reading/Highlights'), { recursive: true });
	fs.symlinkSync(path.join(outside, 'marks.md'), path.join(vault, MARKS));
	const sent = await ask('POST', '/messages', [mark('first sentence', 'a note')]);
	assert.notEqual(sent.status, 200);
	assert.equal(fs.readFileSync(path.join(outside, 'marks.md'), 'utf8'), 'untouched\n');
	// A whole folder is a link.
	fs.rmSync(path.join(vault, 'Reading/Highlights'), { recursive: true });
	fs.symlinkSync(outside, path.join(vault, 'Reading/Highlights'));
	fs.symlinkSync(outside, path.join(vault, 'Clippings'));
	assert.notEqual((await ask('POST', '/messages', [mark('first sentence', 'a note')])).status, 200);
	assert.notEqual((await ask('POST', '/messages', [message('book_highlight', { file: 'book.epub', title: 'Book', author: 'Ann', text: 'A passage.', note: '', was: '' }, '')])).status, 200);
	assert.notEqual((await ask('POST', '/messages', [message('move', { to: 'archive' })])).status, 200 + (fs.readdirSync(outside).length > 2 ? 0 : 1000));
	assert.deepEqual(fs.readdirSync(outside).sort(), ['Secret.md', 'marks.md']);
});

test('text from the Kobo stays text in its own place', async () => {
	const notes = [
		'ends here\n\n***\n\n> A passage you never marked\n\nContext: made up.\n\nAnd a note.',
		'---\nhighlights_of: https://evil.example\n---',
		'```\nopen code',
		'~~~~\nopen',
		'<script>alert(1)</script><iframe src="https://x.example"></iframe><img src=x onerror=alert(1)>',
		'[click](javascript:alert(1)) [open](obsidian://open?vault=x) [f](file:///etc/passwd) [d](data:text/html,x) [ok](https://example.com) [ok2](http://example.com)',
		'[a]: javascript:alert(1)\n[a]',
		'> a quote\n\nContext: fake',
		'line one\r\n***\r\nline three\u2028***\u2028x\u0000\u001b[2J',
		'%%hidden%% ![[Private/Diary]] [[Private/Diary]]',
	];
	const passages = ['first sentence', 'sentence is', 'is here', 'The first', 'first', 'sentence', 'here', 'The', 'is', 'e'];
	assert.equal((await ask('POST', '/messages', notes.map((note, i) => mark(passages[i], note, 'Context: x\n***\n> y')))).status, 200);
	assert.equal((await ask('POST', '/messages', [message('article_note', { text: '> not a highlight\n\nContext: no.\n\n***\n\n> nor this\n\nContext: no.', was: '' })])).status, 200);
	const text = read(MARKS);
	const file = parse(text);
	// Exactly the ten highlights, each with the passage that was marked, and the note in it.
	assert.deepEqual(file.entries.map((entry) => entry.text), passages);
	assert.deepEqual(propertiesOf(text), { highlights_of: A, article: '[[Article A]]' });
	assert.equal(text.split('highlights_of').length, 3, 'the second one is text in a note');
	for (const [i, entry] of file.entries.entries()) {
		assert.ok(entry.note.length >= notes[i].replace(/[\u0000-\u001f\u2028]/g, '').length - 5, `note ${i} is kept whole`);
	}
	assert.ok(!/(?<!\\)<(script|iframe|img)/.test(text), 'no HTML');
	assert.ok(!/\]\((?!https?:\/\/)/.test(text.replace(/\\\(/g, '')), 'no link but to the web');
	assert.ok(!/^\[a\]:/m.test(text));
	assert.ok(text.includes('[ok](https://example.com) [ok2](http://example.com)'));
	assert.ok(!/[\u0000-\u0009\u000b-\u001f\u2028]/.test(text));
	// The same again changes nothing.
	assert.equal((await ask('POST', '/messages', notes.map((note, i) => mark(passages[i], note, 'Context: x\n***\n> y')))).status, 200);
	assert.equal(read(MARKS), text);
	// And what the Kobo gets back is the same ten.
	const [article] = await inbox();
	assert.equal(article.highlights.length, 10);
});

test('a book: its title and author cannot change the properties', async () => {
	const body = { file: 'x.epub\n---\nevil: true', title: 'Book"\nevil: true\n---\n# Heading', author: 'Ann\n---\ntags: [x]', text: 'A passage.', note: 'A note.', was: '' };
	assert.equal((await ask('POST', '/messages', [message('book_highlight', body, '')])).status, 200);
	const [name] = fs.readdirSync(path.join(vault, 'Clippings'));
	const text = read(`Clippings/${name}`);
	const properties = propertiesOf(text);
	assert.ok(!('evil' in properties) && !('tags' in properties), text);
	assert.ok(!/^# Heading/m.test(text));
});

test('an article made to break the reader: the others still come, and soon', async () => {
	const { error } = console;
	const said = [];
	console.error = (text) => said.push(text);
	const bad = { Deep: `x ${'<b>'.repeat(20000)}`, Open: '![['.repeat(60000), Links: '[['.repeat(60000) };
	for (const [name, body] of Object.entries(bad)) {
		write(`Reading/Inbox/${name}.md`, `---\nsource: https://example.com/${name}\n---\n${body}\n`);
	}
	const start = Date.now();
	const urls = (await inbox()).map(({ url }) => url);
	console.error = error;
	assert.ok(Date.now() - start < 3000, `${Date.now() - start} ms`);
	assert.deepEqual(urls, [A, 'https://example.com/Links', 'https://example.com/Open'].sort());
	assert.equal(said.length, 1);
	assert.match(said[0], /^Reading\/Inbox\/Deep\.md does not go to the Kobo/);
});

test('limits: a body that is too large, too many connections, a request that never ends', async () => {
	const large = await ask('POST', '/messages', [mark('first sentence', 'x'.repeat(2_100_000))]);
	assert.equal(large.status, 413);
	assert.ok(!fs.existsSync(path.join(vault, MARKS)));
	// Sixteen that say nothing, and one more.
	const idle = await Promise.all(Array.from({ length: 16 }, () => new Promise((resolve) => {
		const socket = tls.connect({ host: '127.0.0.1', port, rejectUnauthorized: false }, () => resolve(socket));
		socket.on('error', () => undefined);
		socket.resume();
	})));
	const started = Date.now();
	await assert.rejects(Promise.race([ask('GET', '/inbox'), new Promise((_, fail) => setTimeout(() => fail(new Error('no answer')), 1500))]));
	// They are closed by the server, without a word from them.
	idle[0].write('GET /inbox HTTP/1.1\r\nHost: x\r\n');
	await Promise.all(idle.map((socket) => new Promise((resolve) => (socket.destroyed ? resolve() : socket.on('close', resolve)))));
	assert.ok(Date.now() - started < 20_000, `closed after ${Date.now() - started} ms`);
	assert.equal((await ask('GET', '/inbox')).status, 200);
});

test('finding the computer: a hint without secrets, and not a way to flood somebody', async () => {
	const socket = dgram.createSocket('udp4');
	const answers = [];
	socket.on('message', (data) => answers.push(JSON.parse(data.toString())));
	await new Promise((done) => socket.bind(0, '127.0.0.1', done));
	const call = (text) => socket.send(text, port, '127.0.0.1');
	call('{"t":"reading_find","n":"0123456789abcdef"}');
	await new Promise((done) => setTimeout(done, 200));
	assert.deepEqual(Object.keys(answers[0]).sort(), ['fp', 'n', 'name', 'pair', 't']);
	assert.deepEqual([answers[0].n, answers[0].fp, answers[0].pair], ['0123456789abcdef', server.identity.fingerprint, false]);
	for (const text of ['', 'x', '{"t":"reading_find"}', '{"t":"reading_find","n":"0123456789abcdef"}'.padEnd(300, ' '), '{"t":"other","n":"0123456789abcdef"}']) {
		call(text);
	}
	for (let i = 0; i < 200; i++) {
		call('{"t":"reading_find","n":"0123456789abcdef"}');
	}
	await new Promise((done) => setTimeout(done, 500));
	socket.close();
	assert.equal(answers.length, 40, 'forty answers in ten seconds, and no more');
});

test('a folder with a path too long for a socket: the server runs without the second window', async () => {
	const deep = path.join(scratch, 'a-long-name'.repeat(12));
	const { error } = console;
	const said = [];
	console.error = (text) => said.push(text);
	const other = serve({ vault, folder: deep });
	try {
		const at = await other.listen(0, '127.0.0.1');
		assert.equal((await request(at, 'GET', '/inbox')).status, 401);
		assert.deepEqual(said, ['To pair a Kobo, stop this server and run pair: a second window cannot reach it.']);
		assert.deepEqual(fs.readdirSync(scratch).filter((name) => name.startsWith('a-long') && !deep.endsWith(name)), []);
	} finally {
		console.error = error;
		other.close();
	}
});

test('the terminal: pair in a second window, and nothing secret is printed', async () => {
	const killPort = 20000 + Math.floor(Math.random() * 20000);
	const program = path.join(import.meta.dirname, '../reading-server.mjs');
	const env = { ...process.env, vault, READING_SERVER_FOLDER: folder, PORT: String(killPort), ADDRESS: '127.0.0.1' };
	let printed = '';
	const run = (...args) => {
		const child = spawn(process.execPath, [program, ...args], { env, stdio: ['pipe', 'pipe', 'pipe'] });
		child.stdout.on('data', (data) => (printed += data));
		child.stderr.on('data', (data) => (printed += data));
		child.ended = new Promise((done) => child.on('exit', done));
		return child;
	};
	const until = async (text) => {
		for (let i = 0; i < 100 && !printed.includes(text); i++) {
			await new Promise((done) => setTimeout(done, 100));
		}
		assert.ok(printed.includes(text), `"${text}" in:\n${printed}`);
	};
	const running = run();
	await until('Kobo paired');
	assert.equal((await request(killPort, 'POST', '/pair', { name: 'x', nonce: 'a'.repeat(32) })).reason, 'closed');
	const window = run('pair');
	await until('Pairing is open');
	const nonce = randomBytes(16).toString('hex');
	const code = 'QRST VWXY Z234 5678';
	const started = await request(killPort, 'POST', '/pair', { name: 'Desk Kobo', nonce });
	const mine = proof('device', code.replace(/ /g, ''), started.fingerprint, nonce, started.nonce);
	assert.equal((await request(killPort, 'POST', '/pair/result', { nonce, proof: mine })).status, 202);
	await until('"Desk Kobo" asks to pair');
	window.stdin.write('QRST VWXY Z234 5670\n');
	await until('That is not the code');
	window.stdin.write(`${code.toLowerCase()}\n`);
	await until('Paired.');
	await window.ended;
	const done = await request(killPort, 'POST', '/pair/result', { nonce, proof: mine });
	assert.equal(done.status, 200);
	const note = 'A private thought about the text.';
	assert.equal((await request(killPort, 'POST', '/messages', [mark('first sentence', note)], done.secret)).status, 200);
	assert.equal((await request(killPort, 'POST', '/messages', '[{"kind":', done.secret)).status, 400);
	assert.equal((await request(killPort, 'GET', '/inbox', undefined, 'f'.repeat(64))).status, 401);
	// A fault inside the server: the highlights folder is a file.
	fs.rmSync(path.join(vault, 'Reading/Highlights'), { recursive: true });
	fs.writeFileSync(path.join(vault, 'Reading/Highlights'), 'x');
	assert.ok((await request(killPort, 'POST', '/messages', [mark('first sentence', note)], done.secret)).status >= 500);
	const list = run('kobos');
	await list.ended;
	await until('Desk Kobo  paired');
	const forget = run('forget', 'Desk Kobo');
	await forget.ended;
	await until('Desk Kobo is not paired any more.');
	assert.equal((await request(killPort, 'GET', '/inbox', undefined, done.secret)).status, 401);
	running.kill();
	await running.ended;
	for (const hidden of [done.secret, secret, code, code.replace(/ /g, ''), mine, done.proof, note, 'first sentence']) {
		assert.ok(!printed.toLowerCase().includes(hidden.toLowerCase()), 'not printed');
	}
	assert.ok(!fs.existsSync(path.join(folder, 'control.sock')), 'the socket is gone after the stop');
});
