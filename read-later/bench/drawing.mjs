// A drawing made with kobo-draw on an article: from the Kobo, through kobo-draw's own hub, to the
// highlights of the article in the real Obsidian. KOBO_DRAW is a checkout of kobo-draw.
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
const TWIN = 'https://example.com/houses?page=2&part=b#end';
const TITLE = 'The Houses: a "short" story?';
const NOTE = 'Reading/Inbox/The Houses.md';
const MARKS = 'Reading/Highlights/The Houses-highlights.md';
const TWIN_MARKS = 'Reading/Highlights/The Houses again-highlights.md';
const marks = () => (exists(MARKS) ? read(MARKS) : '');
const twinMarks = () => (exists(TWIN_MARKS) ? read(TWIN_MARKS) : '');

const work = fs.mkdtempSync(path.join(os.tmpdir(), 'read-later-hub-'));
const program = path.join(work, 'hub');
execFileSync('go', ['build', '-o', program, './cmd/kobodraw-hub'], { cwd: path.join(KOBO_DRAW, 'server'), stdio: 'inherit' });
const PORT = 18788 + SLOT * 10;
const flags = ['-data', path.join(work, 'data'), '-http', `127.0.0.1:${PORT + 1}`, '-tcp', `127.0.0.1:${PORT}`, '-export', path.join(VAULT, 'excalidraw')];
let hub, desk;
const startHub = async () => {
	hub = spawn(program, ['run', ...flags], { stdio: 'ignore' });
	await until(() => fetch(`http://127.0.0.1:${PORT + 1}/`).then(() => true, () => false));
};
const stopHub = async () => {
	const ended = new Promise((done) => hub.on('exit', done));
	hub.kill();
	await ended;
};
/** As Obsidian reads it: some links are in quotes in the file. */
const linkOf = (file) => desk.run(`return app.metadataCache.getCache(${JSON.stringify(`excalidraw/${file}`)})?.frontmatter?.link`);
const strokes = () => list('excalidraw').map((file) => read(`excalidraw/${file}`)).join('\n');

freshVault();
const article = (url) => houses(url, 'The Houses').replace(/^title:.*$/m, `title: '${TITLE}'`);
write(NOTE, article(A));
// Another article with the same title.
write('Reading/Inbox/The Houses again.md', article(TWIN));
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
try {
	await kobo.do('side', { side: 'computer' });
	check('Read later is paired', (await pair(kobo)).paired);
	desk = await Desk.start();
	const inFiles = (await kobo.do('tools')).first;
	check('in Tools of the file browser Draw is first, Read later second', inFiles.startsWith('Draw | Read later | '), inFiles);
	let r = await kobo.do('sync');
	check('without a Mac in kobo-draw a sync says nothing about drawings', r.ok && !/draw/i.test(r.said), r.said);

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
	check('the Mac does not answer: the article syncs, and the report says that drawings wait', r.ok && r.sent.highlights === 1 && r.said.includes('Draw could not reach the Mac'), r.said);
	check('the highlight is in the vault, without that note', marks().includes(`> ${SENTENCE(12)}`) && !marks().includes('Drawing in Draw'), marks());
	await startHub();
	r = await kobo.do('sync');
	check('the next sync sends it', r.said.includes('Pages of drawings sent: 2'), r.said);
	check('one file for the article', await until(() => list('excalidraw').length === 1 && strokes().includes('firststroke')), list('excalidraw'));
	const [file] = list('excalidraw');
	const link = `![[${file.replace(/\.md$/, '')}]]`;
	check('its link is the address of the article', await until(async () => (await linkOf(file)) === A), read(`excalidraw/${file}`).slice(0, 600));
	check('Obsidian shows it at the top of the highlights', await until(() => marks().includes(`---\n\n${link}\n\n`)), marks());
	check('and not at the other article with this title', twinMarks() === '', twinMarks());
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
	r = await kobo.do('sync');
	check('the change is sent', r.said.includes('Pages of drawings sent: 2'), r.said);
	check('into the same file, with both strokes', await until(() => strokes().includes('secondstroke')) && strokes().includes('firststroke') && list('excalidraw').length === 1, list('excalidraw'));
	await sleep(1000);
	check('the highlights are as they were', marks() === before, marks());
	r = await kobo.do('sync');
	check('a sync without a change sends nothing', !/draw/i.test(r.said), r.said);
	const { highlights, note } = (await kobo.do('state')).find(({ url }) => url === A);
	check('on the Kobo: one highlight with its note, and no note about the article', highlights.length === 1 && highlights[0].note === 'Drawing in Draw' && note === '', { highlights, note });

	console.log('\nthe other article with the same title');
	await kobo.do('open', { url: TWIN });
	await kobo.do('draw', { text: SENTENCE(20), id: 'twinstroke', y: 300 });
	await kobo.do('close');
	await kobo.do('sync');
	await until(() => list('excalidraw').length === 2);
	const twin = list('excalidraw').find((name) => name !== file);
	check('has a drawing of its own', list('excalidraw').length === 2 && (await until(async () => (await linkOf(twin)) === TWIN)), [list('excalidraw'), await linkOf(twin)]);
	const twinLink = `![[${twin?.replace(/\.md$/, '')}]]`;
	check('Obsidian shows it there', await until(() => twinMarks().includes(twinLink)) && !twinMarks().includes(link), twinMarks());
	check('and the first article keeps its own', marks().includes(link) && !marks().includes(twinLink), marks());
	const opens = async (url) => desk.run(`return reading.drawing(reading.article('${url}'))?.name`);
	check('each button opens its own', (await opens(A)) === file && (await opens(TWIN)) === twin, [await opens(A), await opens(TWIN)]);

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
	await kobo.do('sync');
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
