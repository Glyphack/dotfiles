// Pages that try to do something: what a link opens, what a page says it is, and a page the app gets stuck on.
import http from 'node:http';
import { SHORT } from './articles.mjs';
import { Obsidian, exists, freshVault, list, read, sleep, write } from './lib.mjs';

let failed = 0;
const check = (what, ok, detail = '') => {
	if (!ok) failed++;
	console.log(`${ok ? 'ok  ' : 'FAIL'} ${what}${ok ? '' : ` ${JSON.stringify(detail)}`}`);
};
const text = '<p>Every reader leaves something behind in the margin, even if it is only a line.</p>'.repeat(12);
const html = (title, body = '', head = '') => `<!doctype html><html><head><title>${title}</title>${head}</head><body><article><h1>${title}</h1>${text}${body}</article></body></html>`;
const PORT = 8770 + Number(process.env.SLOT ?? 0);
const SITE = `http://127.0.0.1:${PORT}`;
/** Another name, so another site. */
const OTHER = `http://localhost:${PORT}`;
const TRAPS = ['obsidian://new?file=Note&overwrite=true&content=gone', 'file:///etc/passwd', 'shortcuts://run-shortcut?name=x'];
const hits = [];
const pages = {
	'/trap': () => html('Trap', `<p>${TRAPS.map((url) => `<a href="${url}">Read the full story</a>`).join(' ')} <a href="https://example.com/">fine</a></p><p>${TRAPS[0]}</p><pre><code class="language-dataviewjs">app.hacked = 1</code></pre><p><code>$= app.hacked</code> &lt;%* app.hacked %&gt;</p>`),
	'/pose': () => html('Not the real one', '', `<link rel="canonical" href="${OTHER}/real">`),
	'/real': () => html('The real one'),
	'/lost': () => html('A lost one', '', `<link rel="canonical" href="${OTHER}/nothing">`),
	'/large': () => html('Large', '<p>Large.</p>'.repeat(1_000_000)),
	'/stuck': () => html('Stuck'),
};
const server = http.createServer((request, response) => {
	const at = request.url.split('?')[0];
	hits.push(at);
	response.writeHead(pages[at] ? 200 : 404, { 'content-type': 'text/html' }).end(pages[at]?.() ?? 'Not found');
});
await new Promise((done) => server.listen(PORT, done));

freshVault();
write('Note.md', 'Mine.\n');
let o = await Obsidian.start();
const links = () => (exists('Reading/Links.md') ? read('Reading/Links.md') : '');
const save = async (where) => {
	await o.eval(`app.plugins.plugins.dots.reading.saveLink('${SITE}${where}')`);
	await sleep(500);
	await o.until(`!app.plugins.plugins.dots.reading.isFetching`, 60000);
};
const addresses = (file) => o.open(file)
	.then(() => sleep(1500))
	.then(() => o.eval(`[...app.workspace.activeLeaf.view.contentEl.querySelectorAll('.markdown-reading-view a[href]')].map((el) => el.getAttribute('href'))`));
try {
	await save('/trap');
	const note = read('Reading/Later/Trap.md');
	check('no link in the note opens a file or another app', !/\]\(\s*<?(?!https?:)[a-z]+:/i.test(note) && note.includes('](https://example.com/)'), note);
	check('and nothing in it is for a plugin that runs code', !/dataviewjs|`\$=|<%/.test(note), note);
	const shown = await addresses('Reading/Later/Trap.md');
	check('the article shows only links to the web', shown.includes('https://example.com/') && shown.every((url) => /^https?:/.test(url)), shown);
	write('Reading/Later/Clipped.md', `${SHORT('https://example.com/clipped', 'Clipped')}\n${TRAPS.map((url) => `[full story](${url})`).join(' ')} ${TRAPS[0]} <${TRAPS[0]}> [fine](https://example.com/) [[Note]]\n`);
	await sleep(1500);
	const clipped = await addresses('Reading/Later/Clipped.md');
	check('also in a note of Web Clipper, and links to notes stay', clipped.includes('https://example.com/') && clipped.includes('Note') && clipped.every((url) => /^https?:|^Note$/.test(url)), clipped);

	await save('/pose');
	const real = list('Reading/Later').filter((name) => read(`Reading/Later/${name}`).includes('/real'));
	check('a page that poses as another one gives that other one', real.join() === 'The real one.md' && !list('Reading/Later').includes('Not the real one.md'), list('Reading/Later'));
	await save('/lost');
	check('or keeps its own address when that is not there', read('Reading/Later/A lost one.md').includes(`source: "${SITE}/lost"`));

	const start = Date.now();
	await save('/large');
	check('a page of 12 MB is left to clip by hand, at once', links().includes(`${SITE}/large clip by hand`) && Date.now() - start < 45000, [links(), Date.now() - start]);

	// The app hangs while it reads a page, and you end it.
	write('Reading/Links.md', '');
	hits.length = 0;
	// It stands still as soon as the page is parsed.
	await o.eval(`void (DOMParser.prototype.parseFromString = () => { for (;;); })`);
	write('Reading/Links.md', `- [ ] ${SITE}/stuck\n- [ ] ${SITE}/pose\n`);
	await sleep(9000);
	check('the app is stuck on a page', hits.join() === '/stuck', hits);
	hits.length = 0;
	o.process.kill('SIGKILL');
	await o.stop();
	o = await Obsidian.start();
	await sleep(3000);
	await o.until(`!app.plugins.plugins.dots.reading.isFetching`, 60000);
	check('after a restart it does not read that page again, and the others it does', links() === `- [ ] ${SITE}/stuck clip by hand\n` && !hits.includes('/stuck') && hits.includes('/pose'), [links(), hits]);
	check('the note is still there', read('Note.md') === 'Mine.\n');
} catch (error) {
	failed++;
	console.log('FAIL', error);
	await o.shot('failed').catch(() => undefined);
} finally {
	await o.stop();
	server.close();
	server.closeAllConnections();
}
console.log(failed ? `\n${failed} failed` : '\nAll good.');
process.exit(failed ? 1 : 0);
