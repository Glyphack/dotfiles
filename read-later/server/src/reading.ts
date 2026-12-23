/**
 * The reading list in the files of the vault: what Dots does inside Obsidian,
 * for the Kobo. The formats and the rules for notes, addresses and names are
 * the code of Dots itself; only the way to the files is new here.
 */
import {
	Highlight,
	addHighlight,
	findExactEntry,
	newHighlightsFile,
	parseHighlights,
	removeHighlight,
	setArticleNote,
} from '@dots/reading/highlights';
import { addLink, cleanUrl, isYouTube, parseUrl, urlsIn } from '@dots/reading/links';
import { fileNameOf } from '@dots/reading/page';
import { Message, joinMessages, notesIn } from '@dots/reading/server';
import { Files, NotDownloaded, Note, bodyOf } from './files';
import { htmlOf } from './html';
import { safeMessage } from '@dots/reading/safe';

const ROOT = 'Reading';
const FOLDERS = ['Inbox', 'Later', 'Archive'] as const;
const HIGHLIGHTS = `${ROOT}/Highlights`;
const BOOKS = 'Clippings';
const LINKS = `${ROOT}/Links.md`;
const PROGRESS = `${ROOT}/progress.json`;

type Folder = (typeof FOLDERS)[number];
type Positions = Record<string, { progress: number; at: string }>;

/** A change that cannot be used. The Kobo keeps it and shows it. */
export class BadMessage extends Error {}

export class Reading {
	constructor(private readonly files: Files) {}

	// Finding

	private address(note: Note, property: string): string | null {
		const value = note.properties[property];
		return typeof value === 'string' && parseUrl(value) ? cleanUrl(value) : null;
	}

	/**
	 * The oldest note in `folder` that `isIt`. Where a second file would be made
	 * (`strict`), not found is only believed when the whole folder is on this computer.
	 */
	private find(folder: string, isIt: (note: Note) => boolean, strict = true): Note | null {
		const { notes, complete } = this.files.notes(folder);
		const found = notes.filter(isIt).sort((a, b) => a.created - b.created)[0];
		if (!found && !complete && strict) {
			throw new NotDownloaded(folder);
		}
		return found ?? null;
	}

	private article(url: string): { note: Note; folder: Folder } | null {
		for (const folder of FOLDERS) {
			const note = this.find(`${ROOT}/${folder}`, (each) => this.address(each, 'source') === url, false);
			if (note) {
				return { note, folder };
			}
		}
		return null;
	}

	private highlightsFile(url: string): Note | null {
		return this.find(HIGHLIGHTS, (note) => this.address(note, 'highlights_of') === url);
	}

	// For the Kobo

	/** Everything the Kobo needs to know about the articles you are reading, except videos. */
	inbox(): unknown[] {
		const { notes, complete } = this.files.notes(`${ROOT}/Inbox`);
		if (!complete) {
			throw new NotDownloaded(`${ROOT}/Inbox`);
		}
		const positions = this.positions();
		const articles = new Map<string, unknown>();
		for (const note of [...notes].sort((a, b) => a.created - b.created)) {
			const url = this.address(note, 'source');
			if (url === null || isYouTube(url) || articles.has(url)) {
				continue;
			}
			const html = this.html(note);
			if (!html) {
				continue;
			}
			const file = this.highlightsFile(url);
			const { note: about, entries } = parseHighlights(file ? (this.files.read(file.path) ?? '') : '');
			articles.set(url, {
				url,
				title: text(note, 'title') || note.name,
				author: text(note, 'author'),
				site: text(note, 'site'),
				note: about,
				highlights: entries.map(({ text, context, note }) => ({ text, context, note })),
				progress: positions[url]?.progress ?? 0,
				progress_at: positions[url]?.at ?? '',
				html,
			});
		}
		return [...articles.entries()].sort(([a], [b]) => (a < b ? -1 : 1)).map(([, article]) => article);
	}

	/** One article that cannot be shown stops nothing: the Kobo gets the others. */
	private html(note: Note): string {
		const body = bodyOf(this.files.read(note.path) ?? '');
		try {
			return htmlOf(body);
		} catch (error) {
			console.error(`${note.path} does not go to the Kobo: ${error instanceof Error ? error.message : String(error)}`);
			return '';
		}
	}

	/**
	 * What the Kobo did, into the files. Doing the same a second time changes
	 * nothing. One that cannot be used does not stop the others.
	 */
	applyAll(messages: Message[]): void {
		const bad: string[] = [];
		for (const joined of joinMessages(messages.map((message, id) => safeMessage({ ...message, id })))) {
			try {
				this.apply(joined);
			} catch (error) {
				if (!(error instanceof BadMessage)) {
					throw error;
				}
				bad.push(error.message);
			}
		}
		if (bad.length > 0) {
			throw new BadMessage(bad.join(' '));
		}
	}

	private apply(joined: Message[]): void {
		const { kind, article, body, at } = joined[joined.length - 1]!;
		const known = notesIn(joined);
		const url = () => (parseUrl(article) && !/[\s\p{Cc}]/u.test(article) ? cleanUrl(article) : missing('article'));
		const text = (name: string) => {
			const value = body[name] ?? '';
			return typeof value === 'string' ? value : missing(name);
		};
		const needed = (name: string) => text(name).trim() || missing(name);
		const highlight = (): Highlight => ({ text: needed('text'), context: text('context'), note: text('note') });
		switch (kind) {
			case 'highlight':
				return this.changeHighlights(url(), (file) => addHighlight(file, highlight(), known));
			case 'unhighlight':
				return this.changeHighlights(url(), (file) => removeHighlight(file, highlight(), known));
			case 'article_note':
				return this.changeHighlights(url(), (file) => setArticleNote(file, text('text'), known));
			case 'progress': {
				const { value } = body;
				return typeof value === 'number' && value >= 0 && value <= 1
					? this.setProgress(url(), value, at)
					: missing('value');
			}
			case 'move': {
				const to = needed('to');
				return this.move(url(), to === 'later' ? 'Later' : to === 'archive' ? 'Archive' : missing('to'));
			}
			case 'save_link':
				return this.addLink(needed('url'));
			case 'book_highlight':
				return this.highlightBook(needed('file'), text('title'), text('author'), highlight(), known);
			default:
				throw new BadMessage('This kind of change is not known.');
		}
	}

	// Into the files

	private changeHighlights(url: string, change: (text: string) => string): void {
		this.changeFile(this.highlightsFile(url), change, () => {
			const name = this.article(url)?.note.name;
			return {
				folder: HIGHLIGHTS,
				name: `${name ?? fileNameOf(parseUrl(url)?.host ?? 'Article')}-highlights`,
				properties: { highlights_of: url, ...(name && { article: `[[${name}]]` }) },
			};
		});
	}

	private highlightBook(file: string, title: string, author: string, highlight: Highlight, known: string[]): void {
		this.changeFile(
			this.find(BOOKS, (note) => note.properties.file === file),
			// The Kobo is the only one that writes here, and always the same way.
			(text) => addHighlight(text, highlight, known, findExactEntry),
			() => ({ folder: BOOKS, name: fileNameOf(title || file), properties: { book: title, author, file } }),
		);
	}

	private changeFile(
		note: Note | null,
		change: (text: string) => string,
		describe: () => { folder: string; name: string; properties: Record<string, string> },
	): void {
		if (note) {
			return this.files.edit(note.path, change);
		}
		const { folder, name, properties } = describe();
		const empty = newHighlightsFile(
			Object.entries(properties)
				.map(([key, value]) => `${key}: ${JSON.stringify(value)}`)
				.join('\n'),
		);
		const text = change(empty);
		if (text !== empty) {
			this.files.edit(this.files.freePath(folder, name), () => text);
		}
	}

	private positions(): Positions {
		try {
			return (JSON.parse(this.files.read(PROGRESS) ?? '{}') ?? {}) as Positions;
		} catch (error) {
			if (error instanceof NotDownloaded) {
				throw error;
			}
			// A broken file starts again. Only the positions are lost.
			return {};
		}
	}

	private changePositions(change: (positions: Positions) => void): void {
		const positions = this.positions();
		const before = JSON.stringify(positions);
		change(positions);
		if (JSON.stringify(positions) !== before) {
			this.files.edit(PROGRESS, () => `${JSON.stringify(positions, null, '\t')}\n`);
		}
	}

	/** The most recent position wins. An archived article has none. */
	private setProgress(url: string, progress: number, at: string): void {
		// A clock that is ahead would win from every later position.
		const time = Math.min(Date.parse(at), Date.now());
		if (Number.isNaN(time) || this.article(url)?.folder === 'Archive') {
			return;
		}
		this.changePositions((positions) => {
			const known = positions[url];
			if (!known || !(Date.parse(known.at) >= time)) {
				positions[url] = { progress: Math.round(progress * 10000) / 10000, at: new Date(time).toISOString() };
			}
		});
	}

	private move(url: string, folder: Folder): void {
		const article = this.article(url);
		if (article && article.folder !== folder) {
			this.files.move(article.note.path, `${ROOT}/${folder}`);
		}
		if (folder === 'Archive') {
			this.changePositions((positions) => delete positions[url]);
		}
	}

	/** Dots fetches the page when Obsidian is open. Saving an article again brings it back from the archive. */
	private addLink(text: string): void {
		const url = urlsIn(text)[0] ?? missing('url');
		const saved = this.article(cleanUrl(url));
		if (saved?.folder === 'Archive') {
			this.files.move(saved.note.path, `${ROOT}/Later`);
		}
		if (!saved) {
			this.files.edit(LINKS, (list) => addLink(list, url));
		}
	}
}

/** A property as plain text, with a list in one line and links as their name. */
function text(note: Note, name: string): string {
	const value = note.properties[name];
	return (Array.isArray(value) ? value : [value])
		.filter((item) => typeof item === 'string' || typeof item === 'number')
		.map((item) => String(item).replace(/^\[\[(?:.*\|)?(.*)\]\]$/, '$1'))
		.join(', ');
}

function missing(name: string): never {
	throw new BadMessage(`There is no good "${name}" in it.`);
}
