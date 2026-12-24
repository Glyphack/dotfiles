// The Kobo with the local server, and the real Obsidian open on the same vault: every operation on one
// side, seen on the other, with trouble. Nothing may be lost, nothing may come twice.
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { Desk, pair, startKobo } from './computer-lib.mjs';
import { VAULT, exists, freshVault, list, read, sleep, write } from './lib.mjs';
import { SENTENCE, SHORT, WORD, houses, note } from './articles.mjs';

let failed = 0;
const check = (what, ok, detail = '') => {
	if (!ok) failed++;
	console.log(`${ok ? 'ok  ' : 'FAIL'} ${what}${ok ? '' : ` ${typeof detail === 'string' ? detail : JSON.stringify(detail)}`}`);
};
const began = Date.now();
const chapter = (name) => console.log(`\n${name} (${Math.round((Date.now() - began) / 1000)} s)`);
const count = (text, part) => text.split(part).length - 1;

const A = 'https://example.com/houses';
const P = 'https://example.com/persian';
const MARKS = 'Reading/Highlights/The Houses-highlights.md';
const web = http.createServer((request, response) =>
	response.writeHead(200, { 'content-type': 'text/html' }).end(
		`<title>From a link</title><article><h1>From a link</h1>${'<p>Every reader leaves something behind in the margin of a page.</p>'.repeat(9)}</article>`,
	),
);
await new Promise((done) => web.listen(0, '127.0.0.1', done));
const LINK = `http://127.0.0.1:${web.address().port}/page`;

freshVault();
write('Reading/Inbox/The Houses.md', houses(A, 'The Houses'));
write('Reading/Inbox/Persian.md', note({ title: 'فارسی', source: P }, 'این اول است.\n\nدر مصاحبه\u200cای می\u200cگوید که نه. بعد رفت.\n\nآخر.'));
write('Reading/Inbox/Short.md', SHORT('https://example.com/short'));
write('Reading/Inbox/Leaves.md', SHORT('https://example.com/leaves', 'Leaves'));
write('Reading/Inbox/Open.md', SHORT('https://example.com/open', 'Open'));
write('Reading/Later/Waits.md', SHORT('https://example.com/waits', 'Waits'));

let kobo, desk;
const place = (text, around) => (text === WORD ? `${text} ${/house (\d+)/.exec(around)?.[1]}` : text.replace(/\s+/g, ' '));
const inVault = async (url = A) => {
	await desk.seen();
	return (await desk.run(`return (await reading.highlightsOf(${JSON.stringify(url)})).entries`))
		.map(({ text, context, note }) => `${place(text, context)}: ${note}`).sort();
};
const onKobo = async (url = A) => {
	const { highlights } = await kobo.do('open', { url });
	await kobo.do('close');
	return highlights.map(({ text, around, note }) => `${place(text, around)}: ${note}`).sort();
};
const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
/** Every file of the reading list, to see that nothing changed. */
const files = () =>
	fs.readdirSync(VAULT, { recursive: true }).filter((file) => /^(Reading|Clippings)\//.test(file) && fs.statSync(path.join(VAULT, file)).isFile()).sort()
		.map((file) => `${file}\n${read(file)}`).join('\n\n');
const requests = [];
const asked = async () => {
	const log = await kobo.asked();
	requests.push(...log);
	return log;
};
const names = (log) => log.map(({ method, path, status, lost }) => `${method} ${path} ${lost ? 'lost' : status}`);
/** A sync that must work. Then the server is told the same once more, as after a lost answer: nothing may change. */
const koboSync = async () => {
	await asked();
	const r = await kobo.do('sync');
	if (!r.ok || r.problems) check('the Kobo syncs without a problem', false, r);
	const before = files();
	const sent = (await asked()).filter(({ method, status }) => method === 'POST' && status === 200);
	for (const { body } of sent) await kobo.tell(body);
	if (files() !== before) check('telling the server the same again changes nothing', false, sent.map(({ body }) => body));
	return r;
};
const equal = async (what, url = A) => {
	const [vault, device] = [await inVault(url), await onKobo(url)];
	check(what, same(vault, device) && new Set(vault).size === vault.length, { vault, device });
	return vault;
};
const find = (highlights, name) => highlights.find(({ text, around }) => place(text, around) === name)?.id;
const onHighlight = async (what, name, more = {}, url = A) => {
	const { highlights } = await kobo.do('open', { url });
	const answer = await kobo.do(what, { id: find(highlights, name), ...more });
	await kobo.do('close');
	return answer;
};
/** As when iCloud brings what you typed on the phone. */
const typeInVault = async (from, to) => {
	if (!read(MARKS).includes(from)) throw new Error(`Not in the file: ${from}\n${read(MARKS)}`);
	write(MARKS, read(MARKS).replace(from, to));
	await sleep(300);
};
const add = async (house, text) => {
	await kobo.do('open', { url: A });
	await kobo.do('highlight', { from: SENTENCE(house), note: text });
	await kobo.do('close');
};
const until = async (isSo, ms = 8000) => {
	for (const end = Date.now() + ms; Date.now() < end; await sleep(100)) if (isSo()) return true;
	return false;
};

const OPERATIONS = [
	async function articles() {
		chapter('Articles');
		const r = await koboSync();
		const state = await kobo.do('state');
		check('the Inbox is on the Kobo, and not Later', state.length === 5 && r.taken.articles === 5 && !state.some(({ url }) => url.includes('waits')), state.map(({ url }) => url));
		check('with one request', same(names(requests), ['GET /inbox 200']), names(requests));
		check('without kobo-draw the report says nothing about drawings', !/draw/i.test(r.said), r.said);
	},
	async function fromKobo() {
		chapter('Highlights made on the Kobo');
		await kobo.do('open', { url: A });
		await kobo.do('highlight', { from: WORD, nth: 7, note: 'about seven' });
		await kobo.do('highlight', { from: SENTENCE(12) });
		await kobo.do('highlight', { from: SENTENCE(20), to: 'Paragraph 21 begins here.' });
		await kobo.do('close');
		await kobo.do('open', { url: P });
		await kobo.do('highlight', { from: 'مصاحبه\u200cای' });
		await kobo.do('close');
		const before = requests.length;
		await koboSync();
		check('one request for the Inbox and one for each article with changes', same(names(requests.slice(before)), ['GET /inbox 200', 'POST /messages 200', 'POST /messages 200']), names(requests.slice(before)));
		const vault = await equal('a word with a note, a sentence and two paragraphs are in the vault after one sync, once');
		check('the word is the seventh of ten', vault.includes(`${WORD} 7: about seven`), vault);
		check('paragraphs stay apart', read(MARKS).includes(`> ${SENTENCE(20)}\n> Nothing`) && read(MARKS).includes('\n> Paragraph 21 begins here.\n'), read(MARKS));
		const persian = await equal('a Persian word too', P);
		check('with its half space', persian.join().includes('مصاحبه\u200cای'), persian);
	},
	async function fromObsidian() {
		chapter('Highlights made in Obsidian');
		await desk.run(`await reading.highlight('${A}', { text: '${WORD}', context: 'The keeper of house 3 lit the ${WORD} before dark.', note: 'from the desk' })`);
		await desk.run(`await reading.highlight('${A}', { text: ${JSON.stringify(SENTENCE(5))}, context: '', note: '' })`);
		await koboSync();
		const both = await equal('they are on the Kobo, once');
		check('the word is the third of ten', both.includes(`${WORD} 3: from the desk`) && both.length === 5, both);
	},
	async function notes() {
		chapter('Notes');
		await onHighlight('note', `${WORD} 7`, { text: 'changed on the Kobo' });
		await koboSync();
		check('changed on the Kobo', (await equal('the same on both sides')).includes(`${WORD} 7: changed on the Kobo`));
		await typeInVault('from the desk', 'changed at the desk');
		await koboSync();
		check('changed in Obsidian', (await equal('the same on both sides')).includes(`${WORD} 3: changed at the desk`));
		await typeInVault('changed at the desk', 'desk version');
		await onHighlight('note', `${WORD} 3`, { text: 'Kobo version' });
		await koboSync();
		await koboSync();
		const both = (await equal('changed on both sides: the same on both')).find((line) => line.startsWith(`${WORD} 3`));
		check('with both texts, each once', count(both, 'desk version') === 1 && count(both, 'Kobo version') === 1, both);
		await onHighlight('note', `${WORD} 7`, { text: '' });
		await koboSync();
		check('emptied on the Kobo', (await equal('the same on both sides')).includes(`${WORD} 7: `));
	},
	async function deleting() {
		chapter('Highlights taken away');
		await onHighlight('unhighlight', SENTENCE(12));
		await koboSync();
		check('on the Kobo: gone in the vault', !(await equal('the same on both sides')).some((line) => line.startsWith(SENTENCE(12))));
		await onHighlight('unhighlight', `${WORD} 7`);
		await typeInVault(/> lantern\n\nContext: The keeper of house 7 [^\n]*\n/.exec(read(MARKS))[0], `> lantern\n\nContext: The keeper of house 7 lit the lantern before dark.\n\nnew at the desk\n`);
		await koboSync();
		await koboSync();
		check('unless its note is new in Obsidian: that stays', (await equal('and is back on the Kobo')).includes(`${WORD} 7: new at the desk`), await inVault());
		await desk.run(`await reading.unhighlight('${A}', { text: ${JSON.stringify(SENTENCE(5))}, context: '' })`);
		await koboSync();
		await koboSync();
		const [vault, device] = [await inVault(), await onKobo()];
		check('in Obsidian: it stays on the Kobo and does not come back', !vault.some((line) => line.startsWith(SENTENCE(5))) && device.some((line) => line.startsWith(SENTENCE(5))), { vault, device });
		await onHighlight('unhighlight', SENTENCE(5));
		await koboSync();
		await equal('taken away on the Kobo too: the same on both sides');
	},
	async function articleNote() {
		chapter('The note about the whole article');
		const onDevice = async () => (await kobo.do('state')).find(({ url }) => url === A).note;
		const atDesk = async () => { await desk.seen(); return desk.run(`return (await reading.highlightsOf('${A}')).note`); };
		await kobo.do('open', { url: A });
		await kobo.do('article_note', { text: 'all from the Kobo' });
		await kobo.do('close');
		await koboSync();
		check('from the Kobo', (await atDesk()) === 'all from the Kobo');
		await typeInVault('all from the Kobo', 'all from the desk');
		await koboSync();
		check('from Obsidian', (await onDevice()) === 'all from the desk', await onDevice());
		await typeInVault('all from the desk', 'all, desk again');
		await kobo.do('open', { url: A });
		await kobo.do('article_note', { text: 'all, Kobo again' });
		await kobo.do('close');
		await koboSync();
		await koboSync();
		const both = await atDesk();
		check('from both: both texts, on both sides', count(both, 'desk again') === 1 && count(both, 'Kobo again') === 1 && (await onDevice()) === both, [both, await onDevice()]);
	},
	async function position() {
		chapter('Where you are');
		const there = () => JSON.parse(read('Reading/progress.json'))[A]?.progress;
		await kobo.do('open', { url: A });
		const { page, pages } = await kobo.do('page', { at: 0.5 });
		await kobo.do('close');
		await koboSync();
		check('from the Kobo to the vault', Math.abs(there() - (page - 1) / pages) < 0.02, [there(), page, pages]);
		await sleep(1100);
		await desk.run(`await reading.setProgress('${A}', 0.8, new Date().toISOString())`);
		await koboSync();
		const opened = await kobo.do('open', { url: A });
		await kobo.do('close');
		check('from Obsidian to the Kobo', Math.abs((opened.page - 1) / opened.pages - 0.8) < 0.1, opened);
	},
	async function atOnce() {
		chapter('With Wi-Fi on');
		await asked();
		await kobo.do('wifi', { on: true });
		await kobo.do('open', { url: A });
		await kobo.do('highlight', { from: SENTENCE(25), note: 'sent at once' });
		check('a highlight is in the vault without a sync', await until(() => read(MARKS).includes('sent at once')), read(MARKS));
		await sleep(1500);
		let log = await asked();
		check('with one small request', same(names(log), ['POST /messages 200']) && JSON.stringify(log[0].body).length < 500, [names(log), log[0]?.body]);
		const turned = await kobo.do('page', { at: 0.3 });
		await kobo.do('page', { at: 0.6 });
		await sleep(1500);
		check('turning pages asks nothing', (await asked()).length === 0);
		// Not where Obsidian put it in the chapter before: that would be nothing new.
		const { page, pages } = await kobo.do('page', { at: 0.45 });
		await kobo.do('close');
		const there = () => JSON.parse(read('Reading/progress.json'))[A]?.progress;
		check('closing the article sends where you are', await until(() => Math.abs(there() - (page - 1) / pages) < 0.02), [there(), page, pages, turned]);
		await sleep(1500);
		log = await asked();
		check('with one request', same(names(log), ['POST /messages 200']), names(log));
		await kobo.do('wifi', { on: false });
		await koboSync();
		await equal('and a sync after it changes nothing');
	},
	async function moving() {
		chapter('Moving articles');
		await add(30, 'made just before it left');
		await desk.run(`await reading.move('${A}', 'Archive')`);
		await koboSync();
		check('archived in Obsidian, with a highlight on the Kobo that was not sent: it arrives', (await inVault()).includes(`${SENTENCE(30)}: made just before it left`), await inVault());
		check('and the article has left the Kobo', !(await kobo.do('has', { url: A })).yes);
		check('and stays where you put it', exists('Reading/Archive/The Houses.md') && !exists('Reading/Inbox/The Houses.md'));
		const before = await inVault();
		await desk.run(`await reading.move('${A}', 'Inbox')`);
		await desk.seen();
		await koboSync();
		check('back in the Inbox: back on the Kobo with everything', same(before, await onKobo()), [before, await onKobo()]);
		await kobo.do('open', { url: 'https://example.com/short' });
		await kobo.do('highlight', { from: 'a short text', note: 'then moved' });
		await kobo.do('later');
		await kobo.do('open', { url: 'https://example.com/leaves' });
		await kobo.do('highlight', { from: 'a short text', note: 'then finished' });
		await kobo.do('finish');
		await koboSync();
		check('to Later on the Kobo', exists('Reading/Later/Short.md') && !exists('Reading/Inbox/Short.md') && !(await kobo.do('has', { url: 'https://example.com/short' })).yes);
		check('finished on the Kobo is in the Archive after one sync', exists('Reading/Archive/Leaves.md') && !exists('Reading/Inbox/Leaves.md') && !(await kobo.do('has', { url: 'https://example.com/leaves' })).yes, list('Reading/Archive'));
		check('with the highlights made before', read('Reading/Highlights/Short-highlights.md').includes('then moved') && read('Reading/Highlights/Leaves-highlights.md').includes('then finished'));
		await desk.seen();
		check('Obsidian sees it there', await desk.run(`return reading.folderOf(reading.article('https://example.com/leaves')) === 'Archive'`));
		await koboSync();
		check('and it does not come back', !(await kobo.do('has', { url: 'https://example.com/leaves' })).yes && list('Reading/Inbox').length === 3, list('Reading/Inbox'));
	},
	async function linksAndBooks() {
		chapter('Links and your own books');
		await kobo.do('open', { url: A });
		await kobo.do('link', { url: LINK });
		await kobo.do('book', { file: 'mine.epub', title: 'My Book', author: 'Bo Ray', html: '<p>The harbour was quiet. A small boat came in, and nobody saw it.</p>' });
		await kobo.do('open_book', { file: 'mine.epub' });
		await kobo.do('highlight', { from: 'small boat', note: 'in my book' });
		await kobo.do('close');
		await koboSync();
		check('a link is fetched by Obsidian and becomes an article in Later', await until(() => exists('Reading/Later/From a link.md'), 20000), [list('Reading/Later'), exists('Reading/Links.md') && read('Reading/Links.md')]);
		check('a highlight in a book goes to Clippings', exists('Clippings/My Book.md') && read('Clippings/My Book.md').includes('> small boat') && read('Clippings/My Book.md').includes('in my book'));
		await koboSync();
		check('once', count(read('Clippings/My Book.md'), '> small boat') === 1 && list('Clippings').length === 1);
	},
	async function cuts() {
		chapter('Syncs that are cut off');
		const arrived = async (what, house, text) => {
			await koboSync();
			const both = await equal(`${what}: the same on both sides`);
			check('and it is there, once', both.filter((line) => line === `${SENTENCE(house)}: ${text}`).length === 1, both);
		};
		await add(31, 'answer lost');
		await kobo.do('trouble', { rules: [{ method: 'POST', path: '/messages', lost: true }] });
		check('the Kobo sends, and gets no answer', !(await kobo.do('sync')).ok && read(MARKS).includes('answer lost'));
		await arrived('sent again', 31, 'answer lost');

		await add(32, 'the server said no');
		await kobo.do('trouble', { rules: [{ method: 'POST', path: '/messages', status: 500 }, { method: 'GET', path: '/inbox', status: 503, skip: 1 }] });
		check('the server fails', !(await kobo.do('sync')).ok && !read(MARKS).includes('the server said no'));
		check('and is not there the next time', !(await kobo.do('sync')).ok);
		await kobo.do('trouble', { rules: [] });
		await arrived('when it works again', 32, 'the server said no');

		await add(33, 'Kobo died');
		await kobo.do('die', { method: 'POST', path: '/messages', when: 'after' });
		kobo.mayDie = true;
		check('the Kobo dies right after the server took a highlight', (await kobo.do('sync')).died === true && read(MARKS).includes('Kobo died'));
		await onHighlight('note', SENTENCE(33), { text: 'Kobo died, and the note was changed after' });
		await koboSync();
		await koboSync();
		const both = (await equal('the note is changed after it starts again: the same on both sides')).filter((line) => line.startsWith(SENTENCE(33)));
		check('the highlight is there once, with the new note', both.length === 1 && count(both[0], 'the note was changed after') === 1, both);

		await add(34, 'Kobo died before');
		await kobo.do('die', { method: 'POST', path: '/messages', when: 'before' });
		kobo.mayDie = true;
		check('the Kobo dies before it sends', (await kobo.do('sync')).died === true && !read(MARKS).includes('Kobo died before'));
		await arrived('after it starts again', 34, 'Kobo died before');

		const fresh = [1, 2, 4, 6, 10, 11, 13, 14, 15, 16, 22, 23];
		for (let i = 0; i < 12; i++) await add(fresh[i], `server killed ${i}`);
		await kobo.do('open', { url: P });
		await kobo.do('highlight', { from: 'آخر', note: 'server killed too' });
		await kobo.do('close');
		await kobo.do('trouble', { rules: [{ method: 'POST', path: '/messages', delay: 0.4 }] });
		const sync = kobo.do('sync');
		await until(() => read(MARKS).includes('server killed'), 15000);
		kobo.killServer();
		check('the server is killed in the middle of a sync', !(await sync).ok);
		check('its files are whole', read(MARKS).endsWith('***\n') && !list('Reading/Highlights').some((name) => name.endsWith('.tmp')), list('Reading/Highlights'));
		await kobo.restart();
		await koboSync();
		const after = await equal('after it starts again: the same on both sides');
		check('with every highlight once', Array.from({ length: 12 }, (_, i) => after.filter((line) => line.endsWith(`server killed ${i}`)).length).every((times) => times === 1), after);
		check('also in the other article', (await equal('the same on both sides', P)).some((line) => line.endsWith('server killed too')));

		await add(18, 'at the same time');
		await desk.run(`await reading.highlight('${A}', { text: ${JSON.stringify(SENTENCE(17))}, context: '', note: 'the other way' })`);
		await arrived('one sync', 18, 'at the same time');
		check('also what went the other way', (await onKobo()).includes(`${SENTENCE(17)}: the other way`));
	},
	async function editor() {
		chapter('The note is open in Obsidian while the server writes');
		const { app } = desk;
		const shown = () => app.eval(`app.workspace.activeEditor?.editor?.getValue() ?? ''`);
		await app.eval(`app.workspace.getLeaf().setViewState({ type: 'markdown', state: { file: ${JSON.stringify(MARKS)}, mode: 'source', source: true } })`);
		await app.until(`app.workspace.activeEditor?.file?.path === ${JSON.stringify(MARKS)}`);
		await kobo.do('wifi', { on: true });
		await kobo.do('open', { url: A });
		await kobo.do('highlight', { from: SENTENCE(8), note: 'while the file is open' });
		check('a highlight from the Kobo shows in the open editor', await app.until(`app.workspace.activeEditor.editor.getValue().includes('while the file is open')`, 10000), (await shown()).slice(-300));

		// You type, and before Obsidian has saved it the Kobo sends something.
		await app.eval(`(() => { const { editor } = app.workspace.activeEditor; editor.focus(); editor.setCursor(editor.lastLine() + 1, 0); })()`);
		await app.send('Input.insertText', { text: '\nTyped at the desk in that moment.\n' });
		await kobo.do('highlight', { from: SENTENCE(9), note: 'while you type' });
		await until(() => read(MARKS).includes('while you type'));
		await app.send('Input.insertText', { text: 'And a second line after it.\n' });
		await sleep(5000);
		const text = read(MARKS);
		check('what you typed is in the file', count(text, 'Typed at the desk in that moment.') === 1 && count(text, 'And a second line after it.') === 1, text.slice(-500));
		check('and what the Kobo sent too, once', count(text, 'while you type') === 1 && count(text, 'while the file is open') === 1, text.slice(-500));
		check('and the editor shows both', (await shown()).includes('while you type') && (await shown()).includes('Typed at the desk'), (await shown()).slice(-500));
		await kobo.do('close');
		await kobo.do('wifi', { on: false });
		// What was typed after the last rule is the note of the last highlight now.
		await koboSync();
		await koboSync();
		await equal('after that: the same on both sides');

		// The article is on screen in Obsidian when the Kobo finishes it.
		await app.open('Reading/Inbox/Open.md');
		await sleep(1000);
		await kobo.do('open', { url: 'https://example.com/open' });
		await kobo.do('highlight', { from: 'a short text', note: 'read to the end' });
		await kobo.do('finish');
		await koboSync();
		await sleep(3000);
		check('an article that is open in Obsidian moves to the Archive, and is not made again', exists('Reading/Archive/Open.md') && !exists('Reading/Inbox/Open.md'), [list('Reading/Inbox'), list('Reading/Archive')]);
		check('Obsidian goes on', (await app.eval('app.vault.getMarkdownFiles().length')) > 0 && app.errors.length === 0, app.errors);
	},
];

try {
	kobo = await startKobo();
	const paired = await pair(kobo);
	check('the Kobo is paired with the computer', paired.paired && paired.side === 'computer', paired);
	desk = await Desk.start();
	const only = process.argv.slice(2);
	for (const operation of OPERATIONS) if (!only.length || operation.name === 'articles' || only.includes(operation.name)) await operation();
	chapter('At the end');
	await kobo.do('close');
	await kobo.do('wifi', { on: false });
	await koboSync();
	const before = [files(), await onKobo()];
	await koboSync();
	check('another sync changes nothing', same(before, [files(), await onKobo()]));
	check('and does not download the Inbox again', names(requests.slice(-1)).join() === 'GET /inbox 304', names(requests.slice(-1)));
	check('no half file is left', !fs.readdirSync(VAULT, { recursive: true }).some((file) => file.endsWith('.tmp')));
	// Daily is a folder of Dots itself.
	check('nothing outside Reading and Clippings', fs.readdirSync(VAULT).every((name) => ['.obsidian', 'Clippings', 'Daily', 'Reading'].includes(name)), fs.readdirSync(VAULT));
	const posts = requests.filter(({ method }) => method === 'POST');
	console.log(`${requests.length} requests of the Kobo, ${posts.length} with changes, the largest ${Math.max(...posts.map(({ body }) => JSON.stringify(body).length))} bytes.`);
} catch (error) {
	failed++;
	console.log('FAIL', error);
	await desk?.app?.shot('failed').catch(() => undefined);
} finally {
	await kobo?.stop();
	await desk?.stop();
	web.close();
}
console.log(Object.entries(kobo?.spent ?? {}).map(([what, [times, ms]]) => `${what} ${times}x ${Math.round(ms / times)} ms`).join(', '));
console.log(failed ? `\n${failed} failed` : '\nAll good.');
process.exit(failed ? 1 : 0);
