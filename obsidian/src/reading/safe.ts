/**
 * Text from outside, before it goes into a note. What a page or the Kobo wrote
 * is only text: nothing in it runs, and its links go to the web. What the Kobo
 * wrote also stays in its own place in the file and brings no HTML. Doing it
 * twice changes nothing more.
 */
import { withPlainCode } from './html';
import type { Message } from './server';

/** Code blocks that are only colored. Dataview for one runs the blocks in its own language. */
const COLORED =
	/^\s*(?:js|javascript|jsx|ts|typescript|tsx|json|ya?ml|toml|html|xml|css|scss|sql|sh|bash|shell|zsh|fish|console|py|python|rb|ruby|go|rs|rust|java|kotlin|swift|c|cpp|c\+\+|cs|csharp|php|lua|r|diff|haskell|elixir|zig|nix|text|plaintext)\s*$/i;

/** Without what other plugins run: blocks in their language, `$= code` of Dataview and <% code %> of Templater. */
function withoutCommands(text: string): string {
	// The zero width space cannot be seen.
	return withPlainCode(text, COLORED).replace(/`(?=\$=)|<(?=%)/g, '$&\u200b');
}

/** The text of a web page. */
export function pageText(text: string): string {
	return webLinksOnly(withoutCommands(text));
}

/** No control characters, which could act as a line break or hide text. */
export function plain(text: string): string {
	return text.replace(/\r\n?/g, '\n').replace(/[^\P{Cc}\t\n]|[\u2028\u2029]/gu, ' ');
}

/** No link that opens a file or another app: Obsidian writes a note for some obsidian:// links. */
function webLinksOnly(text: string): string {
	const other = String.raw`(?=\s*<?(?!https?:|mailto:|data:image/)[a-z][a-z0-9+.-]*:)`;
	return text
		.replace(new RegExp(String.raw`\]\(${other}`, 'gi'), ']\\(')
		.replace(new RegExp(String.raw`^([ \t]*)\[([^\]\n]+)\]:${other}`, 'gim'), '$1\\[$2]:');
}

/** The passage itself. It has to stay as it is in the article, or it is not found there again. */
export function passage(text: string): string {
	return pageText(plain(text));
}

/** A note. No HTML, no end of its own place, no start of another highlight, and a code block that is opened is closed. */
export function note(text: string): string {
	const lines = pageText(plain(text))
		.replace(/(^|[^\\])<(?=[a-zA-Z/!?])/g, '$1\\<')
		.split('\n')
		.map((line) => line.replace(/^(\s*)Context:/, '$1\\Context:').replace(/^\*\*\*(\s*)$/, '\\*\\*\\*$1'));
	let fence: string | null = null;
	for (const line of lines) {
		const mark = /^ {0,3}(`{3,}|~{3,})/.exec(line)?.[1];
		if (mark && (fence === null || mark.startsWith(fence))) {
			fence = fence === null ? mark : null;
		}
	}
	return fence === null ? lines.join('\n') : `${lines.join('\n')}\n${fence}`;
}

/** The note about the whole article. One that starts with a quote would be read as a highlight. */
export function articleNote(text: string): string {
	return note(text).replace(/^(\s*)>/, '$1\\>');
}

/** One line of text in the note: the sentence around a passage. */
export function line(text: string): string {
	return note(text).replace(/\s+/g, ' ').trim();
}

/** One line for a property or a file name: a title, an author. */
export function name(text: string): string {
	return plain(text).replace(/\s+/g, ' ').trim();
}

/** Everything the Kobo wrote in a message, made safe before any of it is used. */
export function safeMessage(message: Message): Message {
	const { kind, body } = message;
	const ofNote = kind === 'article_note' ? articleNote : note;
	const clean = new Map([
		['text', kind === 'article_note' ? articleNote : passage],
		['note', ofNote],
		['was', ofNote],
		['context', line],
		['to', line],
		['url', line],
		['file', name],
		['title', name],
		['author', name],
	]);
	const safe = Object.entries(body ?? {}).map(([key, value]) => [
		key,
		typeof value === 'string' ? (clean.get(key)?.(value) ?? value) : value,
	]);
	return { ...message, body: Object.fromEntries(safe) as Message['body'] };
}
