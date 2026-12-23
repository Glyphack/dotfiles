// Every operation, on one side and then seen on the other. Nothing may be lost, nothing may come twice.
// `both.mjs marks` or `both.mjs rest` does one half, so they can run next to each other (run.sh).
import http from 'node:http';
import { Desk, Kobo } from './both-lib.mjs';
import { exists, freshVault, list, read, sleep, write } from './lib.mjs';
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
write('Reading/Later/Waits.md', SHORT('https://example.com/waits', 'Waits'));

let kobo, desk;
/** The highlights of an article on each side, as [text, note], sorted, with the house for a word. */
const place = (text, around) => (text === WORD ? `${text} ${/house (\d+)/.exec(around)?.[1]}` : text.replace(/\s+/g, ' '));
const inVault = async (url = A) =>
	(await desk.run(`return (await reading.highlightsOf(${JSON.stringify(url)})).entries`))
		.map(({ text, context, note }) => `${place(text, context)}: ${note}`).sort();
const onKobo = async (url = A) => {
	const { highlights } = await kobo.do('open', { url });
	await kobo.do('close');
	return highlights.map(({ text, around, note }) => `${place(text, around)}: ${note}`).sort();
};
const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
const koboSync = async () => {
	const r = await kobo.do('sync');
	if (!r.ok || r.problems) check('the Kobo syncs without a problem', false, r);
	return r;
};
const deskSync = async () => {
	const failure = await desk.sync();
	if (failure) check('Obsidian syncs without a problem', false, failure);
};
const waiting = async () => (await (await fetch(`${kobo.address}/messages`)).json()).messages.length;
/** Obsidian fetches, the Kobo takes. Then both must show the same. */
const settle = async () => { await koboSync(); await deskSync(); await koboSync(); };
const equal = async (what, url = A) => {
	const [vault, device] = [await inVault(url), await onKobo(url)];
	check(what, same(vault, device) && new Set(vault).size === vault.length, { vault, device });
	return vault;
};
const find = (highlights, name) => highlights.find(({ text, around }) => place(text, around) === name)?.id;
/** Something in the open article. */
const onHighlight = async (what, name, more = {}, url = A) => {
	const { highlights } = await kobo.do('open', { url });
	const answer = await kobo.do(what, { id: find(highlights, name), ...more });
	await kobo.do('close');
	return answer;
};
const typeInVault = async (from, to) => {
	if (!read(MARKS).includes(from)) throw new Error(`Not in the file: ${from}\n${read(MARKS)}`);
	write(MARKS, read(MARKS).replace(from, to));
	await sleep(600);
};

const OPERATIONS = [
	async function articles() {
		chapter('Articles');
		await deskSync();
		await koboSync();
		const state = await kobo.do('state');
		check('the Inbox is on the Kobo, and not Later', state.length === 4 && !state.some(({ url }) => url.includes('waits')), state.map(({ url }) => url));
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
		await settle();
		const vault = await equal('a word with a note, a sentence and two paragraphs are in Obsidian, once');
		check('the word is the seventh of ten', vault.includes(`${WORD} 7: about seven`), vault);
		check('paragraphs stay apart', read(MARKS).includes(`> ${SENTENCE(20)}\n> Nothing`) && read(MARKS).includes('\n> Paragraph 21 begins here.\n'), read(MARKS));
		check('a whole sentence needs no context', read(MARKS).includes(`> ${SENTENCE(12)}\n\n***`), read(MARKS));
		const persian = await equal('a Persian word too', P);
		check('with its half space', persian.join().includes('مصاحبه\u200cای'), persian);
		check('nothing waits on the server', (await waiting()) === 0);
	},
	async function fromObsidian() {
		chapter('Highlights made in Obsidian');
		const { app } = desk;
		await app.open('Reading/Inbox/The Houses.md');
		await sleep(1500);
		const press = async (button) => {
			await app.until(`!!document.querySelector('.dots-selection-bar')`);
			await app.pressOn(`.dots-selection-bar button:nth-child(${button})`);
			await sleep(900);
		};
		await app.select(WORD, WORD, 2);
		await press(2);
		await app.eval(`(() => { const input = document.querySelector('.dots-form textarea'); input.value = 'from the desk'; input.dispatchEvent(new Event('input')); })()`);
		await app.pressOn('.dots-form button.mod-cta');
		await sleep(900);
		await app.select(SENTENCE(5));
		await press(1);
		await settle();
		const both = await equal('they are on the Kobo, once');
		check('the word is the third of ten', both.includes(`${WORD} 3: from the desk`) && both.length === 5, both);
	},
	async function notes() {
		chapter('Notes');
		await onHighlight('note', `${WORD} 7`, { text: 'changed on the Kobo' });
		await settle();
		check('changed on the Kobo', (await equal('the same on both sides')).includes(`${WORD} 7: changed on the Kobo`));
		await typeInVault('from the desk', 'changed at the desk');
		await settle();
		check('changed in Obsidian', (await equal('the same on both sides')).includes(`${WORD} 3: changed at the desk`));
		await typeInVault('changed at the desk', 'desk version');
		await onHighlight('note', `${WORD} 3`, { text: 'Kobo version' });
		await koboSync();
		await settle();
		const both = (await equal('changed on both sides: the same on both')).find((line) => line.startsWith(`${WORD} 3`));
		check('with both texts, each once', count(both, 'desk version') === 1 && count(both, 'Kobo version') === 1, both);
		await onHighlight('note', `${WORD} 7`, { text: '' });
		await settle();
		check('emptied on the Kobo', (await equal('the same on both sides')).includes(`${WORD} 7: `));
	},
	async function deleting() {
		chapter('Highlights taken away');
		await onHighlight('unhighlight', SENTENCE(12));
		await settle();
		check('on the Kobo: gone in Obsidian', !(await equal('the same on both sides')).some((line) => line.startsWith(SENTENCE(12))));
		await onHighlight('unhighlight', `${WORD} 7`);
		await typeInVault(/> lantern\n\nContext: The keeper of house 7 [^\n]*\n/.exec(read(MARKS))[0], `> lantern\n\nContext: The keeper of house 7 lit the lantern before dark.\n\nnew at the desk\n`);
		await settle();
		check('unless its note is new in Obsidian: that stays', (await equal('and is back on the Kobo')).includes(`${WORD} 7: new at the desk`), await inVault());
		await desk.run(`await reading.unhighlight('${A}', { text: ${JSON.stringify(SENTENCE(5))}, context: '' })`);
		await settle();
		await settle();
		const [vault, device] = [await inVault(), await onKobo()];
		check('in Obsidian: it stays on the Kobo and does not come back', !vault.some((line) => line.startsWith(SENTENCE(5))) && device.some((line) => line.startsWith(SENTENCE(5))), { vault, device });
	},
	async function articleNote() {
		chapter('The note about the whole article');
		const onDevice = async () => (await kobo.do('state')).find(({ url }) => url === A).note;
		const atDesk = async () => (await desk.run(`return (await reading.highlightsOf('${A}')).note`));
		await kobo.do('open', { url: A });
		await kobo.do('article_note', { text: 'all from the Kobo' });
		await kobo.do('close');
		await settle();
		check('from the Kobo', (await atDesk()) === 'all from the Kobo');
		await typeInVault('all from the Kobo', 'all from the desk');
		await settle();
		check('from Obsidian', (await onDevice()) === 'all from the desk', await onDevice());
		await typeInVault('all from the desk', 'all, desk again');
		await kobo.do('open', { url: A });
		await kobo.do('article_note', { text: 'all, Kobo again' });
		await kobo.do('close');
		await settle();
		const both = await atDesk();
		check('from both: both texts, on both sides', count(both, 'desk again') === 1 && count(both, 'Kobo again') === 1 && (await onDevice()) === both, [both, await onDevice()]);
	},
	async function position() {
		chapter('Where you are');
		const there = () => JSON.parse(read('Reading/progress.json'))[A]?.progress;
		await kobo.do('open', { url: A });
		const { page, pages } = await kobo.do('page', { at: 0.5 });
		await kobo.do('close');
		await settle();
		check('from the Kobo to Obsidian', Math.abs(there() - (page - 1) / pages) < 0.02, [there(), page, pages]);
		await sleep(1100);
		await desk.run(`await reading.setProgress('${A}', 0.8, new Date().toISOString())`);
		await deskSync();
		await koboSync();
		const opened = await kobo.do('open', { url: A });
		await kobo.do('close');
		check('from Obsidian to the Kobo', Math.abs((opened.page - 1) / opened.pages - 0.8) < 0.1, opened);
	},
	async function moving() {
		chapter('Moving articles');
		await kobo.do('open', { url: A });
		await kobo.do('highlight', { from: SENTENCE(30), note: 'made just before it left' });
		await kobo.do('close');
		await desk.run(`await reading.move('${A}', 'Later')`);
		await deskSync();
		await koboSync();
		await deskSync();
		check('to Later in Obsidian, with a highlight on the Kobo that was not sent: it arrives', (await inVault()).includes(`${SENTENCE(30)}: made just before it left`), await inVault());
		await koboSync();
		check('and the article has left the Kobo', !(await kobo.do('has', { url: A })).yes);
		const before = await inVault();
		await desk.run(`await reading.move('${A}', 'Inbox')`);
		await deskSync();
		await koboSync();
		check('back in the Inbox: back on the Kobo with everything', same(before, await onKobo()), [before, await onKobo()]);
		await kobo.do('open', { url: 'https://example.com/short' });
		await kobo.do('highlight', { from: 'a short text', note: 'then moved' });
		await kobo.do('later');
		await kobo.do('open', { url: 'https://example.com/leaves' });
		await kobo.do('highlight', { from: 'a short text', note: 'then finished' });
		await kobo.do('finish');
		await settle();
		check('to Later on the Kobo', exists('Reading/Later/Short.md') && !exists('Reading/Inbox/Short.md') && !(await kobo.do('has', { url: 'https://example.com/short' })).yes);
		check('finished on the Kobo is in the Archive', exists('Reading/Archive/Leaves.md') && !(await kobo.do('has', { url: 'https://example.com/leaves' })).yes);
		check('with the highlights made before', read('Reading/Highlights/Short-highlights.md').includes('then moved') && read('Reading/Highlights/Leaves-highlights.md').includes('then finished'));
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
		await deskSync();
		for (let i = 0; i < 100 && !exists('Reading/Later/From a link.md'); i++) await sleep(100);
		check('a link becomes an article in Later', exists('Reading/Later/From a link.md'), list('Reading/Later'));
		check('a highlight in a book goes to Clippings', exists('Clippings/My Book.md') && read('Clippings/My Book.md').includes('> small boat') && read('Clippings/My Book.md').includes('in my book'));
	},
	async function cuts() {
		chapter('Syncs that are cut off');
		const add = async (house, text) => {
			await kobo.do('open', { url: A });
			await kobo.do('highlight', { from: SENTENCE(house), note: text });
			await kobo.do('close');
		};
		const arrived = async (what, house, text) => {
			await settle();
			const both = await equal(`${what}: the same on both sides`);
			check('and it is there, once', both.filter((line) => line === `${SENTENCE(house)}: ${text}`).length === 1, both);
		};
		await desk.run(`await reading.highlight('${A}', { text: ${JSON.stringify(SENTENCE(5))}, context: '', note: '' })`);
		await add(31, 'answer lost');
		await kobo.do('trouble', { rules: [{ method: 'POST', path: '/messages', lost: true }] });
		check('the Kobo sends, and gets no answer', !(await kobo.do('sync')).ok);
		await arrived('sent again', 31, 'answer lost');

		await add(32, 'Kobo died');
		await kobo.do('die', { method: 'POST', path: '/messages', when: 'after' });
		kobo.mayDie = true;
		check('the Kobo dies after sending', (await kobo.do('sync')).died === true);
		await arrived('after it starts again', 32, 'Kobo died');

		await add(33, 'Obsidian cut');
		await koboSync();
		desk.line.trouble = (what) => (what === 'PUT /inbox' ? 'cut' : undefined);
		check('Obsidian is cut off after applying', (await desk.sync()) !== '');
		desk.line.trouble = () => undefined;
		await onHighlight('note', SENTENCE(33), { text: 'Obsidian cut, and changed' });
		await arrived('applied again', 33, 'Obsidian cut, and changed');

		await add(37, 'no answer');
		await koboSync();
		desk.line.trouble = (what) => (what === 'PUT /inbox' ? 'lost' : undefined);
		check('Obsidian sends the Inbox, and gets no answer', (await desk.sync()) !== '' && (await waiting()) === 0);
		desk.line.trouble = () => undefined;
		await arrived('after that', 37, 'no answer');

		await add(38, 'while leaving');
		await koboSync();
		await desk.run(`await reading.highlight('${A}', { text: ${JSON.stringify(SENTENCE(39))}, context: '', note: 'then left' })`);
		await desk.leave();
		check('Obsidian is left with a message waiting: it stays', (await waiting()) > 0);
		await koboSync();
		await arrived('after coming back', 38, 'while leaving');
		check('also what was made before leaving', (await onKobo()).includes(`${SENTENCE(39)}: then left`));

		await add(34, 'Obsidian killed');
		await koboSync();
		check('Obsidian is killed before the messages are deleted', await desk.kill('PUT /inbox'));
		await arrived('after it opens again', 34, 'Obsidian killed');

		await add(35, 'at the same time');
		await desk.run(`await reading.highlight('${A}', { text: ${JSON.stringify(SENTENCE(36))}, context: '', note: 'the other way' })`);
		await Promise.all([kobo.do('sync'), desk.sync()]);
		await arrived('both sync at the same moment', 35, 'at the same time');
		check('also what went the other way', (await onKobo()).includes(`${SENTENCE(36)}: the other way`));
	},
];

try {
	kobo = await Kobo.start();
	desk = await Desk.start(kobo.address);
	kobo.onRestart = (address) => desk.connect(address);
	const [articles, ...others] = OPERATIONS;
	const half = { marks: others.slice(0, 5), rest: others.slice(5) }[process.argv[2]] ?? others;
	for (const operation of [articles, ...half]) await operation();
	chapter('At the end');
	check('nothing waits on the server', (await waiting()) === 0);
	check('nothing was put aside', !exists('Reading/Sync problems.md'), exists('Reading/Sync problems.md') ? read('Reading/Sync problems.md') : '');
	const before = [read(MARKS), await onKobo()];
	await settle();
	check('another round of syncs changes nothing', same(before, [read(MARKS), await onKobo()]));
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
