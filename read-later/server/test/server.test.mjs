// The server on a scratch vault, asked as the Kobo asks it.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { after, before, beforeEach, test } from 'node:test';
import { Files, htmlOf, serve } from '../reading-server.mjs';
import { pair, request } from './lib.mjs';
import { SAMPLES } from './samples.mjs';

const A = 'https://example.com/a';
const MARKS = 'Reading/Highlights/Article A-highlights.md';
const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'reading-server-'));
const vault = path.join(scratch, 'vault');
const folder = path.join(scratch, 'config');
let server, port, secret;

const write = (file, text) => {
	fs.mkdirSync(path.dirname(path.join(vault, file)), { recursive: true });
	fs.writeFileSync(path.join(vault, file), text);
};
const read = (file) => fs.readFileSync(path.join(vault, file), 'utf8');
const exists = (file) => fs.existsSync(path.join(vault, file));
const article = (source, title, body = 'The first sentence is here. The second one has the word lantern in it.') =>
	`---\ntitle: "${title}"\nsource: "${source}"\nauthor:\n  - "[[Ann Lee]]"\nsite: Example\n---\n${body}\n`;
const ask = (method, where, body, token = secret) => request(port, method, where, body, token);
const send = (...messages) => ask('POST', '/messages', messages);
const message = (kind, body, url = A, at = '2026-12-01T10:00:00Z') => ({ kind, article: url, body, at });
const mark = (text, note = '', was = '', context = 'The sentence around it.') => message('highlight', { text, context, note, was });
const inbox = async () => (await ask('GET', '/inbox')).articles;
const count = (text, part) => text.split(part).length - 1;

before(async () => {
	server = serve({ vault: (write('.obsidian/app.json', '{}'), vault), folder });
	port = await server.listen(0, '127.0.0.1');
	server.pairing.open();
	({ secret } = await pair(port, server.pairing));
	assert.match(secret, /^[0-9a-f]{64}$/);
});
after(() => {
	server.close();
	fs.rmSync(scratch, { recursive: true, force: true });
});
beforeEach(() => {
	fs.rmSync(vault, { recursive: true, force: true });
	write('.obsidian/app.json', '{}');
	write('Reading/Inbox/Article A.md', article(A, 'Article A'));
	write('Reading/Later/Waits.md', article('https://example.com/waits', 'Waits'));
});

test('the Inbox: what is in the folder now, with highlights and position', async () => {
	write('Reading/Inbox/Video.md', article('https://www.youtube.com/watch?v=1', 'Video'));
	write('Reading/Inbox/No source.md', 'Just a note.');
	write('Reading/Inbox/Tracked.md', article('https://example.com/t?utm_source=x&id=2', 'Tracked'));
	write(MARKS, `---\nhighlights_of: ${A}\n---\n\nAbout it all.\n\n***\n\n> lantern\n\nContext: The second one has the word lantern in it.\n\nMy note.\n\n***\n`);
	write('Reading/progress.json', JSON.stringify({ [A]: { progress: 0.4, at: '2026-12-01T09:00:00.000Z' } }));
	const articles = await inbox();
	assert.deepEqual(articles.map(({ url }) => url), [A, 'https://example.com/t?id=2']);
	assert.deepEqual(articles[0], {
		url: A, title: 'Article A', author: 'Ann Lee', site: 'Example', note: 'About it all.',
		highlights: [{ text: 'lantern', context: 'The second one has the word lantern in it.', note: 'My note.' }],
		progress: 0.4, progress_at: '2026-12-01T09:00:00.000Z',
		html: '<p dir="auto">The first sentence is here. The second one has the word lantern in it.</p>',
	});
	// Moved on the computer: gone from the answer, nothing else needed.
	fs.renameSync(path.join(vault, 'Reading/Inbox/Article A.md'), path.join(vault, 'Reading/Archive.md'));
	assert.deepEqual((await inbox()).map(({ url }) => url), ['https://example.com/t?id=2']);
});

test('the Inbox is not sent again to a Kobo that has it', async () => {
	const get = (etag, token = secret) => request(port, 'GET', '/inbox', undefined, token, etag && { 'if-none-match': etag });
	const first = await get();
	assert.match(first.etag, /^"[0-9a-f]{64}"$/);
	const again = await get(first.etag);
	assert.deepEqual([again.status, again.etag, again.articles], [304, first.etag, undefined]);
	await send(message('progress', { value: 0.5 }));
	const changed = await get(first.etag);
	assert.deepEqual([changed.status, changed.articles[0].progress], [200, 0.5]);
	assert.equal((await get(changed.etag)).status, 304);
	assert.equal((await get(changed.etag, null)).status, 401);
	assert.equal((await send()).etag, undefined);
});

test('a highlight, its note, and the same again', async () => {
	assert.equal((await send(mark('lantern'))).ok, true);
	assert.match(read(MARKS), /^---\nhighlights_of: "https:\/\/example.com\/a"\narticle: "\[\[Article A\]\]"\n---\n\n\*\*\*\n\n> lantern\n\nContext: The sentence around it.\n\n\*\*\*\n$/);
	const once = read(MARKS);
	await send(mark('lantern'));
	assert.equal(read(MARKS), once);
	await send(mark('lantern', 'first note'));
	await send(mark('lantern', 'first note'));
	await send(mark('lantern', 'second note', 'first note'));
	assert.equal(count(read(MARKS), '> lantern'), 1);
	assert.deepEqual((await inbox())[0].highlights, [{ text: 'lantern', context: 'The sentence around it.', note: 'second note' }]);
});

test('a note that the Kobo did not know stays', async () => {
	await send(mark('lantern', 'from the Kobo'));
	write(MARKS, read(MARKS).replace('from the Kobo', 'changed in Obsidian'));
	await send(mark('lantern', 'changed on the Kobo', 'from the Kobo'));
	assert.equal((await inbox())[0].highlights[0].note, 'changed in Obsidian\n\nchanged on the Kobo');
	// The Kobo died after sending and sends the highlight again, as if it were new.
	await send(mark('lantern', 'changed on the Kobo', ''));
	await send(mark('lantern', 'a third text', ''));
	assert.equal((await inbox())[0].highlights[0].note, 'changed in Obsidian\n\nchanged on the Kobo\n\na third text');
	await send(message('unhighlight', { text: 'lantern', context: 'The sentence around it.', was: 'changed on the Kobo' }));
	assert.equal((await inbox())[0].highlights.length, 1);
});

test('removing a highlight, and the note about the article', async () => {
	await send(mark('lantern', 'a note'), mark('first sentence'));
	await send(message('unhighlight', { text: 'lantern', context: 'The sentence around it.', was: 'a note' }));
	await send(message('unhighlight', { text: 'lantern', context: 'The sentence around it.', was: 'a note' }));
	assert.deepEqual((await inbox())[0].highlights.map(({ text }) => text), ['first sentence']);
	await send(message('article_note', { text: 'About all of it.', was: '' }));
	await send(message('article_note', { text: 'About all of it, again.', was: 'About all of it.' }));
	assert.equal((await inbox())[0].note, 'About all of it, again.');
});

test('the position: the last one read wins, and never from the future', async () => {
	await send(message('progress', { value: 0.5 }, A, '2026-12-02T10:00:00Z'));
	await send(message('progress', { value: 0.2 }, A, '2026-12-01T10:00:00Z'));
	assert.equal((await inbox())[0].progress, 0.5);
	await send(message('progress', { value: 0.7 }, A, '2999-01-01T00:00:00Z'));
	const [{ progress, progress_at }] = await inbox();
	assert.equal(progress, 0.7);
	assert.ok(Date.parse(progress_at) <= Date.now());
});

test('finished goes to Archive, with its highlights kept and its position gone', async () => {
	await send(mark('lantern', 'kept'), message('progress', { value: 1 }), message('move', { to: 'archive' }));
	assert.equal(exists('Reading/Archive/Article A.md'), true);
	assert.equal(exists('Reading/Inbox/Article A.md'), false);
	assert.equal(read('Reading/progress.json').includes(A), false);
	assert.match(read(MARKS), /kept/);
	assert.deepEqual(await inbox(), []);
	// Again, and a late position: nothing changes.
	await send(message('move', { to: 'archive' }), message('progress', { value: 0.3 }, A, '2026-12-05T10:00:00Z'));
	assert.deepEqual(fs.readdirSync(path.join(vault, 'Reading/Archive')), ['Article A.md']);
	assert.equal(read('Reading/progress.json').includes(A), false);
	// A highlight that was still on the Kobo arrives after the move.
	await send(mark('first sentence', 'late'));
	assert.match(read(MARKS), /late/);
	await send(message('move', { to: 'later' }));
	assert.equal(exists('Reading/Later/Article A.md'), true);
});

test('a name that is taken in the other folder', async () => {
	write('Reading/Archive/Article A.md', article('https://example.com/other', 'Other'));
	await send(message('move', { to: 'archive' }));
	assert.equal(exists('Reading/Archive/Article A 1.md'), true);
	assert.match(read('Reading/Archive/Article A.md'), /other/);
});

test('a saved link goes on the list once, and an archived one comes back', async () => {
	const link = (url) => ({ kind: 'save_link', article: '', body: { url }, at: '' });
	await send(link('https://example.com/new?utm_source=x'));
	await send(link('https://example.com/new'));
	assert.equal(read('Reading/Links.md'), '- [ ] https://example.com/new\n');
	await send(link(A));
	assert.equal(count(read('Reading/Links.md'), 'https://'), 1);
	write('Reading/Archive/Old.md', article('https://example.com/old', 'Old'));
	await send(link('https://example.com/old'));
	assert.equal(exists('Reading/Later/Old.md'), true);
});

test('highlights of your own books go to Clippings, never outside it', async () => {
	const book = (file, title, text, note = '') =>
		({ kind: 'book_highlight', article: '', body: { file, title, author: 'An Author', text, context: 'Around.', note, was: '' }, at: '' });
	await send(book('walks.epub', 'Walks', 'a passage'), book('walks.epub', 'Walks', 'a passage', 'noted'), book('walks.epub', 'Walks', 'another'));
	const text = read('Clippings/Walks.md');
	assert.match(text, /^---\nbook: "Walks"\nauthor: "An Author"\nfile: "walks.epub"\n---/);
	assert.equal(count(text, '> a passage'), 1);
	assert.match(text, /noted/);
	await send(book('x.epub', '../../../Outside/../Name', 'a passage'));
	assert.deepEqual(fs.readdirSync(vault).sort(), ['.obsidian', 'Clippings', 'Reading']);
	assert.deepEqual(fs.readdirSync(scratch).sort(), ['config', 'vault']);
	const files = new Files(vault);
	assert.throws(() => files.read('../outside.md'), /not in Reading or Clippings/);
	assert.throws(() => files.edit('Notes/mine.md', () => 'x'), /not in Reading or Clippings/);
	assert.throws(() => files.edit('Reading/../../mine.md', () => 'x'), /not in Reading or Clippings/);
});

test('a change that cannot be used is refused, and the others are applied', async () => {
	const answer = await send(mark('lantern'), message('move', { to: 'nowhere' }), { kind: 'strange', article: A, body: {} }, mark('first sentence'));
	assert.equal(answer.status, 400);
	assert.match(answer.error, /"to"/);
	assert.deepEqual((await inbox())[0].highlights.map(({ text }) => text), ['lantern', 'first sentence']);
	assert.equal((await ask('POST', '/messages', 'not json')).status, 400);
	assert.equal((await ask('POST', '/messages', { kind: 'highlight' })).status, 400);
	assert.equal((await send(mark('x', '', '', ''), message('highlight', { text: 'y' }, 'no address'))).status, 400);
});

test('what you typed in the file stays, also when it changes while the server writes', async () => {
	await send(mark('lantern', 'a note'));
	write(MARKS, `${read(MARKS)}\nTyped by hand at the end, without a rule.\n`);
	await send(mark('first sentence'));
	assert.match(read(MARKS), /Typed by hand at the end, without a rule\./);
	assert.equal((await inbox())[0].highlights.length, 2);
	// Somebody saves the file between the moment it was read and the moment it is written.
	const files = new Files(vault);
	let times = 0;
	files.edit(MARKS, (text) => {
		if (times++ === 0) write(MARKS, `${text}\nTyped in that moment.\n`);
		return `${text}\nFrom the server.\n`;
	});
	assert.equal(times, 2);
	assert.match(read(MARKS), /Typed in that moment\.\n\nFrom the server\.\n$/);
	assert.deepEqual(fs.readdirSync(path.join(vault, 'Reading/Highlights')), ['Article A-highlights.md']);
});

test('many requests at the same time', async () => {
	const answers = await Promise.all(Array.from({ length: 40 }, (_, i) => send(mark(`passage ${i}`, `note ${i}`))));
	assert.ok(answers.every(({ ok }) => ok));
	const { highlights } = (await inbox())[0];
	assert.equal(highlights.length, 40);
	assert.equal(new Set(highlights.map(({ text }) => text)).size, 40);
});

test('files that iCloud keeps elsewhere: nothing is concluded from what is missing', async () => {
	write('Reading/Inbox/.Evicted.md.icloud', 'placeholder');
	const answer = await ask('GET', '/inbox');
	assert.equal(answer.status, 503);
	assert.match(answer.error, /iCloud/);
	fs.rmSync(path.join(vault, 'Reading/Inbox/.Evicted.md.icloud'));
	// The highlights file may be the one that is missing: no second one is made.
	write('Reading/Highlights/.Article A-highlights.md.icloud', 'placeholder');
	assert.equal((await send(mark('lantern'))).status, 503);
	assert.equal((await ask('GET', '/inbox')).status, 503);
	assert.equal(exists(MARKS), false);
	write('Reading/.progress.json.icloud', 'placeholder');
	fs.rmSync(path.join(vault, 'Reading/Highlights/.Article A-highlights.md.icloud'));
	assert.equal((await send(message('progress', { value: 0.5 }))).status, 503);
	// An old article that is not here does not stop the rest.
	fs.rmSync(path.join(vault, 'Reading/.progress.json.icloud'));
	write('Reading/Archive/.Old.md.icloud', 'placeholder');
	assert.equal((await send(mark('lantern'), message('progress', { value: 0.5 }), message('move', { to: 'later' }, 'https://example.com/unknown'))).ok, true);
});

test('the text for the Kobo', () => {
	assert.equal(htmlOf(''), '');
	assert.equal(htmlOf('A [link](https://e.com/?a=1&b=2) and ![[file.png]] and [[Note|a note]].'),
		'<p dir="auto">A <a href="https://e.com/?a=1&amp;b=2">link</a> and  and a note.</p>');
	assert.equal(htmlOf('```js\na < b\n```'), '<pre><code>a &lt; b\n</code></pre>');
	assert.equal(htmlOf('- [x] done\n\nIt costs $5 and $6, but $a^2$ is math.'),
		'<ul>\n<li dir="auto">done</li>\n</ul>\n<p dir="auto">It costs $5 and $6, but <span>a^2</span> is math.</p>');
	assert.equal(htmlOf('<script>alert(1)</script><p onclick="x()">text</p><a href="javascript:x">link</a>'), '<p dir="auto">text</p>link');
	for (const markdown of Object.values(SAMPLES)) {
		assert.doesNotMatch(htmlOf(markdown), /&(?!amp;|lt;|gt;|quot;|#160;)/);
	}
});

test('the server is killed while it works, started again, and told everything once more', async () => {
	const killPort = 20000 + Math.floor(Math.random() * 20000);
	const start = () => new Promise((resolve, reject) => {
		const child = spawn(process.execPath, [path.join(import.meta.dirname, '../reading-server.mjs')], {
			env: { ...process.env, vault, READING_SERVER_FOLDER: folder, PORT: String(killPort), ADDRESS: '127.0.0.1' },
			stdio: ['ignore', 'pipe', 'inherit'],
		});
		child.stdout.on('data', (data) => String(data).includes('Kobo paired') && resolve(child));
		child.ended = new Promise((done) => child.on('exit', done));
		void child.ended.then((code) => code && reject(new Error('The server does not start.')));
	});
	const post = (messages) => request(killPort, 'POST', '/messages', messages, secret).then(({ ok }) => ok === true, () => false);
	const batches = Array.from({ length: 30 }, (_, batch) => Array.from({ length: 10 }, (_, i) => mark(`mark ${batch}-${i}`, `note ${batch}-${i}`)));
	for (let round = 0; round < 3; round++) {
		const child = await start();
		const sent = Promise.all(batches.map(post));
		setTimeout(() => child.kill('SIGKILL'), 40 + round * 40);
		await sent;
		await child.ended;
		// Whole or not at all: the file can always be read.
		assert.doesNotThrow(() => new Files(vault).notes('Reading/Highlights'));
	}
	const child = await start();
	assert.ok((await Promise.all(batches.map(post))).every(Boolean));
	child.kill();
	await child.ended;
	const text = read(MARKS);
	for (const batch of batches) {
		for (const { body } of batch) {
			assert.equal(count(text, `> ${body.text}\n`), 1, body.text);
			assert.equal(count(text, `${body.note}\n`), 1, body.note);
		}
	}
});
