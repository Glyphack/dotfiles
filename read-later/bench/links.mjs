// Phase 4 in the real app: links from every side, real pages, and pages that are up to no good.
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { Obsidian, VAULT, exists, freshVault, list, openUrl, read, sleep, write } from './lib.mjs';
import { SHORT } from './articles.mjs';

let failed = 0;
const check = (what, ok, detail = '') => {
	if (!ok) failed++;
	console.log(`${ok ? 'ok  ' : 'FAIL'} ${what}${ok ? '' : ` ${JSON.stringify(detail)}`}`);
};

const text = '<p>Every reader leaves something behind in the margin, even if it is only a line.</p>'.repeat(12);
const html = (body, head = '') => `<!doctype html><html><head><title>${body.match(/<h1>(.*?)<\/h1>/)?.[1] ?? 'Page'}</title>${head}</head><body>${body}</body></html>`;
const hits = [];
const pages = {
	'/plain': () => html(`<article><h1>Plain page</h1>${text}</article>`),
	'/js': () => html(`<div id="root">Turn on JavaScript.</div><script>setTimeout(() => { document.title = 'Page of scripts'; root.innerHTML = ${JSON.stringify(`<article><h1>Page of scripts</h1>${text}</article>`)}; }, 1500)</script>`),
	'/empty': () => html('<p>Nothing here.</p>'),
	'/latin': () => Buffer.from(html(`<article><h1>Café crème</h1>${text}</article>`, '<meta charset="iso-8859-1">'), 'latin1'),
	'/redirect': (response) => void response.writeHead(302, { location: '/plain?utm_source=mail' }).end(),
	'/evil': () => html(`<article><h1>Evil page</h1>${text}<img src=x onerror="top.hacked=1;try{window.require('fs')}catch{}"></article>
		<script>
			window.hacked = 1;
			try { top.hacked = 1; } catch {}
			window.open('https://example.com/popup');
			location.href = 'obsidian://dots-read-later?url=https://example.com/from-evil';
		</script>`),
	// The text only comes with scripts, so this one runs in the hidden page.
	'/evil-js': () => html(`<div id="root"></div><script>
		const found = [typeof require, typeof process, typeof module, typeof app].join();
		window.open('https://example.com/popup');
		navigator.mediaDevices?.getUserMedia({ audio: true }).then(() => fetch('/hit-camera'), (error) => fetch('/hit-refused-' + error.name));
		fetch('/hit-' + found);
		setTimeout(() => { root.innerHTML = ${JSON.stringify(`<article><h1>Evil scripts</h1>${text}</article>`)}; }, 500);
	</script>`),
};
const server = http.createServer((request, response) => {
	const at = request.url.split('?')[0];
	hits.push(at);
	if (at === '/slow') return;
	const page = pages[at];
	const body = page?.(response);
	if (body !== undefined) response.writeHead(200, { 'content-type': 'text/html' }).end(body);
	else if (!page) response.writeHead(at.startsWith('/hit') ? 200 : 404, { 'content-type': 'text/html' }).end('Not found');
});
await new Promise((done) => server.listen(8765, '127.0.0.1', done));
const LOCAL = 'http://127.0.0.1:8765';

const real = fs
	.readFileSync(path.join(process.env.DOTS ?? path.join(import.meta.dirname, '../../obsidian'), 'test/pages.txt'), 'utf8')
	.split('\n')
	.filter((line) => line.startsWith('http'));
const more = [
	'https://www.youtube.com/watch?v=aircAruvnKk&si=abc',
	'https://youtu.be/zjkBMFhNj_g?si=xyz',
	'https://www.gnu.org/philosophy/free-sw.en.html',
	'https://this-domain-does-not-exist-12345.com/article',
	'https://arxiv.org/pdf/1706.03762',
	'https://x.com/jack/status/20',
];

freshVault();
write('Note.md', 'A normal note with [a link](https://example.com/x).\n');
write('Reading/Archive/Known.md', SHORT(`${LOCAL}/known`, 'Known'));
const o = await Obsidian.start();
const links = () => (exists('Reading/Links.md') ? read('Reading/Links.md') : '');
const settled = async (ms = 240000) => {
	await sleep(500);
	return o.until(`!app.plugins.plugins.dots.reading.isFetching`, ms);
};
const later = (name) => read(`Reading/Later/${name}.md`);
try {
	await openUrl(`obsidian://dots-read-later?vault=${path.basename(VAULT)}&background=1&url=${encodeURIComponent(`${LOCAL}/plain?a=1&utm_source=x&b=é`)}`);
	check('the address that the Raycast script opens saves the article', await o.until(`!!app.vault.getFileByPath('Reading/Later/Plain page.md')`), [links(), list('Reading/Later')]);
	await settled();
	check('with a clean source', later('Plain page').includes(`source: "${LOCAL}/plain?a=1&b=é"`), later('Plain page').slice(0, 300));
	check('and the link is gone from the list', links() === '', links());

	await o.eval(`app.plugins.plugins.dots.reading.saveLink('${LOCAL}/js')`);
	await settled();
	check('a page that needs JavaScript', later('Page of scripts').includes('Every reader leaves'), links());
	check('the hidden page is gone', (await o.eval(`document.querySelectorAll('webview').length`)) === 0);

	await o.eval(`app.plugins.plugins.dots.reading.saveLink('${LOCAL}/latin')`);
	await settled();
	check('a page in an old character set', list('Reading/Later').includes('Café crème.md'), list('Reading/Later'));

	await o.eval(`app.plugins.plugins.dots.reading.saveLink('${LOCAL}/known?fbclid=1')`);
	await settled();
	check('a link to an archived article brings it back, without a download', list('Reading/Later').includes('Known.md') && !hits.includes('/known'), list('Reading/Later'));

	const before = list('Reading/Later').length;
	await o.eval(`app.plugins.plugins.dots.reading.saveLink('${LOCAL}/evil')`);
	await settled();
	await o.eval(`app.plugins.plugins.dots.reading.saveLink('${LOCAL}/evil-js')`);
	await settled();
	check('pages with bad scripts are only text', list('Reading/Later').length === before + 2 && !(await o.eval(`'hacked' in window`)) && !links().includes('from-evil'), [list('Reading/Later'), links()]);
	check('scripts in the hidden page find no Node and no app, and get no microphone', hits.includes('/hit-undefined,undefined,undefined,undefined') && !hits.includes('/hit-camera'), hits.filter((hit) => hit.startsWith('/hit')));
	await openUrl(`obsidian://dots-read-later?vault=${path.basename(VAULT)}&url=${encodeURIComponent('javascript:alert(1)')}`);
	await sleep(1500);
	check('only web addresses are saved', links() === '', links());

	// Typed by hand and by the share sheet, and added while it is busy.
	write('Reading/Links.md', `# To read\n\nA shared title ${LOCAL}/empty\n${LOCAL}/slow\n- [x] ${LOCAL}/done\nno link here\n`);
	await o.until(`app.plugins.plugins.dots.reading.isFetching`, 15000);
	await sleep(3000);
	fs.appendFileSync(path.join(VAULT, 'Reading/Links.md'), `- [ ] ${LOCAL}/redirect\n`);
	const [one, two] = await o.eval(`(async () => {
		const { reading } = app.plugins.plugins.dots;
		let running = 0, most = 0;
		const original = reading.fetchArticle;
		reading.fetchArticle = async function (...args) { most = Math.max(most, ++running); try { return await original.call(this, ...args); } finally { running--; } };
		void reading.fetchLinks(); void reading.fetchLinks();
		await new Promise((done) => { const wait = setInterval(() => { if (!reading.isFetching) { clearInterval(wait); done(); } }, 200); });
		delete reading.fetchArticle;
		return [most, reading.isFetching];
	})()`);
	check('never two at once', one <= 1 && two === false, [one, two]);
	check('what fails stays, marked, and the rest of the list is untouched',
		links() === `# To read\n\nA shared title ${LOCAL}/empty clip by hand\n${LOCAL}/slow clip by hand\n- [x] ${LOCAL}/done\nno link here\n`, links());
	check('a link added meanwhile is fetched', hits.includes('/redirect'));
	const seen = hits.length;
	await o.eval(`app.plugins.plugins.dots.reading.fetchLinks()`);
	check('a failed link is not tried again', hits.length === seen);
	check('one note for each page', new Set(list('Reading/Later')).size === list('Reading/Later').length);

	const all = [...real, ...more];
	const had = list('Reading/Later').length;
	write('Reading/Links.md', all.map((url) => `- [ ] ${url}\n`).join(''));
	const start = Date.now();
	await o.until(`app.plugins.plugins.dots.reading.isFetching`, 15000);
	await settled(600000);
	const left = links().trim().split('\n').filter(Boolean);
	const saved = list('Reading/Later').length - had;
	console.log(`     ${saved} of ${all.length} real links are articles, after ${Math.round((Date.now() - start) / 1000)} s. Left:\n${left.map((line) => `       ${line}`).join('\n')}`);
	check('each is an article or still in the list', saved + left.length === all.length, [saved, left.length]);
	check('and each that is left says so', left.every((line) => line.endsWith('clip by hand')));
	const videos = list('Reading/Later').map((name) => read(`Reading/Later/${name}`)).filter((note) => /^domain: "(youtube.com|youtu.be)"/m.test(note));
	check('a video is a note with the video in it', videos.length === 2 && videos.every((note) => /\n---\n!\[[^\]]+\]\(https:\/\/[^)]*\)\n$/.test(note)), videos);
	console.log(videos[0]?.replace(/^/gm, '     | '));
	const video = await o.eval(`app.vault.getMarkdownFiles().find((file) => file.path.startsWith('Reading/Later/') && app.metadataCache.getFileCache(file)?.frontmatter?.site === 'YouTube').path`);
	await o.open(video);
	await sleep(4000);
	await o.shot('video');
	await o.open('Reading/Later/Marginalia.md');
	await sleep(3000);
	await o.shot('fetched');
	await o.open('Reading/Reading.base');
	await sleep(4000);
	await o.shot('base-full');
	const errors = o.errors.filter((error) => !/net::|Failed to load resource/.test(error));
	check('no errors in the console', errors.length === 0, errors);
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
