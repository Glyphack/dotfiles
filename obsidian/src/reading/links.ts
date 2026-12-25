/**
 * Saving a link: it goes on the list in Links.md, its page is downloaded,
 * Defuddle takes the article out of it, and that becomes a note in Later.
 */
import { App, Notice, Platform, debounce, requestUrl } from 'obsidian';
import { todayStamp } from '../dates';
import { editFile, freePath } from '../vault';
import type { Reading } from './index';

export const LINKS = 'Reading/Links.md';
/** Behind a link that only the Mac can still try. */
export const FOR_MAC = 'waiting for the Mac';
/** Behind a link that nobody tries again. */
export const BY_HAND = 'clip by hand';

/** You may still be typing in Links.md. */
const FETCH_DELAY_MS = 5000;
const TIMEOUT_MS = 30000;
const POLL_MS = 1000;
/** Not the user's own browser session: no logins, and nothing is kept. */
const PARTITION = 'dots-read-later';
/** A page with less text than this did not give its article. */
const MIN_WORDS = 50;
/** The app stands still while a page is read. An article is much smaller than this. */
const MAX_HTML = 2_000_000;
/** A file name is at most 255 bytes, and "-highlights.md" can come behind it. */
const MAX_NAME_BYTES = 200;

export interface Page {
	url: string;
	title: string;
	author: string;
	published: string;
	site: string;
	image: string;
	content: string;
}

interface Webview extends HTMLElement {
	src: string;
	partition: string;
	getURL(): string;
	setAudioMuted(muted: boolean): void;
	executeJavaScript(code: string): Promise<unknown>;
}

export class Links {
	private readonly app: App;
	private isFetching = false;
	readonly fetchSoon = debounce(() => this.fetch(), FETCH_DELAY_MS, true);

	constructor(private readonly reading: Reading) {
		this.app = reading.app;
	}

	/** Puts the web address in a text on the list and starts to fetch it, unless it is saved. */
	async save(text: string): Promise<void> {
		const url = urlsIn(text)[0];
		if (!url) {
			throw new Error('There is no web address in it.');
		}
		if (!(await this.reading.isSaved(cleanUrl(url)))) {
			await this.edit((list) => addLink(list, url));
			this.fetch();
		}
		new Notice('Link saved.');
	}

	/** Makes articles of the links in Links.md. */
	fetch(): void {
		if (!this.isFetching) {
			this.isFetching = true;
			const work = this.fetchAll().finally(() => (this.isFetching = false));
			this.reading.try('fetch the links', work);
		}
	}

	private async fetchAll(): Promise<void> {
		const { adapter } = this.app.vault;
		const tried = new Set<string>();
		while (navigator.onLine) {
			// Read again each time: links can be added meanwhile.
			const list = (await adapter.exists(LINKS)) ? await adapter.read(LINKS) : '';
			const url = openLinks(list, Platform.isDesktop).find((link) => !tried.has(link));
			if (url === undefined) {
				return;
			}
			tried.add(url);
			if ((await this.reading.isSaved(cleanUrl(url))) || (await this.saveArticle(url))) {
				await this.edit((text) => removeLink(text, url));
			}
		}
	}

	private edit(change: (list: string) => string): Promise<void> {
		return this.reading.inOrder(() => editFile(this.app, LINKS, change));
	}

	/** False when there is no article in the page: then the link stays, marked. */
	private async saveArticle(link: string): Promise<boolean> {
		const page = await this.fetchPage(link).catch((error: unknown) => {
			console.warn(`Read later: ${link}`, error);
			return null;
		});
		if (page && !(await this.reading.isSaved(page.url))) {
			const path = await freePath(this.app, 'Reading/Later', fileNameOf(page.title));
			await this.app.vault.create(path, noteOf(page));
			new Notice(`Saved for later: ${page.title}`);
		}
		return page !== null;
	}

	private async fetchPage(url: string): Promise<Page | null> {
		const isVideo = isYouTube(url);
		const response = await withTimeout(
			requestUrl({
				url: isVideo
					? `https://www.youtube.com/oembed?format=json&url=${encodeURIComponent(url)}`
					: url,
				throw: false,
			}),
		).catch(() => null);
		// The app stands still while it reads a page. When it gets stuck, that happens once.
		await this.edit((list) => markLink(list, url, Platform.isDesktop ? BY_HAND : FOR_MAC));
		const isFound = response !== null && response.status < 400;
		if (isVideo) {
			return isFound ? videoPage(url, response.json as Video) : null;
		}
		const type = response?.headers['content-type'] ?? response?.headers['Content-Type'] ?? 'text/html';
		const page =
			isFound && /html/i.test(type)
				? await readPage(decode(response.arrayBuffer, type), url)
				: null;
		// Some pages only have text after their scripts ran.
		return page ?? (Platform.isDesktop ? readInHiddenPage(url) : null);
	}
}

interface Video {
	title: string;
	author_name?: string;
	thumbnail_url?: string;
}

/** A video is saved with the video in it. Its page is not an article. */
function videoPage(url: string, video: Video): Page {
	return {
		url: cleanUrl(url),
		title: video.title,
		author: video.author_name ?? '',
		published: '',
		site: 'YouTube',
		image: video.thumbnail_url ?? '',
		content: `![${video.title.replace(/[[\]\\]/g, '')}](${cleanUrl(url)})`,
	};
}

/**
 * Opens the page in a webview outside the screen, which is a process of its own
 * without access to the app, and reads it until there is an article in it.
 */
async function readInHiddenPage(url: string): Promise<Page | null> {
	const { ipcRenderer } = require('electron') as {
		ipcRenderer: { send(channel: string, ...args: unknown[]): void };
	};
	// The session the app makes for its own web viewer: every permission is refused.
	ipcRenderer.send('create-browser-session', PARTITION, null);
	const webview = createEl('webview' as keyof HTMLElementTagNameMap) as HTMLElement as Webview;
	webview.addClass('dots-hidden-page');
	webview.partition = PARTITION;
	webview.src = url;
	const ready = new Promise((resolve) =>
		webview.addEventListener('dom-ready', resolve, { once: true }),
	);
	document.body.appendChild(webview);
	try {
		await withTimeout(ready);
		webview.setAudioMuted(true);
		const deadline = Date.now() + TIMEOUT_MS;
		let page: Page | null = null;
		while (Date.now() < deadline) {
			await sleep(POLL_MS);
			const html = await withTimeout(
				webview.executeJavaScript('document.documentElement.outerHTML'),
			);
			const now = await readPage(String(html), webview.getURL());
			// Until the text no longer grows, or only half of it is saved.
			if (now && now.content === page?.content) {
				break;
			}
			page = now;
		}
		return page;
	} finally {
		webview.remove();
	}
}

function withTimeout<T>(promise: Promise<T>): Promise<T> {
	return Promise.race([
		promise,
		sleep(TIMEOUT_MS).then((): never => {
			throw new Error('There is no answer.');
		}),
	]);
}

/** The HTML of a download, in the character set that its header or the page names. */
function decode(body: ArrayBuffer, type: string): string {
	const start = new TextDecoder('latin1').decode(body.slice(0, 2048));
	const charset = /charset=["']?([\w-]+)/i.exec(type + start)?.[1];
	return new TextDecoder(charset).decode(body);
}

/**
 * Takes the article out of a page, or null when there is almost no text. The
 * HTML comes from anywhere, so it is only parsed: a document of DOMParser runs
 * no scripts and loads nothing. It must never be put into the app itself.
 */
export async function readPage(html: string, address: string): Promise<Page | null> {
	if (html.length > MAX_HTML) {
		return null;
	}
	const doc = new DOMParser().parseFromString(html, 'text/html');
	// Links in newsletters and posts go through another site. The page knows its own address.
	const own = doc.querySelector('link[rel="canonical"]')?.getAttribute('href') ?? '';
	const isElsewhere = (parseUrl(own)?.pathname ?? '/') !== '/' && domainOf(own) !== domainOf(address);
	const url = cleanUrl(isElsewhere ? own : address);

	// Only when it is needed: it is large.
	const { default: Defuddle } = await import('defuddle/full');
	const defuddle = new Defuddle(doc, { url, markdown: true });
	// Defuddle has no option to leave the picture of the `image` property in the text.
	const { defuddle: inside } = defuddle as unknown as { defuddle: object };
	Object.assign(inside, { _removeCoverImage: () => undefined });
	// Not parseAsync(), which would ask other servers for the text.
	const result = defuddle.parse();
	if (result.wordCount < MIN_WORDS) {
		return null;
	}
	return {
		url,
		title: result.title.trim() || domainOf(url),
		author: result.author.trim(),
		published: result.published,
		site: result.site.trim(),
		image: result.image,
		content: result.content.trim(),
	};
}

/** The note of a page, with the properties that Web Clipper gives it. */
export function noteOf(page: Page): string {
	const text = (value: string) => (value ? ` ${JSON.stringify(value)}` : '');
	const published = new Date(page.published);
	const authors = page.author
		.split(', ')
		.map((name) => name.trim())
		.filter((name) => name !== '')
		.map((name) => `\n  - ${JSON.stringify(`[[${name}]]`)}`);
	return `---
created: ${todayStamp(new Date())}
title:${text(page.title)}
source:${text(page.url)}
author:${authors.join('')}
published:${Number.isNaN(published.getTime()) ? '' : ` ${todayStamp(published)}`}
site:${text(page.site)}
domain:${text(domainOf(page.url))}
image:${text(page.image)}
tags:
---
${page.content}
`;
}

/** The file name Web Clipper would give the note. */
export function fileNameOf(title: string): string {
	let name = title
		.replace(/[#|^[\]<>:"/\\?*\p{Cc}]/gu, '')
		.replace(/^\.+/, '')
		.trim();
	while (new TextEncoder().encode(name).length > MAX_NAME_BYTES) {
		name = name.slice(0, -1);
	}
	return name.trim() || 'Untitled';
}

/** The text of a note without Dataview: its queries and scripts become plain code blocks. */
export function withoutDataview(text: string): string {
	return text.replace(/((?:```|~~~)[^\S\n]*)dataview(?:js)?(?![\w/+#`-])/gi, '$1');
}

// Web addresses

const TRACKING =
	/^(?:utm_.*|_?hsenc|_?hsmi|hsctatracking|__hs[a-z]*|mc_[ce]id|fbclid|gclid|gclsrc|dclid|gbraid|wbraid|msclkid|yclid|twclid|ttclid|li_fat_id|igshid|igsh|_gl|_ga|mkt_tok|oly_(?:anon|enc)_id|vero_(?:id|conv)|wickedid|srsltid|_openstat|cmpid|ref_src|ref_url|s_kwcid|__readwiseLocation)$/i;
/** The `si` of a shared video. On other sites it can mean something. */
const YOUTUBE_TRACKING = /^(?:si|pp|feature)$/i;
const YOUTUBE = /^(?:(?:www|m|music)\.)?(?:youtube\.com|youtu\.be)$/i;

/** The address without tracking. This is the ID of an article, also for Cobble. */
export function cleanUrl(address: string): string {
	const url = address.trim().replace(/#?:~:text=.*$/, '');
	const [, page = '', query, hash = ''] = /^([^?#]*)(?:\?([^#]*))?(#.*)?$/s.exec(url) ?? [];
	if (query === undefined) {
		return url;
	}
	const kept = query.split('&').filter((param) => {
		const name = param.split('=', 1)[0] ?? '';
		return !TRACKING.test(name) && !(isYouTube(url) && YOUTUBE_TRACKING.test(name));
	});
	return page + (kept.length > 0 ? `?${kept.join('&')}` : '') + hash;
}

/** Only web addresses. Anything else in a link or a page is not to be trusted. */
export function parseUrl(address: string): URL | null {
	try {
		const url = new URL(address);
		return url.protocol === 'https:' || url.protocol === 'http:' ? url : null;
	} catch {
		return null;
	}
}

export function domainOf(address: string): string {
	return parseUrl(address)?.host.replace(/^www\./, '') ?? '';
}

export function isYouTube(address: string): boolean {
	return YOUTUBE.test(parseUrl(address)?.host ?? '');
}

/** The web addresses in a text, like the title and link that an app shares. */
export function urlsIn(text: string): string[] {
	const found = text.match(/https?:\/\/[^\s<>"]+/gi) ?? [];
	return found.map(withoutPunctuation).filter((url) => parseUrl(url));
}

/** The dot or bracket after a link in a sentence is not part of it. */
function withoutPunctuation(url: string): string {
	const end = url.replace(/[.,;:!?'*\]]+$/, '');
	const isExtra = end.endsWith(')') && end.split(')').length > end.split('(').length;
	return isExtra ? withoutPunctuation(end.slice(0, -1)) : end;
}

// The lines of Links.md

export function addLink(list: string, url: string): string {
	if (urlsIn(list).some((known) => cleanUrl(known) === cleanUrl(url))) {
		return list;
	}
	const gap = list === '' || list.endsWith('\n') ? '' : '\n';
	return `${list}${gap}- [ ] ${cleanUrl(url)}\n`;
}

/** The links to fetch. Ticked links and links to clip by hand are left alone. */
export function openLinks(list: string, isDesktop: boolean): string[] {
	return list
		.split('\n')
		.filter(
			(line) =>
				!/^\s*[-*+] \[[^ \]]\]/.test(line) &&
				!line.trimEnd().endsWith(BY_HAND) &&
				(isDesktop || !line.trimEnd().endsWith(FOR_MAC)),
		)
		.flatMap(urlsIn);
}

/** Removes a link, with its line when there is no other link on it. */
export function removeLink(list: string, url: string): string {
	return changeLine(list, url, (line, rest) => (urlsIn(rest).length > 0 ? [rest] : []));
}

/** Writes behind a link why it is still there. Another link on the line still has its chance. */
export function markLink(list: string, url: string, mark: string): string {
	return changeLine(list, url, (line, rest) =>
		urlsIn(rest).length > 0
			? [rest, `- [ ] ${url} ${mark}`]
			: [`${line.trimEnd().replace(` ${FOR_MAC}`, '')} ${mark}`],
	);
}

/** `rest` is the line without the link. */
function changeLine(
	list: string,
	url: string,
	change: (line: string, rest: string) => string[],
): string {
	const lines = list.split('\n');
	const at = lines.findIndex((line) => urlsIn(line).includes(url));
	const line = lines[at];
	if (line !== undefined) {
		lines.splice(at, 1, ...change(line, line.replace(url, '').replace(/ {2,}/g, ' ')));
	}
	return lines.join('\n');
}
