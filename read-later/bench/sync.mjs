// The sync with the real server code: every kind of message, and everything that can go wrong halfway.
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { Mailbox } from './mailbox.mjs';
import { Obsidian, VAULT, exists, freshVault, list, read, sleep, write } from './lib.mjs';
import { LONG, SHORT, note } from './articles.mjs';

let failed = 0;
const check = (what, ok, detail = '') => {
	if (!ok) failed++;
	console.log(`${ok ? 'ok  ' : 'FAIL'} ${what}${ok ? '' : ` ${typeof detail === 'string' ? detail : JSON.stringify(detail)}`}`);
};
const LONG_URL = 'https://example.com/long';
const MARKS = 'Reading/Highlights/The long read-highlights.md';
const BOOK = 'Clippings/A Book Who  What.md';
const at = (minutes = 0) => new Date(Date.now() + minutes * 60000).toISOString().replace(/\.\d+Z/, 'Z');
const count = (text, part) => text.split(part).length - 1;

/** Every note and list in the vault. What is open on screen is not in it. */
function vault() {
	const files = {};
	for (const file of fs.readdirSync(VAULT, { recursive: true })) {
		if (file.startsWith('.') || !fs.statSync(path.join(VAULT, file)).isFile()) continue;
		files[file] = `${fs.statSync(path.join(VAULT, file)).mtimeMs}\n${read(file)}`;
	}
	return files;
}
const changed = (before, after = vault()) =>
	[...new Set([...Object.keys(before), ...Object.keys(after)])].filter((file) => before[file] !== after[file]);

const web = http.createServer((request, response) =>
	response.writeHead(200, { 'content-type': 'text/html' }).end(
		`<title>From the Kobo</title><article><h1>From the Kobo</h1>${'<p>Every reader leaves something behind in the margin of a page.</p>'.repeat(9)}</article>`,
	),
);
await new Promise((done) => web.listen(8766, '127.0.0.1', done));

const server = await Mailbox.start();
freshVault();
write('Note.md', 'A normal note.\n');
write('Reading/Inbox/The long read.md', LONG);
write('Reading/Inbox/Short.md', SHORT('https://example.com/short'));
write('Reading/Inbox/Leaves.md', SHORT('https://example.com/leaves', 'Leaves'));
write('Reading/Inbox/Video.md', note({ title: 'V', source: 'https://www.youtube.com/watch?v=aircAruvnKk' }, '![V](https://www.youtube.com/watch?v=aircAruvnKk)'));
write('Reading/Inbox/Huge.md', note({ title: 'Huge', source: 'https://example.com/huge' }, 'A very long text goes on. '.repeat(90000)));
write('Reading/Inbox/Empty.md', note({ title: 'Empty', source: 'https://example.com/empty' }, ''));
write('Reading/Later/Later.md', SHORT('https://example.com/later', 'Later'));
write(MARKS, `---\nhighlights_of: "${LONG_URL}"\narticle: "[[The long read]]"\n---\n\nAll of it.\n\n***\n\n> set\n\nContext: Nobody will set paragraph 2 apart from the others, unless they look at its number.\n\nMine.\n\n***\n`);
const readAt = at(-60);
write('Reading/progress.json', JSON.stringify({ [LONG_URL]: { progress: 0.25, at: readAt } }));

let o = await Obsidian.start();
const reading = `app.plugins.plugins.dots.reading`;
const watchNotices = () =>
	o.eval(`(() => {
		window.__notices = [];
		const seen = new Set();
		new MutationObserver((changes) => changes.forEach(({ addedNodes }) => addedNodes.forEach((el) => {
			const notice = el.matches?.('.notice') ? el : el.querySelector?.('.notice');
			if (!notice || seen.has(notice)) return;
			seen.add(notice);
			window.__notices.push(notice.textContent);
		}))).observe(document.body, { childList: true, subtree: true });
	})()`);
const notices = () => o.eval(`window.__notices.splice(0)`);
const idle = async () => {
	await o.eval(`${reading}.sync.queue.then(() => true)`);
	await o.until(`!${reading}.isFetching`, 90000);
};
/** With the command, as you would. */
const sync = async () => {
	server.log = [];
	await o.command('sync-reading');
	await sleep(200);
	await idle();
	await sleep(300);
};
/** By itself, as when you come back to Obsidian. */
const comeBack = async () => {
	server.log = [];
	await o.eval(`${reading}.sync.startedAt = 0; window.dispatchEvent(new Event('focus')); true`);
	await sleep(200);
	await idle();
	await sleep(300);
};
/** Another app comes to the front. */
const leave = async () => {
	server.log = [];
	await o.eval(`(() => { document.hasFocus = () => false; window.dispatchEvent(new Event('blur')); delete document.hasFocus; return true; })()`);
	await sleep(500);
	await idle();
	await sleep(300);
};
const asked = (what) => server.log.filter((entry) => entry === what).length;

try {
	console.log('\nThe Inbox goes to the server');
	await watchNotices();
	await comeBack();
	const isOffered = () => o.eval(`app.commands.findCommand('dots:sync-reading').checkCallback(true)`);
	await sync();
	check('nothing happens without an address and a token', !(await isOffered()) && server.log.length === 0 && (await notices()).length === 0);
	await o.eval(`(async () => {
		const { dots } = app.plugins.plugins;
		app.secretStorage.setSecret('reading-server', ${JSON.stringify(server.token)});
		Object.assign(dots.settings, { readingServer: '${server.address}/' });
		await dots.saveSettings();
	})()`);
	await sync();
	check('nor with only the address', !(await isOffered()) && server.log.length === 0);
	await o.eval(`Object.assign(${reading}.plugin.settings, { readingSecret: 'reading-server' }), ${reading}.plugin.saveSettings()`);
	await comeBack();
	let rows = await server.articles();
	check('the articles are there, without the video and the empty one',
		rows.map(({ title }) => title).sort().join() === 'Leaves,Short,The long read', rows.map(({ title }) => title));
	const long = await server.article(LONG_URL);
	check('with highlights, note, author and position',
		long.author === 'Ann Lee' && long.note === 'All of it.' && long.highlights.length === 1 && long.highlights[0].text === 'set' &&
		long.highlights[0].context.startsWith('Nobody will set paragraph 2') && long.highlights[0].note === 'Mine.' &&
		long.progress === 0.25 && Date.parse(long.progress_at) === Date.parse(readAt), { ...long, html: '' });
	check('the text is clean',
		long.html.startsWith('<p dir="auto">It was sunset') && long.html.includes('<strong>bold text</strong>') && long.html.includes('<a href="https://example.com/3">a link</a>') &&
		!/class=|<mark|<button|<svg|<span|created|highlight/.test(long.html), long.html.slice(0, 600));
	let said = await notices();
	check('one notice, about the one that is too large', said.length === 1 && said[0].includes('Huge') && said[0].includes('1.9 MB'), said);
	await sync();
	said = await notices();
	check('a second time sends nothing and says it once', asked('PUT /inbox') === 0 && said.join() === 'Reading is synced.', [server.log, said]);
	await o.eval(`window.dispatchEvent(new Event('focus')); true`);
	await sleep(500);
	check('coming back twice in a minute asks once', asked('GET /messages') === 1, server.log);
	check('no token in the vault', !fs.readFileSync(path.join(VAULT, '.obsidian/plugins/dots/data.json'), 'utf8').includes(server.token));

	console.log('\nWhat the Kobo did goes to the vault');
	const word = { text: 'margins', context: 'Paragraph 4 goes on about margins and readers.' };
	const book = { title: 'A Book: Who / What', author: 'Bo Ray', file: 'book-1.epub' };
	const all = [
		{ kind: 'highlight', article: LONG_URL, body: { ...word, note: 'First.', was: '' }, at: at(-9) },
		{ kind: 'highlight', article: LONG_URL, body: { ...word, note: 'Second.', was: 'First.' }, at: at(-8) },
		{ kind: 'highlight', article: LONG_URL, body: { text: 'It has bold text\nParagraph 7 goes', context: '', note: '', was: '' }, at: at(-8) },
		{ kind: 'highlight', article: LONG_URL, body: { text: 'readers', context: 'gone', note: '' }, at: at(-8) },
		{ kind: 'unhighlight', article: LONG_URL, body: { text: 'readers', context: 'gone', was: '' }, at: at(-8) },
		{ kind: 'progress', article: LONG_URL, body: { value: 0.5 }, at: at(-7) },
		{ kind: 'progress', article: LONG_URL, body: { value: 0.1 }, at: at(-600) },
		{ kind: 'article_note', article: LONG_URL, body: { text: 'About it.', was: 'All of it.' }, at: at(-6) },
		{ kind: 'article_note', article: LONG_URL, body: { text: 'About all.', was: 'About it.' }, at: at(-5) },
		{ kind: 'move', article: 'https://example.com/leaves', body: { to: 'archive' }, at: at(-5) },
		{ kind: 'save_link', body: { url: 'http://127.0.0.1:8766/a?utm_source=kobo' }, at: at(-4) },
		{ kind: 'save_link', body: { url: 'http://127.0.0.1:9/dead' }, at: at(-4) },
		{ kind: 'book_highlight', body: { ...book, text: 'word', context: '', note: '', was: '' }, at: at(-3) },
		{ kind: 'book_highlight', body: { ...book, text: 'word', context: 'Another word here.', note: 'One.', was: '' }, at: at(-3) },
		{ kind: 'book_highlight', body: { ...book, text: 'word', context: 'Another word here.', note: 'Two.', was: 'One.' }, at: at(-2) },
	];
	const isRight = () => {
		const marks = read(MARKS);
		const clipping = exists(BOOK) ? read(BOOK) : '';
		return {
			highlight: count(marks, '> margins\n') === 1 && count(marks, 'Second.') === 1 && !marks.includes('First.'),
			paragraphs: marks.includes('> It has bold text\n> Paragraph 7 goes\n'),
			unhighlight: !marks.includes('readers\n\nContext: gone') && marks.includes('> set\n'),
			progress: JSON.parse(read('Reading/progress.json'))[LONG_URL].progress === 0.5,
			article_note: marks.includes('---\n\nAbout all.\n\n***') && !/About it|All of it/.test(marks),
			move: list('Reading/Archive').join() === 'Leaves.md' && !exists('Reading/Inbox/Leaves.md'),
			save_link: list('Reading/Later').join() === 'From the Kobo.md,Later.md' && read('Reading/Links.md') === '- [ ] http://127.0.0.1:9/dead clip by hand\n',
			book_highlight: clipping.startsWith('---\nbook: "A Book: Who / What"\nauthor: "Bo Ray"\nfile: "book-1.epub"\n---\n') &&
				count(clipping, '> word\n') === 2 && count(clipping, 'Two.') === 1 && !clipping.includes('One.'),
		};
	};
	const right = (what) => {
		const wrong = Object.entries(isRight()).filter(([, ok]) => !ok).map(([kind]) => kind);
		check(what, wrong.length === 0, `${wrong}\n${read(MARKS)}\n${exists(BOOK) ? read(BOOK) : list('Clippings')}`);
	};

	await server.send(all);
	server.trouble = (what) => (what === 'PUT /inbox' ? 'cut' : undefined);
	await comeBack();
	for (let i = 0; i < 400 && !read('Reading/Links.md').endsWith('clip by hand\n'); i++) await sleep(200);
	await idle();
	right('all of them once, when the line is cut before they are deleted');
	check('they are still on the server', (await server.messages()).length === all.length);
	check('it is one request to fetch them and one to send the Inbox', server.log.filter((what, i, all) => what !== all[i - 1]).join() === 'GET /messages,PUT /inbox', server.log);

	server.trouble = (what) => (what === 'PUT /inbox' ? 'hold' : undefined);
	let before = vault();
	void comeBack().catch(() => undefined);
	for (let i = 0; i < 100 && !server.held.length; i++) await sleep(100);
	o.process.kill('SIGKILL');
	await o.stop();
	check('it was killed before they were deleted', server.held.length === 1 && (await server.messages()).length === all.length);
	server.trouble = () => undefined;
	server.log = [];
	o = await Obsidian.start();
	await watchNotices();
	await o.until(`!!${reading}.sync`);
	for (let i = 0; i < 100 && (await server.messages()).length; i++) await sleep(200);
	await idle();
	right('all of them once, after Obsidian was killed and opened again');
	check('nothing was written for it', changed(before).length === 0, changed(before));
	check('the messages are gone, by itself', (await server.messages()).length === 0);
	const row = await server.article(LONG_URL);
	check('the server has the new highlights and position',
		row.highlights.length === 3 && row.note === 'About all.' && row.progress === 0.5, { ...row, html: '' });
	check('and only what is in the Inbox', (await server.articles()).map(({ title }) => title).sort().join() === 'Short,The long read', await server.articles());

	before = vault();
	await server.send(all);
	await server.send(all);
	await sync();
	right('the same messages under new numbers change nothing');
	check('and nothing is written for them', changed(before).length === 0, changed(before));

	console.log('\nBoth sides at once');
	const mine = { text: 'numbers', context: 'Between two syncs.' };
	const two = (kind, article, body, one, next) => [
		{ kind, article, body: { ...body, ...one }, at: at(-1) },
		{ kind, article, body: { ...body, ...next }, at: at(-1) },
	];
	await server.send([
		...two('highlight', LONG_URL, mine, { note: 'one', was: '' }, { note: 'two', was: 'one' }),
		...two('book_highlight', '', { ...book, ...mine }, { note: 'one', was: '' }, { note: 'two', was: 'one' }),
		...two('article_note', 'https://example.com/short', {}, { text: 'one', was: '' }, { text: 'two', was: 'one' }),
	]);
	server.trouble = (what) => (what === 'PUT /inbox' ? 'cut' : undefined);
	await sync();
	const SHORT_MARKS = 'Reading/Highlights/Short-highlights.md';
	const ends = () => [MARKS, BOOK, SHORT_MARKS].map((file) => /\bone\b/.test(read(file)) ? 'one' : count(read(file), 'two\n'));
	check('a note written and changed before the sync is only the last one', ends().join() === '1,1,1', ends());
	await sync();
	check('also when it is applied again', ends().join() === '1,1,1', ends());
	write(MARKS, read(MARKS).replace('two\n', 'my own words\n'));
	write(BOOK, read(BOOK).replace('two\n', 'two, and my own words\n'));
	write(SHORT_MARKS, `${read(SHORT_MARKS).replace('two\n', 'my own words\n')}\n> By hand\n`);
	await sleep(1000);
	await sync();
	check('what you change in between stays, with what the Kobo said',
		read(MARKS).includes('\nmy own words\n\ntwo\n') && read(BOOK).includes('\ntwo, and my own words\n\n***') &&
		read(SHORT_MARKS).includes('\nmy own words\n\ntwo\n') && read(SHORT_MARKS).endsWith('\n> By hand\n'), [read(MARKS), read(BOOK), read(SHORT_MARKS)]);
	server.trouble = () => undefined;
	before = vault();
	await sync();
	check('once, and then the messages go', changed(before).length === 0 && (await server.messages()).length === 0, changed(before));
	await notices();

	write(MARKS, read(MARKS).replace('Second.', 'Changed in Obsidian.'));
	await sleep(1000);
	await server.send({ kind: 'highlight', article: LONG_URL, body: { ...word, note: 'Changed on the Kobo.', was: 'Second.' } });
	await server.send({ kind: 'unhighlight', article: LONG_URL, body: { text: 'set', context: 'Nobody will set paragraph 2 apart from the others, unless they look at its number.', was: '' } });
	await sync();
	check('a note changed on both sides keeps both', read(MARKS).includes('Changed in Obsidian.\n\nChanged on the Kobo.\n'), read(MARKS));
	check('a highlight with a note the Kobo did not know stays', read(MARKS).includes('> set\n') && read(MARKS).includes('Mine.'));
	check('the server gets both', (await server.article(LONG_URL)).highlights.some((mark) => mark.note === 'Changed in Obsidian.\n\nChanged on the Kobo.'));

	console.log('\nMany messages, and bad ones');
	await notices();
	const many = Array.from({ length: 1100 }, (_, i) => ({
		kind: 'book_highlight', body: { title: 'Many', author: '', file: 'many.epub', text: `Passage ${i}.`, context: '', note: '', was: '' }, at: at(),
	}));
	await server.send(many);
	await server.send([
		{ kind: 'highlight', article: LONG_URL, body: { note: 'My words, without a passage' }, at: at() },
		{ kind: 'highlight', article: 'javascript:alert(1)', body: { text: 'My passage' }, at: at() },
		{ kind: 'progress', article: LONG_URL, body: { value: '0.9' }, at: at() },
		{ kind: 'move', article: LONG_URL, body: { to: '../x' }, at: at() },
		{ kind: 'save_link', body: { url: 'file:///etc/passwd' }, at: at() },
		{ kind: 'highlight', article: 'https://example.com/unknown', body: { text: 'Of an article that is gone.', note: 'n' }, at: at() },
		{ kind: 'progress', article: LONG_URL, body: { value: 0.6 }, at: at(60 * 24 * 365) },
	]);
	await sync();
	const passages = [...read('Clippings/Many.md').matchAll(/^> Passage (\d+)\.$/gm)].map(([, i]) => Number(i));
	check('1100 messages, each once and in order', passages.length === 1100 && passages.every((i, at) => i === at), passages.length);
	const problems = read('Reading/Sync problems.md');
	check('the five bad ones are kept in a note', count(problems, '```json') === 5 && problems.includes('My words, without a passage') && problems.includes('My passage'), problems);
	said = await notices();
	check('with one notice', said.filter((text) => text.includes('Sync problems')).length === 1, said);
	check('and hold up nothing', (await server.messages()).length === 0);
	check('a highlight of an article that is gone has a file', read('Reading/Highlights/example.com-highlights.md').includes('> Of an article that is gone.'));
	const position = () => JSON.parse(read('Reading/progress.json'))[LONG_URL];
	check('a clock that is ahead does not win forever', position().progress === 0.6 && Date.parse(position().at) <= Date.now(), position());

	console.log('\nWhen you leave Obsidian');
	const titles = async () => (await server.articles()).map(({ title }) => title).sort().join();
	await leave();
	server.log = [];
	await o.open('Reading/Inbox/The long read.md');
	await sleep(1500);
	await o.eval(`app.workspace.activeLeaf.view.previewMode.applyScroll(60)`);
	await o.eval(`${reading}.highlight(${JSON.stringify(LONG_URL)}, { text: 'The end.', context: '', note: 'Before leaving.' })`);
	await o.eval(`${reading}.move('https://example.com/short', 'Later')`);
	await sleep(15000);
	check('nothing is sent while you read, highlight and move', server.log.length === 0 && (await titles()) === 'Short,The long read', server.log);
	await server.send({ kind: 'progress', article: 'https://example.com/short', body: { value: 0.7 }, at: at() });
	await leave();
	let long2 = await server.article(LONG_URL);
	check('leaving sends all of it, in one request', server.log.join() === 'PUT /inbox' && (await titles()) === 'The long read' &&
		long2.highlights.some(({ note }) => note === 'Before leaving.') && long2.progress === position().progress && long2.progress < 0.6, [server.log, { ...long2, html: '' }, position()]);
	check('a message that waits is still there', (await server.messages()).length === 1 && (await server.inbox()).waiting.join() === 'https://example.com/short');
	await leave();
	check('leaving again sends nothing', server.log.length === 0, server.log);
	await o.eval(`${reading}.setNote(${JSON.stringify(LONG_URL)}, 'Without a line.')`);
	await sleep(500);
	server.trouble = () => 'cut';
	await leave();
	server.trouble = () => undefined;
	check('without a line it is not lost', !(await server.article(LONG_URL)).note.includes('Without a line.') && read(MARKS).includes('Without a line.'));
	await leave();
	check('and goes the next time', (await server.article(LONG_URL)).note.includes('Without a line.'), server.log);
	await sync();
	await notices();

	console.log('\nAn Inbox that is too large');
	for (let i = 1; i <= 5; i++) {
		write(`Reading/Inbox/Big ${i}.md`, note({ title: `Big ${i}`, source: `https://example.com/big${i}` }, 'A long text goes on. '.repeat(20000 + i * 1000)));
	}
	await sleep(1500);
	await sync();
	said = await notices();
	check('only the largest stay out, each named once', (await titles()) === 'Big 1,Big 2,Big 3,The long read' && said.length === 3 && said.filter((text) => /Big [45]/.test(text)).length === 2, [await titles(), said]);
	await server.send({ kind: 'highlight', article: 'https://example.com/big5', body: { text: 'A long text', context: '', note: '' }, at: at() });
	await sync();
	said = await notices();
	check('it still syncs, and says nothing more about it', said.join() === 'Reading is synced.' && exists('Reading/Highlights/Big 5-highlights.md') && (await server.messages()).length === 0, said);
	for (let i = 1; i <= 5; i++) await o.eval(`${reading}.move('https://example.com/big${i}', 'Archive')`);
	await sync();

	console.log('\nWhen the server is not right');
	await notices();
	before = vault();
	const three = async (what, expected) => {
		for (let i = 0; i < 3; i++) await comeBack();
		said = await notices();
		check(`${what}: one notice in three times, nothing changes`, said.length === 1 && said[0].includes(expected) && changed(before).length === 0, [said, changed(before)]);
	};
	await server.send({ kind: 'article_note', article: LONG_URL, body: { text: 'After the trouble.', was: 'Without a line.' } });
	const { port } = server;
	await server.close();
	await three('no server', 'Reading does not sync');
	await server.open(port);
	await o.eval(`app.secretStorage.setSecret('reading-server', 'wrong')`);
	await three('a wrong token', 'token');
	await o.eval(`app.secretStorage.setSecret('reading-server', ${JSON.stringify(server.token)})`);
	server.trouble = () => ({ status: 200, body: '<html>Welcome to our Wi-Fi</html>' });
	await three('an answer that is not JSON', 'Something else');
	server.trouble = () => ({ status: 500, body: 'Oops' });
	await three('a server with an error', 'error 500');
	await o.eval(`${reading}.plugin.settings.readingServer = 'http://example.com'`);
	await three('an address that is not safe', 'https://');
	await o.eval(`${reading}.plugin.settings.readingServer = '${server.address}'`);
	server.trouble = () => undefined;
	await comeBack();
	check('it goes on by itself when it works again, silently', read(MARKS).includes('After the trouble.') && (await notices()).length === 0 && (await server.messages()).length === 0);

	// Twice asked, once done.
	server.log = [];
	server.most = 0;
	await o.eval(`Promise.all([1, 2, 3].map(() => app.commands.executeCommandById('dots:sync-reading')))`);
	await idle();
	check('never two at once', asked('GET /messages') === 3 && server.most === 1, [server.log, server.most]);

	console.log('\nAs a phone');
	await o.phone(true);
	await watchNotices();
	await o.open('Reading/Inbox/The long read.md');
	await sleep(2000);
	server.log = [];
	await o.eval(`app.workspace.activeLeaf.view.previewMode.applyScroll(40)`);
	await sleep(1000);
	await o.eval(`Object.defineProperty(document, 'hidden', { get: () => true, configurable: true }); document.dispatchEvent(new Event('visibilitychange')); true`);
	await sleep(1000);
	await idle();
	const there = (await server.article(LONG_URL)).progress;
	check('leaving the app sends where you are', server.log.join() === 'PUT /inbox' && there === position().progress && there < 0.4, [server.log, there, position()]);
	await o.eval(`delete document.hidden; true`);
	await o.eval(`${reading}.move('https://example.com/later', 'Inbox')`);
	await server.send([
		{ kind: 'highlight', article: 'https://example.com/later', body: { text: 'short text', context: 'It is a short text.', note: 'On the phone.' }, at: at() },
		{ kind: 'move', article: LONG_URL, body: { to: 'later' }, at: at() },
		{ kind: 'progress', article: 'https://example.com/later', body: { value: 0.3 }, at: at() },
		{ kind: 'book_highlight', body: { ...book, text: 'phone', context: '', note: '' }, at: at() },
	]);
	await sync();
	await o.shot('phone-sync');
	rows = await server.articles();
	check('messages and articles go both ways', exists('Reading/Later/The long read.md') && count(read(BOOK), '> phone\n') === 1 && (await server.messages()).length === 0 &&
		rows.length === 1 && rows[0].title === 'Later' && rows[0].progress === 0.3 && rows[0].highlights[0]?.note === 'On the phone.', rows);
	said = await notices();
	check('and says so', said.join() === 'Reading is synced.', said);
	const errors = o.errors.filter((error) => !/Reading: apply a message|net::|Failed to load resource/.test(error));
	check('no errors in the console', errors.length === 0, errors);

	console.log('\nWhen you quit Obsidian');
	await o.phone(false);
	await sync();
	await o.eval(`${reading}.setNote('https://example.com/later', 'The last words.')`);
	server.log = [];
	const quit = Date.now();
	void o.eval(`require('electron').remote.app.quit()`).catch(() => undefined);
	for (let i = 0; i < 100 && o.process.exitCode === null; i++) await sleep(100);
	check('it closes by itself, and what you did last is sent', o.process.exitCode !== null && server.log.join() === 'PUT /inbox' && (await server.article('https://example.com/later')).note === 'The last words.', [server.log, o.process.exitCode, Date.now() - quit]);
} catch (error) {
	failed++;
	console.log('FAIL', error);
	await o.shot('failed').catch(() => undefined);
} finally {
	await o.stop();
	await server.stop();
	web.close();
}
console.log(failed ? `\n${failed} failed` : '\nAll good.');
process.exit(failed ? 1 : 0);
