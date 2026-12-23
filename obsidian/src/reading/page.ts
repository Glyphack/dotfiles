/** Makes a note of a web page, the same as Web Clipper does with the Read later template. */
import Defuddle from 'defuddle/full';
import template from '../../clipper/read-later-clipper.json';
import { todayStamp } from '../dates';
import { cleanUrl, domainOf, parseUrl } from './links';
import { pageText } from './safe';

/** A page with less text than this did not give its article. */
const MIN_WORDS = 50;
/** The app stands still while a page is read. An article is much smaller than this. */
const MAX_HTML = 2_000_000;

export interface Page {
	url: string;
	title: string;
	author: string;
	published: string;
	site: string;
	image: string;
	content: string;
}

/** What each value in the template stands for. A test checks that none is missing. */
const VALUES: Record<string, (page: Page) => string | string[]> = {
	'{{date}}': () => todayStamp(new Date()),
	'{{title}}': (page) => page.title,
	'{{url}}': (page) => page.url,
	'{{author|split:", "|wikilink|join}}': (page) =>
		page.author
			.split(', ')
			.map((name) => name.trim())
			.filter((name) => name !== '')
			.map((name) => `[[${name}]]`),
	'{{published}}': (page) => dateStamp(page.published),
	'{{site}}': (page) => page.site,
	'{{url|split:"/"|slice:2,3|replace:"/^www\\./":""}}': (page) => domainOf(page.url),
	'{{image}}': (page) => page.image,
	'': () => '',
};

/**
 * Takes the article out of a page, or null when there is almost no text. The
 * HTML comes from anywhere, so it is only parsed: a document of DOMParser runs
 * no scripts and loads nothing. It must never be put into the app itself.
 */
export function readPage(html: string, address: string): Page | null {
	if (html.length > MAX_HTML) {
		return null;
	}
	const doc = new DOMParser().parseFromString(html, 'text/html');
	const url = pageUrl(doc, address);
	hideTweetNames(doc, address);
	// parse() and not parseAsync(), which would ask other servers for the text.
	const defuddle = new Defuddle(doc, { url, markdown: true });
	keepCoverImage(defuddle);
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
		image: parseUrl(result.image) ? showTweetNames(result.image) : '',
		content: pageText(showTweetNames(result.content)).trim(),
	};
}

/** The part of Defuddle that takes the picture of the `image` property out of the text. */
interface Inside {
	defuddle: { _removeCoverImage(body: Element, image: string): string | undefined };
}

/**
 * Defuddle does that to any picture without a caption, also to a diagram halfway
 * the text, and has no option for it. So it does it to a copy, which still tells
 * the address of the largest size. With the same picture twice, one is enough.
 */
function keepCoverImage(reader: Defuddle): void {
	const { defuddle } = reader as unknown as Inside;
	const remove = defuddle._removeCoverImage.bind(defuddle);
	defuddle._removeCoverImage = (body, image) => {
		const copy = body.cloneNode(true) as Element;
		const largest = remove(copy, image);
		return remove(copy, image) ? remove(body, image) : largest;
	};
}

/**
 * Defuddle takes a picture with "x.com" anywhere in its address for a tweet and
 * drops it, all of slatestarcodex.com for one. So these get another name while
 * it works.
 */
function hideTweetNames(doc: Document, address: string): void {
	const hide = (text: string) => text.replace(/(x|twitter)\.com/gi, '$1.c--om');
	for (const picture of Array.from(doc.querySelectorAll('img, picture > source'))) {
		for (const { name, value } of Array.from(picture.attributes)) {
			if (/src/i.test(name)) {
				picture.setAttribute(name, hide(value));
			}
		}
	}
	// Defuddle puts this before the short addresses in the page.
	const base = doc.querySelector('base[href]') ?? doc.head.appendChild(doc.createElement('base'));
	const href = base.getAttribute('href') ?? '';
	base.setAttribute('href', hide(URL.canParse(href, address) ? new URL(href, address).href : address));
}

function showTweetNames(text: string): string {
	return text.replaceAll('.c--om', '.com');
}

/** The HTML of a download, in the character set that its header or the page names. */
export function decode(body: ArrayBuffer, type: string): string {
	const start = new TextDecoder('latin1').decode(body.slice(0, 2048));
	const charset = /charset=["']?([\w-]+)/i;
	const name = (charset.exec(type) ?? charset.exec(start))?.[1] ?? 'utf-8';
	try {
		return new TextDecoder(name).decode(body);
	} catch {
		return new TextDecoder().decode(body);
	}
}

/** Links in newsletters and posts go through another site. The page knows its own address. */
function pageUrl(doc: Document, address: string): string {
	const canonical = doc.querySelector('link[rel="canonical"]')?.getAttribute('href') ?? '';
	const own = parseUrl(canonical);
	const isElsewhere = own && own.pathname !== '/' && domainOf(canonical) !== domainOf(address);
	return cleanUrl(isElsewhere ? canonical : address);
}

export function noteOf(page: Page): string {
	const lines = template.properties.map(({ name, value, type }) => {
		const filled = VALUES[value]?.(page);
		if (filled === undefined) {
			throw new Error(`Property ${name} of the Read later template is not known.`);
		}
		if (Array.isArray(filled)) {
			return [`${name}:`, ...filled.map((item) => `  - ${JSON.stringify(item)}`)].join('\n');
		}
		const isPlain = type === 'date' || filled === '';
		return `${name}: ${isPlain ? filled : JSON.stringify(filled)}`.trimEnd();
	});
	return `---\n${lines.join('\n')}\n---\n${page.content}\n`;
}

/** A file name is at most 255 bytes, and "-highlights.md" can come behind it. */
const MAX_NAME_BYTES = 200;

/** The file name Web Clipper would give the note. */
export function fileNameOf(title: string): string {
	const name = title
		.replace(/[#|^[\]<>:"/\\?*\p{Cc}]/gu, '')
		.replace(/^\.+/, '')
		.trim();
	const letters = Array.from(name).slice(0, MAX_NAME_BYTES);
	while (new TextEncoder().encode(letters.join('')).length > MAX_NAME_BYTES) {
		letters.pop();
	}
	return letters.join('').trim() || 'Untitled';
}

/** Empty when it is not a date: this goes into the properties without quotes. */
function dateStamp(published: string): string {
	const text = published.split(',')[0]?.trim() ?? '';
	const day = /^\d{4}-\d{2}-\d{2}$/.exec(text)?.[0];
	const date = new Date(text);
	return day ?? (Number.isNaN(date.getTime()) ? '' : todayStamp(date));
}
