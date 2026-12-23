/**
 * The highlights file, the only place that knows its format:
 *
 *     ---
 *     highlights_of: https://example.com/article
 *     ---
 *
 *     ![[A drawing on the article.excalidraw]]
 *
 *     A note about the whole article.
 *
 *     ***
 *
 *     > The passage
 *
 *     Context: The sentence around the passage.
 *
 *     My note.
 *
 *     ***
 *
 * You also type in it by hand, so a change touches only the text it is about
 * and everything else stays as it is, byte for byte.
 */
import { LETTER, collapse, comparable } from './passage';

const RULE = '***';
const RULE_LINE = /^\*\*\*\s*$/;
const QUOTE_LINE = /^ {0,3}>/;
const CONTEXT_LINE = /^Context:(.*)$/;
const FENCE_LINE = /^ {0,3}(`{3,}|~{3,})/;
const FRONT_MATTER = /^---[ \t]*\r?\n(?:[\s\S]*?\r?\n)?---[ \t]*(?:\r?\n|$)/;
/** Right under the properties. They are not part of the note about the article. */
const DRAWINGS = /^(?:\s*!\[\[[^\]\r\n]*\.excalidraw(?:[|#][^\]\r\n]*)?\]\][ \t]*(?:\r?\n|$))+/;

export interface Highlight {
	/** The passage, with an empty line between paragraphs. */
	text: string;
	/** The sentence around it. Empty when the passage is long enough itself. */
	context: string;
	note: string;
}

export interface Entry extends Highlight {
	/** The lines of the passage, counted from 0. */
	line: number;
	lastLine: number;
	/** Where the entry is in the file, with the line that closes it. */
	start: number;
	end: number;
	/** Where its note is. Both are the end of the text before it when there is none. */
	noteStart: number;
	noteEnd: number;
}

export interface HighlightsFile {
	/** The note about the whole article. */
	note: string;
	noteStart: number;
	noteEnd: number;
	entries: Entry[];
}

interface Line {
	text: string;
	start: number;
	end: number;
}

interface Quote {
	from: number;
	to: number;
	/** The line with the context, if there is one after the quote. */
	contextLine: number | null;
}

export function newHighlightsFile(frontMatter: string): string {
	return `---\n${frontMatter.trim()}\n---\n\n${RULE}\n`;
}

/** Shows a drawing, once. `link` is its name in a link. */
export function addDrawing(file: string, link: string): string {
	const start = bodyStartOf(file);
	if (file.slice(0, start).includes(`![[${link}`)) {
		return file;
	}
	return `${file.slice(0, start).trimEnd()}\n\n![[${link}]]\n\n${file.slice(start).replace(/^\s+/, '')}`;
}

function bodyStartOf(file: string): number {
	const start = FRONT_MATTER.exec(file)?.[0].length ?? 0;
	return start + (DRAWINGS.exec(file.slice(start))?.[0].length ?? 0);
}

export function parseHighlights(file: string): HighlightsFile {
	const bodyStart = bodyStartOf(file);
	const lines = splitLines(file);
	const first = lines.findIndex((line) => line.start >= bodyStart);
	const entries: Entry[] = [];
	const from = first === -1 ? lines.length : first;
	let start = from;
	for (let i = from; i <= lines.length; i++) {
		const closed = i < lines.length && RULE_LINE.test(lines[i]!.text);
		if (closed || i === lines.length) {
			entries.push(...entriesBetween(file, lines, start, i, closed, start === from));
			start = i + 1;
		}
	}
	const noteEnd = entries[0]?.start ?? file.length;
	const note = trimmed(file, bodyStart, noteEnd, true);
	return { note: file.slice(note.start, note.end), noteStart: note.start, noteEnd: note.end, entries };
}

/**
 * The entries between two lines with a rule. Normally that is one, which starts
 * with the first quote. Quotes after it belong to the note, unless a context
 * line follows them: then the rule in between is gone. Before the first rule is
 * the note about the article, and that can have quotes in it too.
 */
function entriesBetween(
	file: string,
	lines: Line[],
	from: number,
	to: number,
	closed: boolean,
	inArticleNote: boolean,
): Entry[] {
	const firstText = lines.findIndex((line, i) => i >= from && line.text.trim() !== '');
	const starts = quotesBetween(lines, from, to).filter(
		(quote, i) =>
			quote.contextLine !== null || (i === 0 && (!inArticleNote || quote.from === firstText)),
	);
	return starts.map((quote, i) => {
		const next = starts[i + 1];
		const bodyEnd = next ? lines[next.from]!.start : (lines[to]?.start ?? file.length);
		const headEnd = lines[quote.contextLine ?? quote.to]!;
		const contentEnd = headEnd.start + headEnd.text.trimEnd().length;
		const note = trimmed(file, contentEnd, bodyEnd, false);
		return {
			text: quoteText(lines.slice(quote.from, quote.to + 1)),
			context:
				quote.contextLine === null
					? ''
					: collapse(CONTEXT_LINE.exec(headEnd.text)?.[1] ?? ''),
			note: file.slice(note.start, note.end),
			line: quote.from,
			lastLine: quote.to,
			start: lines[quote.from]!.start,
			end: closed && !next ? lines[to]!.end : bodyEnd,
			noteStart: note.start,
			noteEnd: note.end,
		};
	});
}

function quotesBetween(lines: Line[], from: number, to: number): Quote[] {
	const quotes: Quote[] = [];
	let fence: string | null = null;
	for (let i = from; i < to; i++) {
		const text = lines[i]!.text;
		const mark = FENCE_LINE.exec(text)?.[1];
		if (mark && (fence === null || mark.startsWith(fence))) {
			fence = fence === null ? mark : null;
			continue;
		}
		if (fence !== null || !QUOTE_LINE.test(text)) {
			continue;
		}
		const start = i;
		while (i + 1 < to && QUOTE_LINE.test(lines[i + 1]!.text)) {
			i++;
		}
		let after = i + 1;
		while (after < to && lines[after]!.text.trim() === '') {
			after++;
		}
		const hasContext = after < to && CONTEXT_LINE.test(lines[after]!.text);
		quotes.push({ from: start, to: i, contextLine: hasContext ? after : null });
	}
	return quotes;
}

// `known` are the notes that the sender of a change knew. Only those are
// replaced or removed.

/**
 * Adds a highlight, or its note when the passage is already there. `find` tells
 * which entry is the same one.
 */
export function addHighlight(
	file: string,
	highlight: Highlight,
	known: string[] = [],
	find = findEntry<Entry>,
): string {
	const entry = find(parseHighlights(file).entries, highlight);
	if (entry) {
		return setNote(file, entry, mergeNote(entry.note, highlight.note, known));
	}
	const parts = [
		highlight.text
			.trim()
			.split(/\r?\n/)
			.map((line) => `> ${line.trim()}`.trimEnd())
			.join('\n'),
	];
	const context = collapse(highlight.context);
	if (context) {
		parts.push(`Context: ${context}`);
	}
	const note = cleanNote(highlight.note);
	if (note) {
		parts.push(note);
	}
	return `${closeLast(file)}${[...parts, RULE].join('\n\n')}\n`;
}

/** Removes a highlight, unless it has a note that the sender did not know. */
export function removeHighlight(
	file: string,
	highlight: Omit<Highlight, 'note'>,
	known: string[] = [],
): string {
	// Only this one, and not another place with the same word.
	const entry = findExactEntry(parseHighlights(file).entries, highlight);
	if (!entry || (entry.note && !known.some((was) => same(entry.note, was)))) {
		return file;
	}
	const after = file.slice(entry.end).replace(/^\r?\n/, '');
	const before = file.slice(0, entry.start);
	return after ? before + after : before.replace(/\n\r?\n$/, '\n');
}

export function setArticleNote(file: string, text: string, known: string[] = []): string {
	const { note, noteStart, noteEnd } = parseHighlights(file);
	const next = mergeNote(note, text, known);
	if (next === note) {
		return file;
	}
	if (note) {
		return file.slice(0, noteStart) + next + file.slice(noteEnd);
	}
	const after = file.slice(noteEnd).replace(/^\s*/, '');
	const rule = RULE_LINE.test(after.split('\n', 1)[0] ?? '') ? '' : `${RULE}\n\n`;
	return `${file.slice(0, noteEnd).trimEnd()}\n\n${next}\n\n${rule}${after}`;
}

/**
 * Which note to keep. The new one replaces the old one only when its sender
 * knew the old one or it says the same. Otherwise both stay, because nothing
 * you wrote may get lost.
 */
export function mergeNote(current: string, next: string, known: string[] = []): string {
	const note = cleanNote(next);
	if (same(current, note)) {
		return current;
	}
	if (known.some((was) => same(current, was)) || contains(note, current)) {
		return note;
	}
	return contains(current, note) ? current : `${current}\n\n${note}`;
}

/**
 * The entry of a passage. The Kobo can see the end of a sentence in another
 * place, so a context inside the other is the same one. An empty one says nothing.
 */
export function findEntry<T extends Omit<Highlight, 'note'>>(
	entries: T[],
	highlight: Omit<Highlight, 'note'>,
): T | undefined {
	const wanted = letters(highlight.context);
	const places = entries
		.filter((entry) => same(entry.text, highlight.text))
		.map((entry) => ({ entry, context: letters(entry.context) }));
	const isAlike = (context: string) => context.includes(wanted) || wanted.includes(context);
	return (
		places.find(({ context }) => context === wanted) ??
		places.find(({ context }) => context && isAlike(context)) ??
		places.find(({ context }) => isAlike(context))
	)?.entry;
}

export function findExactEntry<T extends Omit<Highlight, 'note'>>(
	entries: T[],
	highlight: Omit<Highlight, 'note'>,
): T | undefined {
	return entries.find(
		({ text, context }) =>
			same(text, highlight.text) && letters(context) === letters(highlight.context),
	);
}

function setNote(file: string, entry: Entry, note: string): string {
	if (note === entry.note) {
		return file;
	}
	const { noteStart, noteEnd } = entry;
	if (entry.note && note) {
		return file.slice(0, noteStart) + note + file.slice(noteEnd);
	}
	const before = file.slice(0, noteStart).trimEnd();
	return before + (note ? `\n\n${note}` : '') + (file.slice(noteEnd) || '\n');
}

/** The file, ready for a new entry at the end. */
function closeLast(file: string): string {
	const text = file.trimEnd();
	const lastLine = text.slice(text.lastIndexOf('\n') + 1);
	const gap = file.endsWith('\n\n') ? '' : file.endsWith('\n') ? '\n' : '\n\n';
	return file + gap + (RULE_LINE.test(lastLine) ? '' : `${RULE}\n\n`);
}

/** A line with only *** would end the entry, so it is written as * * *. */
function cleanNote(note: string): string {
	return note
		.trim()
		.split('\n')
		.map((line) => (RULE_LINE.test(line) ? '* * *' : line))
		.join('\n');
}

function same(a: string, b: string): boolean {
	return comparable(a) === comparable(b);
}

/** To compare sentences: quotes, dashes and spaces are not the same everywhere. */
export function letters(text: string): string {
	return Array.from(comparable(text).toLowerCase())
		.filter((char) => LETTER.test(char))
		.join('');
}

function contains(text: string, part: string): boolean {
	return comparable(text).includes(comparable(part));
}

function quoteText(lines: Line[]): string {
	return lines
		.map((line) => line.text.replace(/^ {0,3}> ?/, '').trim())
		.join('\n')
		.trim();
}

/** A part of the file without the space, and if asked the rules, around it. */
function trimmed(file: string, from: number, to: number, rules: boolean): { start: number; end: number } {
	const part = file.slice(from, to);
	const before = rules ? /^(?:\s*\*\*\*[ \t\r]*(?=\n|$))*\s*/ : /^\s*/;
	const after = rules ? /\s*(?:(?:^|\n)\*\*\*\s*)*$/ : /\s*$/;
	const start = before.exec(part)?.[0].length ?? 0;
	const end = after.exec(part)?.index ?? part.length;
	return start < end ? { start: from + start, end: from + end } : { start: from, end: from };
}

function splitLines(file: string): Line[] {
	const lines: Line[] = [];
	for (let start = 0; start < file.length; ) {
		const newline = file.indexOf('\n', start);
		const end = newline === -1 ? file.length : newline + 1;
		lines.push({ text: file.slice(start, newline === -1 ? end : newline), start, end });
		start = end;
	}
	return lines;
}
