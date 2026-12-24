// Goes through the "Done when" of phases 1 to 3 in the real app.
import fs from 'node:fs';
import path from 'node:path';
import { Obsidian, VAULT, exists, freshVault, list, read, sleep, write } from './lib.mjs';
import { LONG, SHORT } from './articles.mjs';

let failed = 0;
const check = (what, ok, detail = '') => {
	if (!ok) failed++;
	console.log(`${ok ? 'ok  ' : 'FAIL'} ${what}${ok ? '' : ` ${typeof detail === 'string' ? detail : JSON.stringify(detail)}`}`);
};
const mode = `app.workspace.activeLeaf.view.getMode?.()`;
const active = `app.workspace.getActiveFile()?.path`;
const scroll = `app.workspace.activeLeaf.view.previewMode.getScroll()`;
const marks = `[...app.workspace.activeLeaf.view.previewMode.renderer.sections].flatMap(({ el }) => [...el.querySelectorAll('mark.dots-highlight')].map((mark) => mark.textContent))`;
const FILE = 'Reading/Highlights/The long read-highlights.md';

freshVault();
write('Note.md', 'A normal note.\n');
write('Other.md', '---\nsource: https://example.com/other?utm_source=x\n---\nNot an article.\n');
let o = await Obsidian.start();
try {
	console.log('\nPhase 1: the reading list');
	check('makes the folders and the list', list('Reading').join() === 'Archive,Highlights,Inbox,Later,Reading.base', list('Reading'));
	const create = (path, text) => o.eval(`app.vault.create(${JSON.stringify(path)}, ${JSON.stringify(text)}).then(() => {})`);
	await create('Reading/Later/The long read.md', LONG);
	await sleep(1200);
	await create('Reading/Inbox/The long read.md', LONG.replace('/long"', '/long?utm_source=x&fbclid=2"'));
	await sleep(1500);
	check('a second clip of a page is a second note, and none is removed',
		list('Reading/Later').join() === 'The long read.md' && list('Reading/Inbox').join() === 'The long read.md' && list('.trash').length === 0,
		[list('Reading/Later'), list('Reading/Inbox'), list('.trash')]);
	check('without its tracking', /^source: "?https:\/\/example\.com\/long"?$/m.test(read('Reading/Inbox/The long read.md')), read('Reading/Inbox/The long read.md').slice(0, 300));
	const { both } = await o.eval(`(async () => {
		const { reading } = app.plugins.plugins.dots;
		await reading.highlight('https://example.com/long', { text: 'The end.', context: '', note: '' });
		return { both: [reading.article('https://example.com/long').path, (await reading.highlightsOf('https://example.com/long')).entries.length, (await reading.inbox()).length] };
	})()`);
	check('both have the same highlights, and the one in the Inbox is the one you read', both.join() === 'Reading/Inbox/The long read.md,1,1', both);
	const button = (text) => o.eval(`[...document.querySelectorAll('.modal button')].find((el) => el.textContent === ${JSON.stringify(text)}).click()`);
	await o.command('tidy-reading');
	await o.until(`!!document.querySelector('.modal li')`);
	const shown = await o.eval(`[...document.querySelectorAll('.modal li')].map((el) => el.innerText.trim())`);
	await o.shot('tidy');
	check('Tidy reading shows the double one and the one that stays', shown.join() === 'Reading/Later/The long read.md\nStays: Reading/Inbox/The long read.md', shown);
	await button('Cancel');
	await sleep(600);
	check('Cancel removes nothing', exists('Reading/Later/The long read.md') && list('.trash').length === 0);
	await o.command('tidy-reading');
	await o.until(`!!document.querySelector('.modal li')`);
	await button('Move to trash');
	await sleep(1200);
	check('after confirming only that one is in the trash', !exists('Reading/Later/The long read.md') && exists('Reading/Inbox/The long read.md') && list('.trash').join() === 'The long read.md', list('.trash'));
	await o.command('tidy-reading');
	await sleep(600);
	check('and then nothing is double', await o.eval(`!document.querySelector('.modal') && [...document.querySelectorAll('.notice')].some((el) => el.textContent === 'No article is saved twice.')`));
	fs.rmSync(path.join(VAULT, FILE));
	await sleep(1200);
	await o.eval(`app.plugins.plugins.dots.reading.move('https://example.com/long', 'Later')`);
	// As iCloud does, when you move it on another device.
	const onDisk = async (from, to) => {
		fs.renameSync(path.join(VAULT, `Reading/${from}/Moved.md`), path.join(VAULT, `Reading/${to}/Moved.md`));
		await sleep(1500);
		return exists(`Reading/${to}/Moved.md`) && !exists(`Reading/${from}/Moved.md`) && list('.trash').length === 1;
	};
	await create('Reading/Inbox/Moved.md', SHORT('https://example.com/moved', 'Moved'));
	await sleep(1200);
	check('an article that another program moves stays where it is put',
		(await onDisk('Inbox', 'Later')) && (await onDisk('Later', 'Inbox')) && (await onDisk('Inbox', 'Archive')), [list('Reading/Later'), list('Reading/Inbox'), list('Reading/Archive'), list('.trash')]);
	fs.rmSync(path.join(VAULT, 'Reading/Archive/Moved.md'));
	await sleep(1000);
	await create('Reading/Later/Short.md', SHORT('https://example.com/short?id=1&utm_medium=y&gclid=3'));
	await sleep(1500);
	check('the source is clean, other parameters stay', read('Reading/Later/Short.md').includes('source: https://example.com/short?id=1\n'), read('Reading/Later/Short.md'));
	check('notes elsewhere are left alone', read('Other.md').includes('utm_source=x'));

	await o.open('Note.md');
	check('a normal note opens in editing mode', (await o.eval(mode)) === 'source');
	await o.open('Reading/Later/Short.md');
	check('an article opens in reading mode', await o.until(`${mode} === 'preview'`));
	await o.eval(`app.commands.executeCommandById('markdown:toggle-preview')`);
	await sleep(500);
	await o.eval(`app.workspace.trigger('layout-change')`);
	await sleep(500);
	check('an article can be switched to editing by hand', (await o.eval(mode)) === 'source');
	await o.open('Reading/Later/The long read.md');
	check('the next article opens in reading mode', await o.until(`${mode} === 'preview'`));
	await o.open('Note.md');
	check('the tab gets its mode back', await o.until(`${mode} === 'source'`));
	await sleep(500);
	check('and keeps it', (await o.eval(mode)) === 'source');
	await o.eval(`app.workspace.activeLeaf.history.back()`);
	await sleep(1000);
	check('back to the article: reading mode', (await o.eval(mode)) === 'preview');
	await o.open('Note.md');
	await sleep(800);
	check('and the mode back again', (await o.eval(mode)) === 'source');
	await o.eval(`app.commands.executeCommandById('markdown:toggle-preview')`);
	await sleep(400);
	await o.open('Reading/Later/Short.md');
	await sleep(600);
	await o.open('Note.md');
	await sleep(600);
	check('a tab in reading mode stays in reading mode', (await o.eval(mode)) === 'preview');
	await o.eval(`app.commands.executeCommandById('markdown:toggle-preview')`);

	await o.open('Reading/Later/Short.md');
	await sleep(500);
	await o.command('read-now');
	check('Read now moves to Inbox', await o.until(`${active} === 'Reading/Inbox/Short.md'`), await o.eval(active));
	await o.command('move-to-later');
	check('Move to Later moves back', await o.until(`${active} === 'Reading/Later/Short.md'`));
	await o.command('archive-article');
	await sleep(800);
	check('Archive moves and closes', exists('Reading/Archive/Short.md') && (await o.eval(active)) !== 'Reading/Archive/Short.md');
	await o.eval(`app.plugins.plugins.dots.reading.addLink('https://example.com/short?id=1&fbclid=9')`);
	await sleep(1500);
	check('saving the link of an archived article brings it back', list('Reading/Later').join() === 'Short.md,The long read.md' && list('Reading/Archive').length === 0, [list('Reading/Later'), list('Reading/Archive')]);
	await o.open('Reading/Reading.base');
	await sleep(1500);
	const cards = await o.eval(`[...document.querySelectorAll('.bases-cards-item')].map((el) => el.innerText.trim()).filter((text) => !text.startsWith('Fj'))`);
	check('the list shows the articles', cards.length === 2, cards);
	await o.shot('base');
	await o.eval(`[...document.querySelectorAll('.bases-cards-item')].find((el) => el.textContent.includes('Short')).click()`);
	check('a card opens its article in reading mode', await o.until(`${active}?.startsWith('Reading/Later/') && ${mode} === 'preview'`), await o.eval(active));

	console.log('\nPhase 2: highlights and position');
	const article = read('Reading/Later/The long read.md');
	await o.open('Reading/Later/The long read.md');
	await o.until(`${mode} === 'preview'`);
	await sleep(1500);
	const act = async (button) => {
		if (!(await o.until(`!!document.querySelector('.dots-selection-bar')`))) throw new Error('No buttons');
		await o.pressOn(`.dots-selection-bar button:nth-child(${button})`);
		await sleep(900);
	};
	await o.select('set', 'set', 4);
	await sleep(500);
	await o.shot('buttons');
	await act(1);
	await o.select('It was sunset when the reset began.');
	await act(2);
	await o.eval(`(() => {
		const input = document.querySelector('.dots-form textarea');
		input.value = 'My own words.\\n\\nWith a [[Note]].';
		input.dispatchEvent(new Event('input'));
	})()`);
	await o.shot('note');
	await o.pressOn('.dots-form button.mod-cta');
	await sleep(900);
	await o.select('Paragraph 5 goes', 'Paragraph 6 goes on about margins');
	await act(1);
	const file = read(FILE);
	console.log(file.replace(/^/gm, '     | '));
	const entries = `app.plugins.plugins.dots.reading.highlightsOf('https://example.com/long').then(({ entries }) => entries.map(({ text, context, note }) => [text, context, note]))`;
	check('a word, a sentence and two paragraphs give three entries', (await o.eval(entries)).length === 3, await o.eval(entries));
	const word = (await o.eval(entries))[0];
	check('the word has its sentence', word[0] === 'set' && /^Nobody will set paragraph 2 apart/.test(word[1]), word);
	await o.select('margins');
	await act(3);
	await o.select('Margins'.toLowerCase());
	await act(3);
	check('Save word saves it once', read('Reading/Words.md') === 'margins\n', read('Reading/Words.md'));
	check('the article itself is unchanged', read('Reading/Later/The long read.md') === article);

	// Typing in the file, also while it is open and not saved yet.
	const typed = read(FILE).replace('***\n', 'My note about it all.\n\n> with a quote\n\n***\n') + '\nloose words   \n';
	write(FILE, typed);
	await sleep(800);
	await o.eval(`app.workspace.getLeaf('split').openFile(app.vault.getFileByPath(${JSON.stringify(FILE)}), { state: { mode: 'source' } })`);
	await sleep(800);
	await o.eval(`(() => {
		const { editor } = app.workspace.activeLeaf.view;
		editor.replaceRange('typed just now ', editor.offsetToPos(editor.getValue().indexOf('loose')));
	})()`);
	await o.eval(`app.plugins.plugins.dots.reading.highlight('https://example.com/long', { text: 'The end.', context: '', note: '' })`);
	await sleep(3000);
	const now = read(FILE);
	check('text typed by hand stays, also typed the moment before',
		now === `${typed.replace('loose', 'typed just now loose')}\n***\n\n> The end.\n\n***\n`, now);
	check('the note about the article is read', (await o.eval(`app.plugins.plugins.dots.reading.highlightsOf('https://example.com/long')`)).note === 'My note about it all.\n\n> with a quote');
	await o.eval(`app.workspace.activeLeaf.detach()`);

	console.log('\nPhase 3: colors');
	await o.open('Note.md');
	await sleep(400);
	await o.open('Reading/Later/The long read.md');
	await sleep(1500);
	const colored = await o.eval(marks);
	check('all highlights are colored', colored.join('|').includes('It was sunset when the reset began.') && colored.includes('set'), colored);
	const place = await o.eval(`[...app.workspace.activeLeaf.view.previewMode.renderer.sections].map(({ el }) => el).find((el) => [...el.querySelectorAll('mark')].some((mark) => mark.textContent === 'set')).textContent`);
	check('the word is colored in its own sentence', place.includes('Nobody will set paragraph 2 apart'), place);
	await o.shot('colors');
	await o.eval(`app.workspace.activeLeaf.view.previewMode.applyScroll(120)`);
	await sleep(800);
	const at = await o.eval(scroll);
	await o.eval(`app.plugins.plugins.dots.reading.highlight('https://example.com/long', { text: 'and another item', context: '', note: 'x' })`);
	await sleep(1200);
	check('a new color does not move the page', Math.abs((await o.eval(scroll)) - at) < 0.2, [at, await o.eval(scroll)]);
	check('and is there', (await o.eval(marks)).join('').includes('and another item'), await o.eval(marks));

	const words = `app.plugins.plugins.dots.reading`;
	for (let i = 10; i < 20; i++) {
		await o.eval(`${words}.highlight('https://example.com/long', { text: 'set', context: 'Nobody will set paragraph ${i} apart from the others, unless they look at its number.', note: '' })`);
	}
	await sleep(1000);
	const places = await o.eval(`[...app.workspace.activeLeaf.view.previewMode.renderer.sections].flatMap(({ el }) => [...el.querySelectorAll('mark')].filter((mark) => mark.textContent === 'set').map(() => +/Paragraph (\\d+)/.exec(el.textContent)[1]))`);
	check('ten times the same word are colored in ten places', places.join() === '2,10,11,12,13,14,15,16,17,18,19', places);

	await o.eval(`app.workspace.activeLeaf.view.previewMode.applyScroll(0)`);
	await sleep(600);
	await o.pressOn('.dots-highlight-icon.has-note');
	check('the icon opens the highlights file', await o.until(`${active} === ${JSON.stringify(FILE)}`));
	await sleep(1000);
	check('in the mode of the tab', (await o.eval(mode)) === 'source');
	await o.shot('highlights-editing');
	const visible = `(() => { const pane = app.workspace.activeLeaf.containerEl.getBoundingClientRect(); return (el) => { const box = el.getBoundingClientRect(); return box.height > 0 && box.top >= pane.top && box.bottom <= pane.bottom; }; })()`;
	check('at that highlight', await o.eval(`[...document.querySelectorAll('.workspace-leaf.mod-active .cm-line')].some((el) => el.textContent.includes('It was sunset') && ${visible}(el))`));
	check('Show in article is there while editing', await o.eval(`document.querySelectorAll('.workspace-leaf.mod-active .cm-content .dots-show-in-article').length`) > 0);
	await o.eval(`app.commands.executeCommandById('markdown:toggle-preview')`);
	await sleep(1000);
	await o.shot('highlights-reading');
	const links = await o.eval(`[...app.workspace.activeLeaf.view.previewMode.renderer.sections].reduce((sum, { el }) => sum + el.querySelectorAll('.dots-show-in-article').length, 0)`);
	check('and in reading mode, one for each highlight', links === (await o.eval(entries)).length, links);
	await o.eval(`(() => {
		const { sections } = app.workspace.activeLeaf.view.previewMode.renderer;
		const at = sections.findIndex(({ el }) => el.textContent.includes('number.') && el.textContent.includes('paragraph 17'));
		sections.slice(0, at).reverse().find(({ el }) => el.querySelector('.dots-show-in-article')).el.querySelector('.dots-show-in-article').click();
	})()`);
	check('Show in article opens the article', await o.until(`${active} === 'Reading/Later/The long read.md'`));
	await sleep(1500);
	const inView = await o.eval(`[...document.querySelectorAll('.workspace-leaf.mod-active mark.is-target')].map((el) => [el.closest('p').textContent.slice(0, 14), ${visible}(el)])`);
	check('at the passage', JSON.stringify(inView) === '[["Paragraph 17 g",true]]', inView);
	await o.shot('jump');

	console.log('\nPosition');
	const progress = () => (exists('Reading/progress.json') ? JSON.parse(read('Reading/progress.json')) : {});
	await o.eval(`app.workspace.activeLeaf.view.previewMode.applyScroll(200)`);
	await sleep(4500);
	const saved = progress()['https://example.com/long'];
	check('saved a few seconds after scrolling', saved?.progress > 0.5, progress());
	const stamp = saved?.at;
	await o.open('Note.md');
	await sleep(600);
	await o.open('Reading/Later/The long read.md');
	await sleep(4500);
	check('opens where you were', Math.abs((await o.eval(scroll)) - 200) < 1, await o.eval(scroll));
	check('opening alone writes nothing', progress()['https://example.com/long'].at === stamp);
	await o.eval(`app.workspace.activeLeaf.view.previewMode.applyScroll(100)`);
	await sleep(500);
	await o.open('Note.md');
	await sleep(500);
	const left = progress()['https://example.com/long'].progress;
	check('saved when leaving, before the few seconds', Math.abs(left - 100 / LONG.split('\n').length) < 0.01, progress());

	await o.open('Reading/Later/The long read.md');
	await sleep(1500);
	await o.stop();
	o = await Obsidian.start();
	await sleep(2500);
	check('opens there again after a restart', Math.abs((await o.eval(scroll)) - 100) < 1, [await o.eval(active), await o.eval(scroll)]);
	await o.open('Note.md');
	await sleep(800);
	check('and a normal note is in editing mode then', (await o.eval(mode)) === 'source');
	await o.open('Reading/Later/The long read.md');
	await sleep(1000);
	await o.command('move-to-later');
	check('kept in Later', !!progress()['https://example.com/long']);
	await o.command('archive-article');
	await sleep(1500);
	check('removed on archive', !progress()['https://example.com/long'], progress());
	check('the highlights file stays', exists(FILE));

	console.log('\nDrawings, without kobo-draw and without Excalidraw');
	const inInbox = (name, url, title) => write(`Reading/Inbox/${name}.md`, SHORT(url, title));
	inInbox('Monday', 'https://example.com/monday', 'The News');
	inInbox('Tuesday', 'https://example.com/tuesday', 'The News');
	inInbox('Old', 'https://example.com/old', 'Old one');
	write('Reading/Inbox/No source.md', '---\ntitle: No source\n---\nSaved by hand.\n');
	write('Clippings/Dune.md', '---\nbook: Dune\nfile: Dune.epub\n---\n\n***\n\n> spice\n\n***\n');
	await sleep(1500);
	const draw = (name, book, link, folder = 'excalidraw') =>
		write(`${folder}/${name}.excalidraw.md`, `---\nexcalidraw-plugin: parsed\nsource: kobo-draw\nkobodraw-id: ${name}\nbook: "[[${book}]]"\n${link === undefined ? '' : `link: ${link}\n`}---\n`);
	draw('tuesday', 'The News', 'https://example.com/tuesday?utm_source=x');
	draw('gone', 'The News', 'https://example.com/gone');
	draw('old', 'Old one');
	draw('empty', 'Old one', '');
	draw('number', 'Old one', '7');
	draw('list', 'Old one', '[https://example.com/monday]');
	draw('words', 'Old one', 'not a link');
	draw('dune', 'Dune');
	draw('by-hand', 'No source');
	await sleep(3000);
	const shows = (file) => (exists(file) ? [...read(file).matchAll(/!\[\[(.*?)\.excalidraw\]\]/g)].map(([, name]) => name).sort().join() : 'no file');
	const shownIn = ['Monday', 'Tuesday', 'Old', 'No source'].map((name) => shows(`Reading/Highlights/${name}-highlights.md`));
	check('with a link: at that article only, and nowhere when there is none', shownIn[0] === 'no file' && shownIn[1] === 'tuesday', shownIn);
	check('without a link, or with one that is no address: by the title', shownIn[2] === 'empty,list,number,old,words', shownIn);
	check('a note without a source has none', shownIn[3] === 'no file' && read('Reading/Inbox/No source.md').endsWith('---\nSaved by hand.\n'), shownIn);
	check('a book of your own has its drawing, and its highlights as they were', shows('Clippings/Dune.md') === 'dune' && read('Clippings/Dune.md').endsWith('> spice\n\n***\n'), read('Clippings/Dune.md'));
	const opens = await o.eval(`(() => { const { reading } = app.plugins.plugins.dots; return ['Monday', 'Tuesday', 'No source'].map((name) => reading.drawing(app.vault.getFileByPath('Reading/Inbox/' + name + '.md'))?.basename ?? ''); })()`);
	check('the button opens the same one', opens.join() === ',tuesday.excalidraw,', opens);
	draw('between', 'The News', 'https://example.com/tuesday', 'Reading/Inbox');
	await sleep(1500);
	const known = await o.eval(`(async () => { const { reading } = app.plugins.plugins.dots; return [reading.urlOf(app.vault.getFileByPath('Reading/Inbox/between.excalidraw.md')), reading.article('https://example.com/tuesday').path, ...(await reading.inbox()).map(({ url }) => url)]; })()`);
	check('a drawing between the articles is none, and does not go to the Kobo',
		known.join() === ',Reading/Inbox/Tuesday.md,https://example.com/monday,https://example.com/old,https://example.com/tuesday', known);
	await o.eval(`document.querySelectorAll('.notice').forEach((el) => el.remove())`);
	await o.command('tidy-reading');
	await sleep(800);
	check('nor is it double for Tidy reading', await o.eval(`!document.querySelector('.modal') && [...document.querySelectorAll('.notice')].some((el) => el.textContent === 'No article is saved twice.')`));
	check('no errors in the console', o.errors.length === 0, o.errors.join('\n'));
} catch (error) {
	failed++;
	console.log('FAIL', error);
	await o.shot('failed').catch(() => undefined);
} finally {
	await o.stop();
}
console.log(failed ? `\n${failed} failed` : '\nAll good.');
process.exit(failed ? 1 : 0);
