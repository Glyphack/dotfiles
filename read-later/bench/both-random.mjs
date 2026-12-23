// Random things on both sides, with random trouble. Everything you make gets its own mark, and a list
// here remembers it. At the end each one must be in the vault and on the Kobo, unless you took it away.
//   node both-random.mjs [seed] [rounds]
import fs from 'node:fs';
import path from 'node:path';
import { Desk, Kobo } from './both-lib.mjs';
import { VAULT, exists, freshVault, read, write } from './lib.mjs';
import { SENTENCE, WORD, houses } from './articles.mjs';

const seed = Number(process.argv[2] ?? Date.now() % 100000);
const rounds = Number(process.argv[3] ?? 22);
let state = seed;
const random = () => {
	state = (state + 0x6d2b79f5) | 0;
	let t = Math.imul(state ^ (state >>> 15), 1 | state);
	t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
	return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
};
const pick = (list) => list[Math.floor(random() * list.length)];
const chance = (p) => random() < p;

const HOUSES = 30;
const ARTICLES = ['one', 'two', 'three'].map((name) => ({
	url: `https://example.com/${name}`,
	title: `Story ${name}`,
	free: [
		...Array.from({ length: 10 }, (_, i) => ({ key: `word ${i + 1}`, text: WORD, nth: i + 1, context: `The keeper of house ${i + 1} lit the ${WORD} before dark.` })),
		...Array.from({ length: HOUSES }, (_, i) => ({ key: `sentence ${i + 1}`, text: SENTENCE(i + 1), context: '' })),
	],
}));
const keyOf = ({ text, around }) =>
	text === WORD ? `word ${/house (\d+) /.exec(around)?.[1]}` : `sentence ${/evening (\d+) /.exec(text)?.[1]}`;

/** What you made: mark or passage -> who took it away, if anyone. */
const texts = new Map();
const passages = new Map();
const history = [];
let marks = 0;
const say = (what) => history.push(what);
const newText = (side) => {
	const text = `${side}${++marks}x`;
	texts.set(text, '');
	return text;
};
const took = (note, who) => (note.match(/[KD]\d+x/g) ?? []).forEach((text) => texts.set(text, who));
const take = (article) => article.free.splice(Math.floor(random() * article.free.length), 1)[0];

let failed = 0;
const check = (what, ok, detail = '') => {
	if (!ok) failed++;
	console.log(`${ok ? 'ok  ' : 'FAIL'} ${what}${ok ? '' : ` ${typeof detail === 'string' ? detail : JSON.stringify(detail, null, 1)}`}`);
};

freshVault();
for (const { url, title } of ARTICLES) write(`Reading/Inbox/${title}.md`, houses(url, title, HOUSES));

let kobo, desk;
const entriesOf = async (url) =>
	(await desk.run(`return reading.highlightsOf(${JSON.stringify(url)})`)).entries.map(({ text, context, note, ...rest }) => ({ text, context, note, key: keyOf({ text, around: context }), ...rest }));

// What you do on the Kobo, in one article: open it, some things, and close it.
async function read_on_kobo() {
	const there = [];
	for (const article of ARTICLES) if ((await kobo.do('has', { url: article.url })).yes) there.push(article);
	const article = pick(there);
	if (!article) return;
	await kobo.do('wifi', { on: chance(0.3) });
	let { highlights } = await kobo.do('open', { url: article.url });
	for (let i = 1 + Math.floor(random() * 4); i > 0; i--) {
		const known = pick(highlights);
		const what = pick(['highlight', 'highlight', 'highlight', 'note', 'note', 'unhighlight', 'article_note', 'page']);
		if (what === 'highlight') {
			const passage = take(article);
			const note = chance(0.6) ? newText('K') : undefined;
			// One you took away in Obsidian can still be on the Kobo.
			if (!passage || highlights.some((one) => keyOf(one) === passage.key)) continue;
			passages.set(`${article.url} ${passage.key}`, '');
			const { id } = await kobo.do('highlight', { from: passage.text, nth: passage.nth, note });
			highlights.push({ id, text: passage.text, around: passage.context || passage.text, note: note ?? '' });
			say(`Kobo: ${article.title}, ${passage.key} [${note ?? ''}]`);
		} else if (what === 'note' && known) {
			const text = newText('K');
			const { before } = await kobo.do('note', { id: known.id, add: text });
			say(`Kobo: ${article.title}, ${keyOf(known)} [${before}] + ${text}`);
		} else if (what === 'unhighlight' && known) {
			const { note } = await kobo.do('unhighlight', { id: known.id });
			took(note, 'Kobo');
			passages.set(`${article.url} ${keyOf(known)}`, 'Kobo');
			highlights = highlights.filter((one) => one !== known);
			say(`Kobo: ${article.title}, ${keyOf(known)} [${note}] removed`);
		} else if (what === 'article_note') {
			const text = newText('K');
			const { before } = await kobo.do('article_note', { add: text });
			say(`Kobo: ${article.title}, about it [${before}] + ${text}`);
		} else if (what === 'page') {
			await kobo.do('page', { at: random() });
		}
	}
	if (chance(0.12)) {
		await kobo.do('later');
		say(`Kobo: ${article.title} to Later`);
	} else if (chance(0.08)) {
		await kobo.do('finish');
		say(`Kobo: ${article.title} finished`);
	} else if (chance(0.8)) {
		await kobo.do('close');
	}
}

// What you do at the desk, in one article.
async function read_at_desk() {
	const article = pick(ARTICLES);
	const url = JSON.stringify(article.url);
	for (let i = 1 + Math.floor(random() * 4); i > 0; i--) {
		const entries = await entriesOf(article.url);
		const known = pick(entries);
		const what = pick(['highlight', 'highlight', 'note', 'note', 'unhighlight', 'article_note', 'position', 'move', 'text']);
		if (what === 'highlight') {
			const passage = take(article);
			if (!passage) continue;
			const note = chance(0.6) ? newText('D') : '';
			passages.set(`${article.url} ${passage.key}`, '');
			await desk.run(`await reading.highlight(${url}, ${JSON.stringify({ text: passage.text, context: passage.context, note })})`);
			say(`Desk: ${article.title}, ${passage.key} [${note}]`);
		} else if (what === 'note' && known) {
			// As typed in the file: only that line changes.
			const text = newText('D');
			await desk.run(`
				const file = reading.highlightsFile(${url});
				await app.vault.process(file, (all) => {
					const parts = all.split(/^\\*\\*\\*$/m);
					const at = parts.findIndex((part, i) => i > 0 && part.includes(${JSON.stringify(`> ${known.text}\n`)}) && part.includes(${JSON.stringify(known.context)}));
					parts[at] = parts[at].trimEnd() + (${JSON.stringify(known.note)} ? ' ' : '\\n\\n') + '${text}\\n\\n';
					return parts.join('***');
				});`);
			say(`Desk: ${article.title}, ${known.key} [${known.note}] + ${text}`);
		} else if (what === 'unhighlight' && known) {
			// The note as it is when you do it, not as it was read before.
			const { note } = (await desk.run(`
				const before = (await reading.highlightsOf(${url})).entries.find((one) => one.text === ${JSON.stringify(known.text)} && one.context === ${JSON.stringify(known.context)});
				await reading.unhighlight(${url}, ${JSON.stringify({ text: known.text, context: known.context })});
				return { note: before?.note ?? '' };`));
			took(note, 'Desk');
			passages.set(`${article.url} ${known.key}`, 'Desk');
			say(`Desk: ${article.title}, ${known.key} [${note}] removed`);
		} else if (what === 'article_note') {
			const text = newText('D');
			await desk.run(`
				const { note } = await reading.highlightsOf(${url});
				await reading.setNote(${url}, note ? note + ' ${text}' : '${text}');`);
			say(`Desk: ${article.title}, about it + ${text}`);
		} else if (what === 'position') {
			await desk.run(`await reading.setProgress(${url}, ${random()}, new Date().toISOString())`);
		} else if (what === 'text') {
			await desk.run(`await app.vault.process(reading.article(${url}), (all) => all + '\\nOne more line.\\n')`);
			say(`Desk: ${article.title}, a line added to the article`);
		} else if (what === 'move') {
			const to = pick(['Inbox', 'Inbox', 'Later', 'Archive']);
			await desk.run(`await reading.move(${url}, '${to}')`);
			say(`Desk: ${article.title} to ${to}`);
		}
	}
}

const koboTrouble = () =>
	pick([
		() => [{ method: 'POST', path: '/messages', lost: true, skip: Math.floor(random() * 2) }],
		() => [{ method: 'POST', path: '/messages', status: 503 }],
		() => [{ method: 'GET', path: '/inbox', status: 500 }],
		() => [{ method: 'GET', path: '/inbox', lost: true }],
		() => [{ method: 'POST', path: '/messages', delay: 1.5 }],
	])();

async function sync_kobo() {
	if (chance(0.3)) await kobo.do('trouble', { rules: koboTrouble() });
	const willDie = chance(0.25);
	if (willDie) {
		await kobo.do('close');
		kobo.mayDie = true;
		await kobo.do('die', { method: 'POST', path: '/messages', when: pick(['before', 'after']), skip: Math.floor(random() * 2) });
	}
	const r = await kobo.do('sync');
	if (willDie && !r.died) {
		kobo.mayDie = false;
		await kobo.do('live');
	}
	if (!r.ok) say(`Kobo said: ${r.said ?? ''} ${r.problems ?? ''}`.replace(/\s+/g, ' '));
	say(`Kobo: sync ${r.died ? 'DIED' : r.ok ? 'ok' : 'FAILED'}${r.problems ? ` ${r.problems}` : ''}`);
	await kobo.do('trouble', { rules: [] });
}

async function sync_desk() {
	if (chance(0.1)) {
		const what = pick(['GET /messages', 'PUT /inbox', 'PUT /inbox']);
		say(`Desk: KILLED at ${what}`);
		await desk.kill(what);
		return;
	}
	if (chance(0.35)) {
		const what = pick(['GET /messages', 'PUT /inbox', 'PUT /inbox']);
		const how = pick(['cut', 'lost']);
		desk.line.trouble = (asked) => (asked === what ? how : undefined);
	}
	if (chance(0.3)) {
		say('Desk: left');
		await desk.leave();
	} else {
		say(`Desk: sync ${(await desk.sync()) || 'ok'}`);
	}
	desk.line.trouble = () => undefined;
}

try {
	console.log(`Seed ${seed}, ${rounds} rounds`);
	kobo = await Kobo.start();
	desk = await Desk.start(kobo.address);
	kobo.onRestart = (address) => desk.connect(address);
	await desk.sync();
	await kobo.do('sync');
	const count = { kobo: 0, desk: 0, both: 0 };
	for (let round = 0; round < rounds; round++) {
		// One side can go on for long without the other.
		if (chance(0.75)) await read_on_kobo();
		if (chance(0.75)) await read_at_desk();
		if (chance(0.15)) {
			count.both++;
			say('Both sync at once');
			await Promise.all([kobo.do('sync'), chance(0.3) ? desk.leave() : desk.sync()]);
		} else {
			if (chance(0.6)) count.kobo++, await sync_kobo();
			if (chance(0.6)) count.desk++, await sync_desk();
		}
	}

	// Quiet: everything in the Inbox, and a few syncs without trouble.
	await kobo.do('close');
	await kobo.do('wifi', { on: false });
	const quiet = async () => {
		const r = await kobo.do('sync');
		const failure = await desk.sync();
		return r.ok && !r.problems && !failure ? '' : JSON.stringify([r, failure]);
	};
	const first = [await quiet(), await quiet()];
	for (const { url } of ARTICLES) await desk.run(`await reading.move('${url}', 'Inbox')`);
	const later = [await quiet(), await quiet(), await quiet()];
	const device = await kobo.do('state');
	const last = [await quiet(), await quiet()];
	check('the last syncs all work', [...first, ...later, ...last].every((failure) => !failure), [first, later, last]);

	const all = fs.readdirSync(VAULT, { recursive: true }).filter((file) => file.startsWith('Reading') && file.endsWith('.md')).map((file) => fs.readFileSync(path.join(VAULT, file), 'utf8')).join('\n');
	const kept = [...texts].filter(([, gone]) => !gone).map(([text]) => text);
	const lost = kept.filter((text) => !new RegExp(`\\b${text}\\b`).test(all));
	check(`every note text you did not take away is in the vault (${kept.length} of ${texts.size})`, lost.length === 0, lost);
	const onDevice = device.flatMap(({ note, highlights }) => [note, ...highlights.map((one) => one.note)]).join('\n');
	const absent = kept.filter((text) => !new RegExp(`\\b${text}\\b`).test(onDevice));
	check('and on the Kobo', absent.length === 0, absent);

	const missing = [];
	const twice = [];
	const different = [];
	for (const { url, title } of ARTICLES) {
		const entries = await entriesOf(url);
		const there = device.find((one) => one.url === url)?.highlights ?? [];
		const atDesk = new Map(entries.map(({ key, note }) => [key, note]));
		const atKobo = new Map(there.map((one) => [keyOf(one), one.note]));
		if (atDesk.size !== entries.length) twice.push(`${title}, in the vault: ${entries.map(({ key }) => key)}`);
		if (atKobo.size !== there.length) twice.push(`${title}, on the Kobo: ${there.map(keyOf)}`);
		for (const [name, gone] of passages) {
			if (!name.startsWith(`${url} `) || gone) continue;
			const key = name.slice(url.length + 1);
			if (!atDesk.has(key)) missing.push(`${title}, ${key}, in the vault`);
			if (!atKobo.has(key)) missing.push(`${title}, ${key}, on the Kobo`);
		}
		for (const [key, note] of atDesk) if (atKobo.get(key) !== note) different.push([title, key, note, atKobo.get(key) ?? null]);
		const { note } = await desk.run(`return reading.highlightsOf('${url}')`);
		if (note !== device.find((one) => one.url === url)?.note) different.push([title, 'about it', note, device.find((one) => one.url === url)?.note]);
	}
	const madeAndKept = [...passages.values()].filter((gone) => !gone).length;
	check(`every highlight you did not take away is on both sides (${madeAndKept} of ${passages.size})`, missing.length === 0, missing);
	check('none is there twice', twice.length === 0, twice);
	check('and both sides have the same notes', different.length === 0, different);
	check('nothing waits on the server', (await (await fetch(`${kobo.address}/messages`)).json()).messages.length === 0);
	check('nothing was put aside', !exists('Reading/Sync problems.md'), exists('Reading/Sync problems.md') ? read('Reading/Sync problems.md') : '');
	const died = history.filter((line) => /DIED|KILLED/.test(line)).length;
	const broken = history.filter((line) => /sync/.test(line) && !/ok|DIED/.test(line)).length;
	console.log(`${count.kobo} syncs of the Kobo, ${count.desk} of Obsidian, ${count.both} at once; ${broken} cut off, ${died} times one of them died.`);
} catch (error) {
	failed++;
	console.log('FAIL', error);
} finally {
	await kobo?.stop();
	await desk?.stop();
}
if (failed && desk) console.log(`\nWhat Obsidian got:\n${[...desk.line.given.values()].map((message) => JSON.stringify(message)).join('\n')}`);
if (failed) console.log(`\nWhat happened:\n${history.map((line, i) => `${i + 1}. ${line}`).join('\n')}`);
console.log(failed ? `\n${failed} failed, seed ${seed}` : '\nAll good.');
process.exit(failed ? 1 : 0);
