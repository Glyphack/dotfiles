/** Downloads a link and takes the article out of it. */
import { Platform, requestUrl } from 'obsidian';
import { cleanUrl, isYouTube, parseUrl } from './links';
import type { Page } from './page';

const TIMEOUT_MS = 30000;
const POLL_MS = 1000;
/** Not the user's own browser session: no logins, and nothing is kept. */
const PARTITION = 'dots-read-later';
const HIDDEN_CLASS = 'dots-hidden-page';

interface Webview extends HTMLElement {
	src: string;
	partition: string;
	getURL(): string;
	setAudioMuted(muted: boolean): void;
	executeJavaScript(code: string): Promise<unknown>;
}

/** The article behind a link, or null when it has to be clipped by hand. */
export async function fetchPage(url: string): Promise<Page | null> {
	if (isYouTube(url)) {
		return attempt(url, () => videoPage(url));
	}
	const { decode, readPage } = await import('./page');
	const page = await attempt(url, async () => {
		const response = await withTimeout(requestUrl({ url, throw: false }));
		const type = contentType(response.headers);
		return response.status < 400 && /html/i.test(type)
			? readPage(decode(response.arrayBuffer, type), url)
			: null;
	});
	if (page || !Platform.isDesktop) {
		return page;
	}
	// Some pages only have text after their scripts ran.
	return attempt(url, () =>
		inHiddenPage(url, (html, address) => readPage(html, address)),
	);
}

async function attempt(url: string, run: () => Promise<Page | null>): Promise<Page | null> {
	try {
		return await run();
	} catch (error) {
		console.warn(`Read later: ${url}`, error);
		return null;
	}
}

function contentType(headers: Record<string, string>): string {
	const header = Object.entries(headers).find(([name]) => name.toLowerCase() === 'content-type');
	return header?.[1] ?? 'text/html';
}

/** A video is saved with the video in it. Its page is not an article. */
async function videoPage(url: string): Promise<Page | null> {
	const response = await withTimeout(
		requestUrl({
			url: `https://www.youtube.com/oembed?format=json&url=${encodeURIComponent(url)}`,
			throw: false,
		}),
	);
	if (response.status !== 200) {
		return null;
	}
	const video = response.json as {
		title: string;
		author_name?: string;
		thumbnail_url?: string;
	};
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
async function inHiddenPage(
	url: string,
	read: (html: string, address: string) => Page | null,
): Promise<Page | null> {
	const { ipcRenderer } = require('electron') as {
		ipcRenderer: { send(channel: string, ...args: unknown[]): void };
	};
	// The session the app makes for its own web viewer: every permission is refused.
	ipcRenderer.send('create-browser-session', PARTITION, null);
	const webview = createEl('webview' as keyof HTMLElementTagNameMap) as HTMLElement as Webview;
	webview.addClass(HIDDEN_CLASS);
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
			const html = String(
				await withTimeout(webview.executeJavaScript('document.documentElement.outerHTML')),
			);
			const now = parseUrl(webview.getURL()) && read(html, webview.getURL());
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

export function withTimeout<T>(promise: Promise<T>): Promise<T> {
	return Promise.race([
		promise,
		sleep(TIMEOUT_MS).then((): never => {
			throw new Error('There is no answer.');
		}),
	]);
}
