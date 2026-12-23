/**
 * The reading list: articles are notes in Reading/Later, Inbox and Archive
 * with the address of the page as `source`. The folder is the status and the
 * source is the ID. Reading and highlighting never change an article.
 */
import { App, Menu, Notice, Platform, Plugin, TFile, debounce } from 'obsidian';
import { editFile, ensureFolder, freePath } from '../vault';
import { fetchPage } from './fetch';
import {
	Highlight,
	HighlightsFile,
	addHighlight,
	newHighlightsFile,
	parseHighlights,
	removeHighlight,
	setArticleNote,
} from './highlights';
import {
	BY_HAND,
	FOR_MAC,
	addLink,
	addWord,
	cleanUrl,
	markLink,
	openLinks,
	parseUrl,
	removeLink,
	urlsIn,
} from './links';
import readingBase from './reading.base';
import { ReadingView } from './view';

const ROOT = 'Reading';
const FOLDERS = ['Later', 'Inbox', 'Archive'] as const;
const HIGHLIGHTS = `${ROOT}/Highlights`;
const WORDS = `${ROOT}/Words.md`;
const LINKS = `${ROOT}/Links.md`;
const PROGRESS = `${ROOT}/progress.json`;
const BASE = `${ROOT}/Reading.base`;
/** You may still be typing in Links.md. */
const FETCH_DELAY_MS = 5000;

export type Folder = (typeof FOLDERS)[number];

export interface Position {
	/** From 0 to 1. */
	progress: number;
	/** ISO time. */
	at: string;
}

export interface InboxArticle {
	file: TFile;
	url: string;
	title: string;
	author: string;
	site: string;
	/** The note about the whole article. */
	note: string;
	highlights: Highlight[];
	position: Position | null;
}

export class Reading {
	readonly app: App;
	private readonly view: ReadingView;
	private queue: Promise<unknown> = Promise.resolve();
	private isFetching = false;
	/** Highlights files that the app may not have indexed yet. */
	private readonly newFiles = new Map<string, TFile>();
	private readonly fetchSoon = debounce(() => void this.fetchLinks(), FETCH_DELAY_MS, true);

	constructor(private readonly plugin: Plugin) {
		this.app = plugin.app;
		this.view = new ReadingView(this);
	}

	start(): void {
		this.addMoveCommand('read-now', 'Read now', 'book-open', 'Inbox');
		this.addMoveCommand('move-to-later', 'Move to Later', 'clock', 'Later');
		this.addMoveCommand('archive-article', 'Archive', 'archive', 'Archive');
		this.plugin.addCommand({
			id: 'tidy-reading',
			name: 'Tidy reading',
			icon: 'brush-cleaning',
			callback: () => this.try('tidy', this.tidyAll()),
		});
		const addItem = (menu: Menu, text: string) => {
			const url = urlsIn(text)[0];
			if (url) {
				menu.addItem((item) =>
					item
						.setTitle('Read later')
						.setIcon('clock')
						.onClick(() => this.try('save the link', this.saveLink(url))),
				);
			}
		};
		const { workspace } = this.app;
		this.plugin.registerEvent(workspace.on('url-menu', addItem));
		// What another app shares with Obsidian on the phone. Not in the public
		// API: without this event only the item in that menu is missing.
		this.plugin.registerEvent(
			workspace.on('receive-text-menu' as 'url-menu', addItem),
		);
		workspace.onLayoutReady(() => this.try('start the reading list', this.watch()));
	}

	/** Shows a failure instead of losing it. */
	try(what: string, work: Promise<unknown>): void {
		work.catch((error: unknown) => {
			console.error(`Reading: ${what}`, error);
			new Notice(`Failed to ${what}: ${error instanceof Error ? error.message : String(error)}`);
		});
	}

	private addMoveCommand(id: string, name: string, icon: string, folder: Folder): void {
		this.plugin.addCommand({
			id,
			name,
			icon,
			checkCallback: (checking) => {
				const file = this.app.workspace.getActiveFile();
				if (!file || this.urlOf(file) === null || this.folderOf(file) === folder) {
					return false;
				}
				if (!checking) {
					this.try('move the article', this.moveFile(file, folder));
				}
				return true;
			},
		});
	}

	// Only after the layout is ready: before that every file in the vault is
	// announced as new.
	private async watch(): Promise<void> {
		for (const folder of [...FOLDERS.map((name) => `${ROOT}/${name}`), HIGHLIGHTS]) {
			await ensureFolder(this.app, folder);
		}
		if (!(await this.app.vault.adapter.exists(BASE))) {
			await this.app.vault.create(BASE, readingBase);
		}
		const { metadataCache, vault } = this.app;
		this.plugin.registerEvent(
			metadataCache.on('changed', (file) => {
				if (this.urlOf(file) !== null) {
					this.try('tidy', this.inOrder(() => this.tidy(file)));
				}
				if (this.urlOf(file) !== null || this.highlightsUrlOf(file) !== null) {
					this.view.update();
				}
			}),
		);
		this.plugin.registerEvent(
			vault.on('rename', (file, oldPath) => {
				if (file instanceof TFile) {
					this.try('move the article', this.onMoved(file, oldPath));
				}
				this.view.update();
			}),
		);
		this.plugin.registerEvent(vault.on('delete', () => this.view.update()));
		this.plugin.registerEvent(
			vault.on('modify', (file) => {
				if (file.path === LINKS) {
					this.fetchSoon();
				}
			}),
		);
		this.plugin.registerDomEvent(window, 'online', () => this.fetchSoon());
		this.view.start(this.plugin);
		void this.fetchLinks();
	}

	/** One change at a time, so two never look at the same old state. */
	private inOrder<T>(change: () => Promise<T>): Promise<T> {
		const result = this.queue.then(change);
		this.queue = result.catch(() => undefined);
		return result;
	}

	// Articles

	/** The ID of an article: its clean source. Null when the note is not an article. */
	urlOf(file: TFile): string | null {
		return this.folderOf(file) === null ? null : this.address(file, 'source');
	}

	folderOf(file: TFile): Folder | null {
		return folderOfPath(file.path);
	}

	article(url: string): TFile | null {
		return this.articles(url)[0] ?? null;
	}

	/** The notes of one article, the oldest first. More than one is a duplicate. */
	private articles(url: string): TFile[] {
		return this.app.vault
			.getMarkdownFiles()
			.filter((file) => this.urlOf(file) === url)
			.sort((a, b) => a.stat.ctime - b.stat.ctime || (a.path < b.path ? -1 : 1));
	}

	private property(file: TFile, name: string): unknown {
		return this.app.metadataCache.getFileCache(file)?.frontmatter?.[name];
	}

	private address(file: TFile, property: string): string | null {
		const value = this.property(file, property);
		return typeof value === 'string' && parseUrl(value) ? cleanUrl(value) : null;
	}

	/**
	 * Cleans the source and keeps one note of each article, the oldest. Both the
	 * Mac and the phone do this on the same files, so it gives the same result
	 * every time and writes nothing when there is nothing to do.
	 */
	private async tidy(file: TFile): Promise<void> {
		const url = this.urlOf(file);
		if (url === null || this.app.vault.getFileByPath(file.path) !== file) {
			return;
		}
		const [kept, ...copies] = this.articles(url);
		for (const copy of kept ? copies : []) {
			const folder = this.folderOf(copy);
			for (const leaf of this.leavesOf(copy)) {
				await leaf.openFile(kept!);
			}
			await this.app.fileManager.trashFile(copy);
			if (this.folderOf(kept!) === 'Archive' && folder) {
				await this.moveFile(kept!, folder);
			}
			new Notice(`Already saved: ${kept!.basename}`);
		}
		if (kept && this.property(kept, 'source') !== url) {
			await this.app.fileManager.processFrontMatter(kept, (properties) => {
				(properties as Record<string, unknown>).source = url;
			});
		}
	}

	private async tidyAll(): Promise<void> {
		for (const file of this.app.vault.getMarkdownFiles()) {
			await this.inOrder(() => this.tidy(file));
		}
		new Notice('Reading is tidy.');
	}

	private leavesOf(file: TFile) {
		return this.app.workspace
			.getLeavesOfType('markdown')
			.filter((leaf) => leaf.getViewState().state?.file === file.path);
	}

	private async moveFile(file: TFile, folder: Folder): Promise<void> {
		if (this.folderOf(file) !== folder) {
			const path = await freePath(this.app, `${ROOT}/${folder}`, file.basename);
			await this.app.fileManager.renameFile(file, path);
		}
	}

	/** Dragging the file is the same as the command. */
	private async onMoved(file: TFile, oldPath: string): Promise<void> {
		const url = this.urlOf(file);
		if (url === null || this.folderOf(file) === folderOfPath(oldPath)) {
			return;
		}
		if (this.folderOf(file) === 'Archive') {
			this.leavesOf(file).forEach((leaf) => leaf.detach());
			await this.changePositions((positions) => delete positions[url]);
		}
		await this.inOrder(() => this.tidy(file));
	}

	// Highlights

	/** The article that a highlights file is about. */
	highlightsUrlOf(file: TFile): string | null {
		return file.path.startsWith(`${HIGHLIGHTS}/`) ? this.address(file, 'highlights_of') : null;
	}

	highlightsFile(url: string): TFile | null {
		const known = this.newFiles.get(url);
		if (known && this.app.vault.getFileByPath(known.path) === known) {
			return known;
		}
		return (
			this.app.vault.getMarkdownFiles().find((file) => this.highlightsUrlOf(file) === url) ??
			null
		);
	}

	async highlightsOf(url: string): Promise<HighlightsFile> {
		const file = this.highlightsFile(url);
		return parseHighlights(file ? await this.app.vault.cachedRead(file) : '');
	}

	private changeHighlights(url: string, change: (text: string) => string): Promise<void> {
		return this.inOrder(async () => {
			const file = this.highlightsFile(url);
			if (file) {
				return editFile(this.app, file.path, change);
			}
			const article = this.article(url);
			const properties = [`highlights_of: ${JSON.stringify(url)}`];
			if (article) {
				const link = this.app.metadataCache.fileToLinktext(article, HIGHLIGHTS);
				properties.push(`article: ${JSON.stringify(`[[${link}]]`)}`);
			}
			const empty = newHighlightsFile(properties.join('\n'));
			const text = change(empty);
			if (text !== empty) {
				const name = article?.basename ?? parseUrl(url)?.host ?? 'Article';
				const path = await freePath(this.app, HIGHLIGHTS, `${name}-highlights`);
				this.newFiles.set(url, await this.app.vault.create(path, text));
			}
		});
	}

	// For the buttons and for the sync, by the address of the article. All of
	// these can run twice without doing anything twice. `was` is the note that
	// the sender last knew.

	highlight(url: string, highlight: Highlight, was?: string): Promise<void> {
		return this.changeHighlights(cleanUrl(url), (text) => addHighlight(text, highlight, was));
	}

	unhighlight(url: string, highlight: Omit<Highlight, 'note'>, was?: string): Promise<void> {
		return this.changeHighlights(cleanUrl(url), (text) => removeHighlight(text, highlight, was));
	}

	setNote(url: string, note: string, was?: string): Promise<void> {
		return this.changeHighlights(cleanUrl(url), (text) => setArticleNote(text, note, was));
	}

	/** The most recent position wins. */
	setProgress(url: string, progress: number, at: string): Promise<void> {
		return this.changePositions((positions) => {
			const known = positions[cleanUrl(url)];
			if (!known || known.at < at) {
				positions[cleanUrl(url)] = { progress: Math.round(progress * 10000) / 10000, at };
			}
		});
	}

	async move(url: string, folder: Folder): Promise<void> {
		const file = this.article(cleanUrl(url));
		if (file) {
			await this.moveFile(file, folder);
		}
	}

	async saveWord(word: string): Promise<void> {
		await this.inOrder(() => editFile(this.app, WORDS, (list) => addWord(list, word)));
		new Notice('Word saved.');
	}

	async saveLink(text: string): Promise<void> {
		const url = urlsIn(text)[0];
		if (!url) {
			throw new Error('There is no web address in it.');
		}
		await this.inOrder(() => editFile(this.app, LINKS, (list) => addLink(list, url)));
		new Notice('Link saved.');
		void this.fetchLinks();
	}

	/** Everything the Kobo needs to know about the articles you are reading. */
	async inbox(): Promise<InboxArticle[]> {
		const positions = await this.positions();
		const articles: InboxArticle[] = [];
		for (const file of this.app.vault.getMarkdownFiles()) {
			const url = this.urlOf(file);
			if (url === null || this.folderOf(file) !== 'Inbox') {
				continue;
			}
			const { note, entries } = await this.highlightsOf(url);
			articles.push({
				file,
				url,
				title: this.text(file, 'title') || file.basename,
				author: this.text(file, 'author'),
				site: this.text(file, 'site'),
				note,
				highlights: entries.map(({ text, context, note }) => ({ text, context, note })),
				position: positions[url] ?? null,
			});
		}
		return articles;
	}

	/** A property as plain text, with a list in one line and links as their name. */
	private text(file: TFile, name: string): string {
		const value = this.property(file, name);
		return (Array.isArray(value) ? value : [value])
			.filter((item) => typeof item === 'string' || typeof item === 'number')
			.map((item) => String(item).replace(/^\[\[(?:.*\|)?(.*)\]\]$/, '$1'))
			.join(', ');
	}

	// Positions

	async positionOf(url: string): Promise<Position | null> {
		return (await this.positions())[url] ?? null;
	}

	private async positions(): Promise<Record<string, Position>> {
		const { adapter } = this.app.vault;
		return (await adapter.exists(PROGRESS)) ? parsePositions(await adapter.read(PROGRESS)) : {};
	}

	private changePositions(change: (positions: Record<string, Position>) => void): Promise<void> {
		return this.inOrder(() =>
			editFile(this.app, PROGRESS, (text) => {
				const positions = parsePositions(text);
				const before = JSON.stringify(positions);
				change(positions);
				return JSON.stringify(positions) === before
					? text
					: `${JSON.stringify(positions, null, '\t')}\n`;
			}),
		);
	}

	// Links

	/** Makes articles of the links in Links.md. A link leaves the list only as an article. */
	private async fetchLinks(): Promise<void> {
		if (this.isFetching) {
			return;
		}
		this.isFetching = true;
		try {
			const tried = new Set<string>();
			while (navigator.onLine) {
				// Read again each time: links can be added meanwhile.
				const url = openLinks(await this.linksText(), Platform.isDesktop).find(
					(link) => !tried.has(link),
				);
				if (url === undefined) {
					break;
				}
				tried.add(url);
				const change = (await this.fetchArticle(url))
					? (list: string) => removeLink(list, url)
					: (list: string) => markLink(list, url, Platform.isDesktop ? BY_HAND : FOR_MAC);
				await this.inOrder(() => editFile(this.app, LINKS, change));
			}
		} catch (error) {
			this.try('fetch the links', Promise.reject(error as Error));
		} finally {
			this.isFetching = false;
		}
	}

	private async linksText(): Promise<string> {
		const { adapter } = this.app.vault;
		return (await adapter.exists(LINKS)) ? adapter.read(LINKS) : '';
	}

	/** True when the link is an article now, or already was. */
	private async fetchArticle(link: string): Promise<boolean> {
		if (await this.isSaved(cleanUrl(link))) {
			return true;
		}
		const page = await fetchPage(link);
		if (!page) {
			return false;
		}
		if (await this.isSaved(page.url)) {
			return true;
		}
		const { fileNameOf, noteOf } = await import('./page');
		const path = await freePath(this.app, `${ROOT}/Later`, fileNameOf(page.title));
		await this.app.vault.create(path, noteOf(page));
		new Notice(`Saved for later: ${page.title}`);
		return true;
	}

	/** Saving an article again brings it back from the archive. */
	private async isSaved(url: string): Promise<boolean> {
		const file = this.article(url);
		if (file && this.folderOf(file) === 'Archive') {
			await this.moveFile(file, 'Later');
		}
		return file !== null;
	}
}

function folderOfPath(path: string): Folder | null {
	return FOLDERS.find((folder) => path.startsWith(`${ROOT}/${folder}/`)) ?? null;
}

/** A broken file starts again. Only the positions are lost. */
function parsePositions(text: string): Record<string, Position> {
	try {
		return (JSON.parse(text) ?? {}) as Record<string, Position>;
	} catch {
		return {};
	}
}
