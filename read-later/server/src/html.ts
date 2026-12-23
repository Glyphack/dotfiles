/**
 * The text of an article for the Kobo. Dots makes it of what Obsidian shows;
 * here is no Obsidian, so the Markdown is turned into HTML by markdown-it, set
 * up to read like Obsidian, and then cleaned by the same code of Dots.
 */
import { parseHTML } from 'linkedom';
import MarkdownIt from 'markdown-it';
import footnote from 'markdown-it-footnote';
import mark from 'markdown-it-mark';
import { cleanHtml, withPlainCode } from '@dots/reading/html';

const markdown = new MarkdownIt({ html: true, linkify: true, breaks: true })
	.use(footnote)
	.use(mark);
// Obsidian links only what starts with http, not every word with a dot in it.
markdown.linkify.set({ fuzzyLink: false, fuzzyEmail: false });
// A formula, by the rule of Obsidian: $a^2$ is one, the price of $5 and $6 is not.
markdown.inline.ruler.after('escape', 'math', (state, silent) => {
	const { src, pos } = state;
	const marks = src.startsWith('$$', pos) ? '$$' : '$';
	const from = pos + marks.length;
	const to = src.indexOf(marks, from);
	const inside = src.slice(from, to);
	if (src[pos] !== '$' || to <= from || (marks === '$' && (/^\s|\s$/.test(inside) || /\d/.test(src[to + 1] ?? '')))) {
		return false;
	}
	if (!silent) {
		state.push('math', '', 0).content = inside.trim();
	}
	state.pos = to + marks.length;
	return true;
});
// Obsidian writes these in its own way.
Object.assign(markdown.renderer.rules, {
	math: (tokens: { content: string }[], index: number) =>
		`<span class="math">${markdown.utils.escapeHtml(tokens[index]!.content)}</span>`,
	s_open: () => '<del>',
	s_close: () => '</del>',
	footnote_caption: (tokens: { meta: { id: number } }[], index: number) => String(tokens[index]!.meta.id + 1),
});

/** What only Obsidian reads: comments, files of the vault, links to notes, the kind of a callout, the box of a task. */
function withoutObsidian(text: string): string {
	return text
		.replace(/%%[\s\S]*?%%/g, '')
		.replace(/!\[\[[^[\]\n]*\]\]/g, '')
		.replace(/\[\[(?:[^[\]|\n]*\|)?([^[\]\n]*)\]\]/g, '$1')
		.replace(/^((?:[ \t]*>)+[ \t]*)\[![^\]\n]*\][+-]?[ \t]*/gm, '$1')
		.replace(/^((?:[ \t]*>)*[ \t]*(?:[-*+]|\d+[.)])[ \t]+)\[.\][ \t]+/gm, '$1');
}

export function htmlOf(text: string): string {
	const { document } = parseHTML('<!doctype html><html><body><div id="root"></div></body></html>');
	const root = document.getElementById('root') as unknown as HTMLElement;
	root.innerHTML = markdown.render(withoutObsidian(withPlainCode(text)));
	// As Obsidian does: each block finds its own direction, and a column its side.
	for (const el of root.querySelectorAll(':scope > p, :scope > blockquote, :scope > h1, :scope > h2, :scope > h3, :scope > h4, :scope > h5, :scope > h6, li')) {
		el.setAttribute('dir', 'auto');
	}
	for (const el of root.querySelectorAll('th, td')) {
		const side = /text-align:\s*(\w+)/.exec(el.getAttribute('style') ?? '')?.[1];
		if (side) {
			el.setAttribute('align', side);
		}
	}
	// linkedom writes the values of attributes as they are, and an EPUB is XML.
	for (const el of root.querySelectorAll('*')) {
		for (const { name, value } of Array.from(el.attributes)) {
			el.setAttribute(name, value.replace(/&/g, '&amp;').replace(/</g, '&lt;'));
		}
	}
	return cleanHtml(root);
}
