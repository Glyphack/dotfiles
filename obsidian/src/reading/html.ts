/** The text of an article for the Kobo, made of what Obsidian renders. */
import { NOT_TEXT } from './passage';

const LINK = /^(?:https?:|mailto:|#)/i;
const PICTURE = /^(?:https?:|data:image\/)/i;
const ATTRIBUTES = /^(?:href|src|alt|title|width|height|align|colspan|rowspan|start|id|dir|lang)$/;
const FENCE = /^((?:[ \t]*(?:>|[-*+]|\d+[.)]))*[ \t]*(?:`{3,}|~{3,}))([^`\n]+)$/gm;

/**
 * Without the language of code blocks. Colors are of no use on the Kobo, and
 * other plugins run or draw the blocks in their own language. `keep` are the
 * languages that stay.
 */
export function withPlainCode(markdown: string, keep = /^\s*$/): string {
	return markdown.replace(FENCE, (line: string, fence: string, language: string) =>
		keep.test(language) ? line : fence,
	);
}

/**
 * Only links to the web and to notes. The app hands any other address to the
 * computer, and an obsidian:// one in a web page can write over your notes.
 */
export function keepWebLinks(root: HTMLElement): void {
	root.querySelectorAll('a[href]:not(.internal-link, .tag)').forEach((el) => {
		if (!LINK.test(el.getAttribute('href') ?? '')) {
			el.replaceWith(...Array.from(el.childNodes));
		}
	});
}

/** Only the text, its structure, its pictures and links to the web. Empties `root`. */
export function cleanHtml(root: HTMLElement): string {
	const each = (selector: string, change: (el: Element) => void) =>
		root.querySelectorAll(selector).forEach(change);
	// A formula is a drawing of loose characters here. Its source can be read.
	each('.math', (el) => {
		el.textContent =
			el.querySelector('mjx-math')?.getAttribute('data-latex') ?? el.textContent;
	});
	each(`${NOT_TEXT}, .internal-embed, button, input, iframe`, (el) => el.remove());
	each('a', (el) => {
		if (el.matches('.internal-link, .tag') || !LINK.test(el.getAttribute('href') ?? '')) {
			el.replaceWith(...Array.from(el.childNodes));
		}
	});
	each('img', (el) => {
		if (!PICTURE.test(el.getAttribute('src') ?? '')) {
			el.remove();
		}
	});
	each('*', (el) => {
		for (const { name } of Array.from(el.attributes)) {
			if (!ATTRIBUTES.test(name)) {
				el.removeAttribute(name);
			}
		}
	});
	const hasContent = root.textContent?.trim() || root.querySelector('img');
	// An EPUB is XML, which does not know &nbsp;
	return hasContent ? root.innerHTML.trim().replace(/&nbsp;/g, '&#160;') : '';
}
