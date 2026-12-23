/**
 * Finding a passage in a rendered article and coloring it. Texts are compared
 * with every run of white space as one space, so a line break or a paragraph
 * break in between makes no difference.
 */
import type { Highlight } from './highlights';

export const MARK_CLASS = 'dots-highlight';
export const ICON_CLASS = 'dots-highlight-icon';

const BLOCKS = 'p, li, h1, h2, h3, h4, h5, h6, td, th, pre, blockquote, dt, dd, figcaption, div';
/** What Obsidian adds to the text of a note. */
export const NOT_TEXT = [
	'.mod-header',
	'.mod-footer',
	'.frontmatter',
	'.metadata-container',
	'.collapse-indicator',
	'.list-bullet',
	'.copy-code-button',
	'.footnote-backref',
	`.${ICON_CLASS}`,
	'svg',
	'style',
	'script',
].join(', ');
// Soft hyphens and zero width spaces: in the page, never in what you read.
const INVISIBLE = /[\u00ad\u200b\u2060\ufeff]/g;
// The half space of Persian and what holds an emoji together. They are part of
// how a word is written, but not every device keeps them.
const JOINERS = /[\u200c\u200d]/g;
const SPACE = /\s/;
export const LETTER = /[\p{L}\p{N}]/u;
const WORD = /^[\p{L}\p{N}\p{M}'’-]+$/u;
const SENTENCE_END = /[.!?…。！？]+["'”’)\]]*(?:\s+|$)/g;

export interface Span {
	start: number;
	end: number;
}

/** A piece of one text node. */
interface Piece {
	node: Text;
	from: number;
	to: number;
}

export function collapse(text: string): string {
	return text.replace(INVISIBLE, '').replace(/\s+/g, ' ').trim();
}

/** Only to compare: two texts that look the same are the same. */
export function comparable(text: string): string {
	return collapse(text).replace(JOINERS, '');
}

/** The text of the rendered blocks, to compare, and the way back from it to the page. */
export class PageText {
	text = '';
	/** The same characters, each with the joiners after it. */
	private readonly written: string[] = [];
	private readonly nodes: { node: Text; start: number; offsets: number[] }[] = [];
	private readonly blocks: Span[] = [];

	constructor(roots: HTMLElement[]) {
		const parts: string[] = [];
		let length = 0;
		let spaced = true;
		let lastBlock: Element | null = null;
		const push = (char: string) => {
			parts.push(char);
			this.written.push(char);
			length++;
			spaced = char === ' ';
		};
		for (const root of roots) {
			if (root.matches(NOT_TEXT)) {
				continue;
			}
			for (const node of textNodes(root)) {
				if (!isText(node)) {
					// A line break inside a paragraph.
					if (!spaced) {
						push(' ');
					}
					continue;
				}
				const block = node.parentElement?.closest(BLOCKS) ?? root;
				if (block !== lastBlock) {
					if (!spaced) {
						push(' ');
					}
					this.blocks.push({ start: length, end: length });
					lastBlock = block;
				}
				const start = length;
				const offsets: number[] = [];
				for (let i = 0; i < node.data.length; i++) {
					const char = node.data.charAt(i);
					if (char.search(JOINERS) === 0) {
						if (length > 0) {
							this.written[length - 1] += char;
						}
						continue;
					}
					const isSpace = SPACE.test(char);
					if ((isSpace && spaced) || char.search(INVISIBLE) === 0) {
						continue;
					}
					push(isSpace ? ' ' : char);
					offsets.push(i);
				}
				if (offsets.length > 0) {
					this.nodes.push({ node, start, offsets });
				}
				this.blocks[this.blocks.length - 1]!.end = length;
			}
		}
		this.text = parts.join('');
	}

	/** Where a selection is in the text, without the spaces around it. */
	spanOf(range: Range): Span | null {
		let start = -1;
		let end = -1;
		for (const { node, start: first, offsets } of this.nodes) {
			if (!range.intersectsNode(node)) {
				continue;
			}
			const from = node === range.startContainer ? range.startOffset : 0;
			const to = node === range.endContainer ? range.endOffset : node.data.length;
			offsets.forEach((offset, i) => {
				if (offset < from || offset >= to || this.text[first + i] === ' ') {
					return;
				}
				start = start === -1 ? first + i : start;
				end = first + i + 1;
			});
		}
		return start === -1 ? null : { start, end };
	}

	/** The passage as written to the highlights file, paragraphs apart. */
	passage(span: Span): string {
		return this.blocks
			.map((block) =>
				this.write(Math.max(block.start, span.start), Math.min(block.end, span.end)).trim(),
			)
			.filter((part) => part !== '')
			.join('\n\n');
	}

	/** The sentence around the passage, or nothing when it says as much itself. */
	context(span: Span): string {
		const block = this.blocks.find(
			(candidate) => candidate.start <= span.start && span.end <= candidate.end,
		);
		if (!block) {
			return '';
		}
		const start = this.write(block.start, span.start).length;
		return sentenceAround(this.write(block.start, block.end), {
			start,
			end: start + this.write(span.start, span.end).length,
		});
	}

	private write(start: number, end: number): string {
		return this.written.slice(start, end).join('');
	}

	pieces(span: Span): Piece[] {
		const pieces: Piece[] = [];
		for (const { node, start, offsets } of this.nodes) {
			const first = Math.max(span.start - start, 0);
			const last = Math.min(span.end - start, offsets.length) - 1;
			if (first <= last) {
				pieces.push({ node, from: offsets[first]!, to: offsets[last]! + 1 });
			}
		}
		return pieces;
	}
}

function isText(node: Node): node is Text {
	return node.nodeType === Node.TEXT_NODE;
}

function* textNodes(root: HTMLElement): Generator<Node> {
	const walker = root.ownerDocument.createTreeWalker(
		root,
		NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT,
		(node) => {
			if (isText(node)) {
				return NodeFilter.FILTER_ACCEPT;
			}
			const element = node as Element;
			if (element.matches(NOT_TEXT)) {
				return NodeFilter.FILTER_REJECT;
			}
			return element.tagName === 'BR' ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP;
		},
	);
	while (walker.nextNode()) {
		yield walker.currentNode;
	}
}

export function sentenceAround(text: string, span: Span): string {
	const sentence = sentences(text).find(
		(candidate) => candidate.start <= span.start && span.end <= candidate.end,
	);
	if (!sentence) {
		return '';
	}
	const rest = text.slice(sentence.start, span.start) + text.slice(span.end, sentence.end);
	return LETTER.test(rest) ? text.slice(sentence.start, sentence.end).trim() : '';
}

function sentences(text: string): Span[] {
	if (typeof Intl.Segmenter === 'function') {
		const segmenter = new Intl.Segmenter(undefined, { granularity: 'sentence' });
		return Array.from(segmenter.segment(text), ({ index, segment }) => ({
			start: index,
			end: index + segment.length,
		}));
	}
	const spans: Span[] = [];
	let start = 0;
	for (const match of text.matchAll(SENTENCE_END)) {
		const end = match.index + match[0].length;
		spans.push({ start, end });
		start = end;
	}
	if (start < text.length) {
		spans.push({ start, end: text.length });
	}
	return spans;
}

/**
 * Finds the passage. When it occurs more than once, the place whose
 * surroundings look most like the context wins. Nothing is better than a wrong
 * place, so a context that is found nowhere gives null.
 */
export function findPassage(text: string, passage: string, context: string): Span | null {
	const wanted = comparable(passage);
	if (!wanted) {
		return null;
	}
	let places = occurrences(text, wanted);
	if (WORD.test(wanted)) {
		const words = places.filter((start) => isWholeWord(text, start, wanted.length));
		// Part of a word, or a language without spaces: only its sentence tells
		// that this is the place.
		places = words.length > 0 || !context ? words : places;
	}
	const around = surroundings(comparable(context), wanted);
	let best = places[0];
	if (best === undefined) {
		return null;
	}
	if (places.length > 1 && around.length > 0) {
		let bestScore = 0;
		for (const start of places) {
			const score = Math.max(
				...around.map(({ before, after }) =>
					sameEnd(text.slice(0, start), before) +
					sameStart(text.slice(start + wanted.length), after),
				),
			);
			if (score > bestScore) {
				bestScore = score;
				best = start;
			}
		}
		const { before, after } = around[0]!;
		if (bestScore * 2 < before.length + after.length) {
			return null;
		}
	}
	return { start: best, end: best + wanted.length };
}

function occurrences(text: string, wanted: string): number[] {
	const places: number[] = [];
	for (let at = text.indexOf(wanted); at !== -1; at = text.indexOf(wanted, at + 1)) {
		places.push(at);
	}
	return places;
}

function isWholeWord(text: string, start: number, length: number): boolean {
	return !LETTER.test(text.charAt(start - 1)) && !LETTER.test(text.charAt(start + length));
}

function surroundings(context: string, wanted: string): { before: string; after: string }[] {
	return occurrences(context, wanted).map((start) => ({
		before: context.slice(0, start),
		after: context.slice(start + wanted.length),
	}));
}

function sameStart(text: string, wanted: string): number {
	let count = 0;
	while (count < wanted.length && text[count] === wanted[count]) {
		count++;
	}
	return count;
}

function sameEnd(text: string, wanted: string): number {
	let count = 0;
	while (
		count < wanted.length &&
		text[text.length - 1 - count] === wanted[wanted.length - 1 - count]
	) {
		count++;
	}
	return count;
}

/**
 * Colors the highlights that are found, each with an icon after it, and removes
 * the colors of before. `icon` fills the icon of one highlight.
 */
export function paint(
	roots: HTMLElement[],
	highlights: Highlight[],
	icon: (el: HTMLElement, highlight: Highlight, index: number) => void,
): void {
	unpaint(roots);
	if (highlights.length === 0) {
		return;
	}
	const page = new PageText(roots);
	const byNode = new Map<Text, { from: number; to: number; index: number; last: boolean }[]>();
	highlights.forEach(({ text, context }, index) => {
		const span = findPassage(page.text, text, context);
		const pieces = span ? page.pieces(span) : [];
		pieces.forEach(({ node, from, to }, i) => {
			const inNode = byNode.get(node) ?? [];
			inNode.push({ from, to, index, last: i === pieces.length - 1 });
			byNode.set(node, inNode);
		});
	});
	for (const [node, pieces] of byNode) {
		// Highlights can overlap, so the text is cut wherever one starts or
		// ends. From the back, so the offsets in front stay right.
		const cuts = [...new Set(pieces.flatMap(({ from, to }) => [from, to]))].sort((a, b) => b - a);
		cuts.slice(1).forEach((from, i) => {
			const to = cuts[i]!;
			const here = pieces.filter((piece) => piece.from <= from && to <= piece.to);
			if (here.length === 0) {
				return;
			}
			const part = node.splitText(from);
			part.splitText(to - from);
			const mark = node.ownerDocument.createElement('mark');
			mark.className = MARK_CLASS;
			mark.dataset.highlights = here.map(({ index }) => index).join(' ');
			part.replaceWith(mark);
			mark.append(part);
			for (const { index, last } of here.filter((piece) => piece.to === to).reverse()) {
				if (last) {
					const el = node.ownerDocument.createElement('span');
					el.className = ICON_CLASS;
					icon(el, highlights[index]!, index);
					mark.after(el);
				}
			}
		});
	}
}

function unpaint(roots: HTMLElement[]): void {
	for (const root of roots) {
		root.querySelectorAll(`.${ICON_CLASS}`).forEach((el) => el.remove());
		root.querySelectorAll(`mark.${MARK_CLASS}`).forEach((mark) => {
			const parent = mark.parentNode;
			mark.replaceWith(...Array.from(mark.childNodes));
			parent?.normalize();
		});
	}
}

/** The first colored piece of a highlight. */
export function markOf(roots: HTMLElement[], index: number): HTMLElement | null {
	for (const root of roots) {
		const mark = root.querySelector<HTMLElement>(
			`mark.${MARK_CLASS}[data-highlights~="${index}"]`,
		);
		if (mark) {
			return mark;
		}
	}
	return null;
}
