// The phone, as far as Obsidian can emulate it: loading, the buttons by touch, the looks.
import { Obsidian, exists, freshVault, list, read, sleep, write } from './lib.mjs';
import { LONG, SHORT } from './articles.mjs';

let failed = 0;
const check = (what, ok, detail = '') => {
	if (!ok) failed++;
	console.log(`${ok ? 'ok  ' : 'FAIL'} ${what}${ok ? '' : ` ${JSON.stringify(detail)}`}`);
};
const active = `app.workspace.getActiveFile()?.path`;
const mode = `app.workspace.activeLeaf.view.getMode?.()`;
const FILE = 'Reading/Highlights/The long read-highlights.md';

freshVault();
write('Note.md', 'A normal note.\n');
write('Reading/Later/The long read.md', LONG);
write('Reading/Later/Short.md', SHORT('https://example.com/short'));
const o = await Obsidian.start();
try {
	const loads = await o.eval(`(async () => {
		const code = await app.vault.adapter.read('.obsidian/plugins/dots/main.js');
		const asked = [];
		const module = { exports: {} };
		const allowed = (id) => {
			asked.push(id);
			if (id !== 'obsidian' && !id.startsWith('@codemirror/')) throw new Error('No ' + id + ' on a phone');
			return app.plugins.plugins.dots.constructor && window.__modules?.[id] || new Proxy(function () {}, { get: () => class {} });
		};
		new Function('require', 'module', 'exports', code)(allowed, module, module.exports);
		return asked;
	})()`);
	check('loads with only what a phone has', loads.length > 0, loads);

	await o.phone(true);
	check('runs as a phone', await o.eval(`document.body.hasClass('is-phone') && !!app.plugins.plugins.dots`));
	await o.open('Reading/Later/The long read.md');
	check('an article opens in reading mode', await o.until(`${mode} === 'preview'`));
	await sleep(1500);

	const box = (selector) => o.eval(`(() => { const box = document.querySelector('${selector}')?.getBoundingClientRect(); return box && { top: box.top, bottom: box.bottom, left: box.left, right: box.right }; })()`);
	const selection = `(() => { const box = getSelection().getRangeAt(0).getBoundingClientRect(); return { top: box.top, bottom: box.bottom }; })()`;
	const buttons = async () => {
		if (!(await o.until(`!!document.querySelector('.dots-selection-bar')`))) throw new Error('No buttons');
		await sleep(300);
	};
	await o.select('margins', 'margins', 3);
	await buttons();
	let bar = await box('.dots-selection-bar');
	let selected = await o.eval(selection);
	check('the buttons are below the selection, inside the screen', bar.top - selected.bottom >= 20 && bar.left >= 0 && bar.right <= 390, [bar, selected]);
	await o.shot('phone-buttons');
	await o.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ x: bar.left + 40, y: (bar.top + bar.bottom) / 2 }] });
	check('touching a button keeps the selection', (await o.eval(`getSelection().toString()`)) === 'margins');
	await o.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
	await sleep(1000);
	check('a tap highlights, once', exists(FILE) && read(FILE).match(/^> /gm).length === 1, exists(FILE) && read(FILE));
	await o.select('Paragraph 9 goes', 'Paragraph 12 goes on');
	await buttons();
	await o.select('Paragraph 9 goes', 'Paragraph 30 goes on').catch(() => o.eval(`(() => { const range = getSelection().getRangeAt(0); range.setStart(range.startContainer, 0); })()`));
	await sleep(600);
	bar = await box('.dots-selection-bar');
	check('for a long selection they stay on screen', !!bar && bar.bottom < 800, bar);
	await o.shot('phone-long-selection');
	await o.eval(`getSelection().removeAllRanges()`);
	await sleep(500);
	check('they go away with the selection', !(await box('.dots-selection-bar')));

	await o.select('readers', 'readers', 4);
	await buttons();
	await o.pressOn('.dots-selection-bar button:nth-child(2)', true);
	await o.until(`!!document.querySelector('.dots-form textarea')`);
	await sleep(500);
	await o.shot('phone-note');
	await o.eval(`(() => { const input = document.querySelector('.dots-form textarea'); input.value = 'On the phone.'; input.dispatchEvent(new Event('input')); })()`);
	await o.pressOn('.dots-form button.mod-cta', true);
	await sleep(1000);
	check('a note by touch', read(FILE).includes('On the phone.'));
	await o.select('margins', 'margins', 4);
	await buttons();
	await o.pressOn('.dots-selection-bar button:nth-child(3)', true);
	await sleep(800);
	check('a word by touch', read('Reading/Words.md') === 'margins\n');
	await o.eval(`document.querySelectorAll('.notice').forEach((el) => el.remove())`);
	await o.eval(`document.querySelector('.dots-highlight-icon').scrollIntoView({ block: 'center' })`);
	await sleep(800);
	await o.shot('phone-article');
	await o.pressOn('.dots-highlight-icon', true);
	check('the icon opens the highlights', await o.until(`${active} === ${JSON.stringify(FILE)}`));
	await sleep(1000);
	await o.shot('phone-highlights');
	await o.pressOn('.workspace-leaf.mod-active .dots-show-in-article', true);
	check('and back to the article', await o.until(`${active}?.startsWith('Reading/Later/')`));
	await sleep(1000);
	await o.open('Reading/Reading.base');
	await sleep(1500);
	await o.shot('phone-base');
	await o.open('Reading/Later/Short.md');
	await sleep(500);
	await o.command('read-now');
	await o.until(`${active} === 'Reading/Inbox/Short.md'`);
	await o.command('archive-article');
	await sleep(1000);
	check('the commands work', list('Reading/Archive').join() === 'Short.md' && (await o.eval(active)) !== 'Reading/Archive/Short.md', list('Reading/Archive'));
	await o.eval(`app.plugins.plugins.dots.reading.saveLink('Shared title https://example.com/')`);
	await sleep(4000);
	check('a link without text waits for the Mac', read('Reading/Links.md') === '- [ ] https://example.com/ waiting for the Mac\n', read('Reading/Links.md'));
	const menu = await o.eval(`(() => {
		const items = [];
		const item = new Proxy({}, { get: (_, name) => (value) => { if (name === 'setTitle') items.push(value); return item; } });
		app.workspace.trigger('receive-text-menu', { addItem: (fill) => fill(item) }, 'A title https://example.com/shared');
		app.workspace.trigger('receive-text-menu', { addItem: (fill) => fill(item) }, 'only text');
		app.workspace.trigger('url-menu', { addItem: (fill) => fill(item) }, 'https://example.com/shared');
		return items;
	})()`);
	check('Read later is in the menus of a shared text and of a link', menu.filter((title) => title === 'Read later').length === 2, menu);
	check('no errors in the console', o.errors.length === 0, o.errors);

	// How long the work takes that happens while you read.
	const times = await o.eval(`(async () => {
		const reading = app.plugins.plugins.dots.reading;
		await app.workspace.getLeaf().openFile(app.vault.getFileByPath('Reading/Later/The long read.md'));
		await sleep(1500);
		const start = performance.now();
		reading.view.painted = new WeakMap();
		await reading.view.paintAll();
		const paint = performance.now() - start;
		const from = performance.now();
		reading.view.notePositions();
		return { paint, position: performance.now() - from };
	})()`);
	console.log(`     coloring all of it: ${times.paint.toFixed(1)} ms, reading the position: ${times.position.toFixed(1)} ms`);
} catch (error) {
	failed++;
	console.log('FAIL', error);
	await o.shot('failed').catch(() => undefined);
} finally {
	await o.stop();
}
console.log(failed ? `\n${failed} failed` : '\nAll good.');
process.exit(failed ? 1 : 0);
