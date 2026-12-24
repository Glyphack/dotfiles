/**
 * What a drawing is about, as one text: the link to its article, or else what
 * its title comes to. A key has no slash, so it is never the same as a link.
 */
import { cleanUrl, parseUrl } from './links';

/** From the properties `link` and `book` of the drawing. A web page has a link, a book of your own only a title. */
export function subjectOf(link: unknown, book: unknown): string | null {
	if (typeof link === 'string' && parseUrl(link)) {
		return cleanUrl(link);
	}
	return typeof book === 'string' ? drawingKey(book) : null;
}

/** What a drawing on an article can be about, the surest first. */
export function subjectsOf(url: string, title: string): string[] {
	return [url, drawingKey(title)];
}

/**
 * What a title and the link that kobo-draw makes of it have in common: its link
 * has a space for each character that Obsidian does not allow in a name.
 */
export function drawingKey(title: string): string {
	return title
		.replace(/^\[\[(.*)\]\]$/, '$1')
		.replace(/[*"\\/<>:|?#^[\]\p{Cc}]/gu, ' ')
		.replace(/\s+/g, ' ')
		.trim()
		.toLowerCase();
}
