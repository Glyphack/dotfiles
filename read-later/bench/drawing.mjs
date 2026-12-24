// A drawing made with kobo-draw on an article: from the Kobo, through kobo-draw's own hub, to the
// highlights of the article in the real Obsidian. The highlight under it goes with Read later, the
// drawing with kobo-draw. KOBO_DRAW is a checkout of kobo-draw.
import { execFileSync, spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { Desk, pair, startKobo } from './computer-lib.mjs';
import { SLOT, VAULT, exists, freshVault, list, read, sleep, write } from './lib.mjs';
import { SENTENCE, houses } from './articles.mjs';

const { KOBO_DRAW } = process.env;
if (!KOBO_DRAW) throw new Error('KOBO_DRAW is not set: the folder of a checkout of kobo-draw.');

let failed = 0;
const check = (what, ok, detail = '') => {
	if (!ok) failed++;
	console.log(`${ok ? 'ok  ' : 'FAIL'} ${what}${ok ? '' : ` ${typeof detail === 'string' ? detail : JSON.stringify(detail)}`}`);
};
const until = async (isSo, ms = 15000) => {
	for (const end = Date.now() + ms; Date.now() < end; await sleep(200)) if (await isSo()) return true;
	return false;
};

const A = 'https://example.com/houses';
const TITLE = 'The Houses: a "short" story?';
const NOTE = 'Reading/Inbox/The Houses.md';
const MARKS = 'Reading/Highlights/The Houses-highlights.md';
const marks = () => (exists(MARKS) ? read(MARKS) : '');

const work = fs.mkdtempSync(path.join(os.tmpdir(), 'read-later-hub-'));
const program = path.join(work, 'hub');
execFileSync('go', ['build', '-o', program, './cmd/kobodraw-hub'], { cwd: path.join(KOBO_DRAW, 'server'), stdio: 'inherit' });
const PORT = 18788 + SLOT * 10;
const flags = ['-data', path.join(work, 'data'), '-http', `127.0.0.1:${PORT + 1}`, '-tcp', `127.0.0.1:${PORT}`, '-export', path.join(VAULT, 'excalidraw')];
let hub;
const startHub = async () => {
	hub = spawn(program, ['run', ...flags], { stdio: 'ignore' });
	await until(() => fetch(`http://127.0.0.1:${PORT + 1}/`).then(() => true, () => false));
};
const stopHub = async () => {
	const ended = new Promise((done) => hub.on('exit', done));
	hub.kill();
	await ended;
};
const NOTHING = 'Nothing had changed on either side.';
const strokes = () => list('excalidraw').map((file) => read(`excalidraw/${file}`)).join('\n');

freshVault();
write(NOTE, houses(A, 'The Houses').replace(/^title:.*$/m, `title: '${TITLE}'`));
// The real Excalidraw, when it is there (README.md).
const EXCALIDRAW = path.join(import.meta.dirname, 'app/obsidian-excalidraw-plugin');
if (fs.existsSync(EXCALIDRAW)) {
	fs.cpSync(EXCALIDRAW, path.join(VAULT, '.obsidian/plugins/obsidian-excalidraw-plugin'), { recursive: true });
	write('.obsidian/community-plugins.json', '["dots", "obsidian-excalidraw-plugin"]');
	// Or it opens with a window about what is new.
	const { version } = JSON.parse(fs.readFileSync(path.join(EXCALIDRAW, 'manifest.json'), 'utf8'));
	write('.obsidian/plugins/obsidian-excalidraw-plugin/data.json', JSON.stringify({ previousRelease: version, showReleaseNotes: false }));
}
await startHub();
const kobo = await startKobo([path.join(KOBO_DRAW, 'app/kobodraw.koplugin')]);
let desk;
try {
	await kobo.do('side', { side: 'computer' });
	check('Read later is paired', (await pair(kobo)).paired);
	desk = await Desk.start();
	const inFiles = (await kobo.do('tools')).first;
	check('in Tools of the file browser Draw is first, Read later second', inFiles.startsWith('Draw | Read later | '), inFiles);
	let r = await kobo.do('sync');
	check('the article comes to the Kobo', r.ok && r.taken.articles === 1, r.said);

	const window = spawn(program, ['pair', ...flags], { stdio: ['pipe', 'pipe', 'inherit'] });
	await sleep(1000);
	const { code } = await kobo.do('draw_pair', { port: PORT });
	window.stdin.write(`${code}\n`);
	check('kobo-draw is paired', (await kobo.do('draw_paired')).yes, code);
	window.kill();

	console.log('\nthe first drawing');
	// Its live connection must not be what brings it.
	await stopHub();
	await kobo.do('open', { url: A });
	const inBook = (await kobo.do('tools')).first;
	check('in Tools of a book too', inBook.startsWith('Draw | Read later | '), inBook);
	const drawn = await kobo.do('draw', { text: SENTENCE(12), id: 'firststroke', y: 300 });
	check('kobo-draw writes its own note on the highlight', drawn.note === 'Drawing in Draw', drawn);
	await kobo.do('close');
	r = await kobo.do('sync');
	check('the article syncs, without a word about the drawing', r.ok && r.sent.highlights === 1 && !/draw/i.test(r.said), r.said);
	const entries = () => desk.run(`return (await reading.highlightsOf('${A}')).entries.map(({ text, note }) => [text, note])`);
	const only = JSON.stringify([[SENTENCE(12), 'Drawing in Draw']]);
	await desk.seen();
	check('the highlight is in the vault as any other, with that note', JSON.stringify(await entries()) === only, marks());
	const synced = marks();
	r = await kobo.do('sync');
	check('a second sync changes nothing', r.said.includes(NOTHING) && marks() === synced, r.said);
	check('and no drawing came with it', list('excalidraw').length === 0, list('excalidraw'));
	await startHub();
	r = await kobo.do('draw_send');
	check('kobo-draw sends it', r.ok && r.sent === 2, r);
	check('one file for the article', await until(() => list('excalidraw').length === 1 && strokes().includes('firststroke')), list('excalidraw'));
	const [file] = list('excalidraw');
	const link = `![[${file.replace(/\.md$/, '')}]]`;
	check('Obsidian shows it at the top of the highlights', await until(() => marks().includes(`---\n\n${link}\n\n`)), marks());
	check('and it is not the note about the article', (await desk.run(`return (await reading.highlightsOf('${A}')).note`)) === '');

	console.log('\nin Obsidian');
	const app = desk.app;
	const button = `[...document.querySelectorAll('.view-action[aria-label="Open drawing"]')].length`;
	await app.eval(`app.workspace.openLinkText(${JSON.stringify(NOTE)}, '', false)`);
	check('the article has a button, once', await until(async () => (await app.eval(button)) === 1), await app.eval(button));
	await app.eval(`document.querySelector('.view-action[aria-label="Open drawing"]').click()`);
	check('that opens the drawing', await until(async () => (await app.eval('app.workspace.getActiveFile()?.path')) === `excalidraw/${file}`), await app.eval('app.workspace.getActiveFile()?.path'));
	await sleep(3000);
	await app.shot('drawing');
	await app.eval(`app.workspace.openLinkText(${JSON.stringify(MARKS)}, '', false)`);
	await sleep(3000);
	await app.shot('drawing-highlights');

	console.log('\ndrawing more');
	const before = marks();
	await stopHub();
	await kobo.do('open', { url: A });
	await kobo.do('draw', { text: SENTENCE(12), id: 'secondstroke', y: 600 });
	await kobo.do('close');
	await startHub();
	r = await kobo.do('draw_send');
	check('the change is sent', r.ok && r.sent === 2, r);
	check('into the same file, with both strokes', await until(() => strokes().includes('secondstroke')) && strokes().includes('firststroke') && list('excalidraw').length === 1, list('excalidraw'));
	await sleep(1000);
	check('the highlights are as they were', marks() === before, marks());
	r = await kobo.do('sync');
	check('for Read later nothing changed', r.said.includes(NOTHING) && marks() === before, r.said);
	await desk.seen();
	check('in Obsidian: still one highlight with its note', JSON.stringify(await entries()) === only, marks());
	const { highlights, note } = (await kobo.do('state'))[0];
	check('on the Kobo: one highlight with its note, and no note about the article', highlights.length === 1 && highlights[0].note === 'Drawing in Draw' && note === '', { highlights, note });

	console.log('\nyour own hand');
	write(MARKS, marks().replace(`${link}\n\n`, ''));
	await desk.seen();
	await sleep(1000);
	check('a drawing you take out of the highlights stays out', !marks().includes(link), marks());
	const again = async () => {
		desk = await Desk.start();
		await desk.seen();
		await sleep(2000);
	};
	// Closed as you do. What Obsidian remembers is lost when it is killed.
	await desk.app.eval('window.close()').catch(() => undefined);
	await until(() => desk.app.process.exitCode !== null, 5000);
	await desk.stop();
	await again();
	check('also when Obsidian starts again', !marks().includes(link), marks());
	await desk.stop();
	await kobo.do('open', { url: A });
	await kobo.do('draw', { text: SENTENCE(12), id: 'thirdstroke', y: 900 });
	await kobo.do('close');
	await kobo.do('draw_send');
	check('a change that comes while Obsidian is closed', await until(() => strokes().includes('thirdstroke')));
	await again();
	check('shows it again when Obsidian starts', marks().includes(link), marks());
} catch (error) {
	failed++;
	console.log(error);
	await desk?.app.shot('failed').catch(() => undefined);
} finally {
	await desk?.stop();
	await kobo.stop();
	hub.kill();
	fs.rmSync(work, { recursive: true, force: true });
}
console.log(failed ? `\n${failed} wrong` : '\nall good');
process.exit(failed ? 1 : 0);
