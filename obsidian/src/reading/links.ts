/** Web addresses, and the two lists of lines: Links.md and Words.md. */
import { collapse } from './passage';

const TRACKING =
	/^(?:utm_.*|_?hsenc|_?hsmi|hsctatracking|__hs[a-z]*|mc_[ce]id|fbclid|gclid|gclsrc|dclid|gbraid|wbraid|msclkid|yclid|twclid|ttclid|li_fat_id|igshid|igsh|_gl|_ga|mkt_tok|oly_(?:anon|enc)_id|vero_(?:id|conv)|wickedid|srsltid|_openstat|cmpid|ref_src|ref_url|s_kwcid|__readwiseLocation)$/i;
/** The `si` of a shared video. On other sites it can mean something. */
const YOUTUBE_TRACKING = /^(?:si|pp|feature)$/i;
const YOUTUBE = /^(?:(?:www|m|music)\.)?(?:youtube\.com|youtu\.be)$/i;

const URL_IN_TEXT = /https?:\/\/[^\s<>"]+/gi;
/** Behind a link that only the Mac can still try. */
export const FOR_MAC = 'waiting for the Mac';
/** Behind a link that nobody tries again. */
export const BY_HAND = 'clip by hand';

/** The address without tracking. This is the ID of an article. */
export function cleanUrl(address: string): string {
	const url = address.trim().replace(/#?:~:text=.*$/, '');
	const parsed = parseUrl(url);
	const queryStart = url.indexOf('?');
	if (!parsed || !parsed.search || queryStart === -1) {
		return url;
	}
	const hashStart = url.indexOf('#', queryStart);
	const queryEnd = hashStart === -1 ? url.length : hashStart;
	const params = url.slice(queryStart + 1, queryEnd).split('&');
	const kept = params.filter((param) => {
		const name = param.split('=', 1)[0] ?? '';
		return !TRACKING.test(name) && !(isYouTube(url) && YOUTUBE_TRACKING.test(name));
	});
	// Left as it was when there is no tracking, so nothing is written for nothing.
	if (kept.length === params.length) {
		return url;
	}
	const query = kept.length > 0 ? `?${kept.join('&')}` : '';
	return url.slice(0, queryStart) + query + url.slice(queryEnd);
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
	return (text.match(URL_IN_TEXT) ?? []).map(withoutPunctuation).filter((url) => parseUrl(url));
}

/** The dot or bracket after a link in a sentence is not part of it. */
function withoutPunctuation(url: string): string {
	let end = url.replace(/[.,;:!?'*\]]+$/, '');
	while (end.endsWith(')') && count(end, ')') > count(end, '(')) {
		end = end.slice(0, -1).replace(/[.,;:!?'*\]]+$/, '');
	}
	return end;
}

function count(text: string, char: string): number {
	return text.split(char).length - 1;
}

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

/** Removes a link, with its line when nothing else is to fetch there. */
export function removeLink(list: string, url: string): string {
	return changeLine(list, url, (line) =>
		urlsIn(line).length > 1 ? line.replace(url, '').replace(/ {2,}/g, ' ') : null,
	);
}

/** Writes behind a link why it is still there. */
export function markLink(list: string, url: string, mark: string): string {
	return changeLine(list, url, (line) => {
		// The other links on the line still have their chance.
		if (urlsIn(line).length > 1) {
			return `${line.replace(url, '').replace(/ {2,}/g, ' ')}\n- [ ] ${url} ${mark}`;
		}
		const text = line.trimEnd();
		const bare = text.endsWith(FOR_MAC) ? text.slice(0, -FOR_MAC.length).trimEnd() : text;
		return `${bare} ${mark}`;
	});
}

function changeLine(
	list: string,
	url: string,
	change: (line: string) => string | null,
): string {
	const lines = list.split('\n');
	const at = lines.findIndex((line) => urlsIn(line).includes(url));
	if (at === -1) {
		return list;
	}
	const line = change(lines[at]!);
	lines.splice(at, 1, ...(line === null ? [] : [line]));
	return lines.join('\n');
}

/** Adds a word on its own line, unless it is there already. */
export function addWord(list: string, selected: string): string {
	const word = collapse(selected).replace(/^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$/gu, '');
	const known = list.split('\n').map((line) => line.trim().toLowerCase());
	if (!word || known.includes(word.toLowerCase())) {
		return list;
	}
	return `${list}${list === '' || list.endsWith('\n') ? '' : '\n'}${word}\n`;
}
