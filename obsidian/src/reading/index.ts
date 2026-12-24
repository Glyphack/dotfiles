/**
 * The reading list: articles are notes in Reading/Later, Inbox and Archive
 * with the address of the page as `source`. The folder is the status and the
 * source is the ID. Reading and highlighting never change an article.
 */
import {
	App,
	FrontMatterCache,
	Menu,
	Notice,
	Platform,
	Plugin,
	TAbstractFile,
	TFile,
	debounce,
} from 'obsidian';
import { editFile, ensureFolder, freePath } from '../vault';
import { Double, TidyModal } from './tidy';
import { drawingKey, subjectOf } from './drawings';
import { fetchPage } from './fetch';
import {
	Entry,
	Highlight,
	addDrawing,
	addHighlight,
	newHighlightsFile,
	parseHighlights,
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
const BOOKS = 'Clippings';
/** The time of each drawing that Dots has shown, on this device. */
const DRAWINGS_SEEN = 'dots-drawings-seen';
const WORDS = `${ROOT}/Words.md`;
const LINKS = `${ROOT}/Links.md`;
const PROGRESS = `${ROOT}/progress.json`;
const BASE = `${ROOT}/Reading.base`;
/** You may still be typing in Links.md. */
const FETCH_DELAY_MS = 5000;
const INDEX_TRIES = 120;
const INDEX_RETRY_MS = 500;

export type Folder = (typeof FOLDERS)[number];

export interface Position {
	/** From 0 to 1. */
	progress: number;
	/** ISO time. */
	at: string;
}

export class Reading {
	readonly app: App;
	private readonly view: ReadingView;
	private queue: Promise<unknown> = Promise.resolve();
	private isFetching = false;
	/**
	 * The properties of each note as they were last. After every change the app
	 * has none until it has read the note again, and then an article or its
	 * highlights would seem to be gone.
	 */
	private readonly properties = new WeakMap<TFile, FrontMatterCache | undefined>();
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
			callback: () => this.try('tidy', this.tidy()),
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
					this.try('clean the source', this.inOrder(() => this.cleanSource(file)));
				}
				if (this.drawingOf(file) !== null) {
					this.try('show the drawing', this.showDrawing(file));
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
		this.plugin.registerEvent(
			vault.on('delete', () => this.view.update()),
		);
		// The program that syncs with the Kobo writes in these files too.
		const onChanged = (file: TAbstractFile) => {
			if (file.path === LINKS) {
				this.fetchSoon();
			}
			if (file.path === PROGRESS) {
				this.view.showPositions();
			}
		};
		this.plugin.registerEvent(vault.on('modify', onChanged));
		this.plugin.registerEvent(vault.on('create', onChanged));
		this.plugin.registerDomEvent(window, 'online', () => this.fetchSoon());
		this.view.start(this.plugin);
		void this.fetchLinks();
		this.try('show the drawings', this.showDrawings());
	}

	/**
	 * Obsidian reads the properties of the notes a while after it opens. Before
	 * that no note is an article.
	 */
	private async whenIndexed(): Promise<void> {
		const { metadataCache, vault } = this.app;
		const isIndexed = () =>
			vault
				.getMarkdownFiles()
				.filter(({ path }) => path.startsWith(`${ROOT}/`) || path.startsWith(`${BOOKS}/`))
				.every((file) => metadataCache.getFileCache(file) !== null);
		for (let i = 0; !isIndexed(); i++) {
			if (i === INDEX_TRIES) {
				throw new Error('Obsidian has not read all notes yet.');
			}
			await sleep(INDEX_RETRY_MS);
		}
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

	/** With more than one note of an article: the one you are reading, else the one to read, the oldest first. */
	article(url: string): TFile | null {
		const files = this.app.vault.getMarkdownFiles().filter((file) => this.urlOf(file) === url);
		const place = (file: TFile) => ['Inbox', 'Later', 'Archive'].indexOf(this.folderOf(file)!);
		files.sort(
			(a, b) =>
				place(a) - place(b) || a.stat.ctime - b.stat.ctime || (a.path < b.path ? -1 : 1),
		);
		return files[0] ?? null;
	}

	private property(file: TFile, name: string): unknown {
		const cache = this.app.metadataCache.getFileCache(file);
		if (cache) {
			this.properties.set(file, cache.frontmatter);
		}
		return this.properties.get(file)?.[name];
	}

	private address(file: TFile, property: string): string | null {
		const value = this.property(file, property);
		return typeof value === 'string' && parseUrl(value) ? cleanUrl(value) : null;
	}

	/** Takes the tracking out of the source. Writes nothing when it is clean. */
	private async cleanSource(file: TFile): Promise<void> {
		const url = this.urlOf(file);
		if (
			url !== null &&
			this.property(file, 'source') !== url &&
			this.app.vault.getFileByPath(file.path) === file
		) {
			await this.app.fileManager.processFrontMatter(file, (properties) => {
				(properties as Record<string, unknown>).source = url;
			});
		}
	}

	/** Only this command removes notes, and only the ones you saw and confirmed. */
	private async tidy(): Promise<void> {
		await this.whenIndexed();
		const doubles: Double[] = [];
		for (const copy of this.app.vault.getMarkdownFiles()) {
			const url = this.urlOf(copy);
			const kept = url !== null && this.article(url);
			if (kept && kept !== copy) {
				doubles.push({ kept, copy });
			}
		}
		if (doubles.length === 0) {
			new Notice('No article is saved twice.');
			return;
		}
		new TidyModal(this.app, doubles, () => this.try('tidy', this.removeDoubles(doubles))).open();
	}

	private async removeDoubles(doubles: Double[]): Promise<void> {
		const { adapter } = this.app.vault;
		let removed = 0;
		for (const { kept, copy } of doubles) {
			// Another device may have moved or removed one since.
			if ((await adapter.exists(kept.path)) && (await adapter.exists(copy.path))) {
				await this.app.fileManager.trashFile(copy);
				removed++;
			}
		}
		new Notice(`${removed} moved to the trash.`);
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
		if (url && this.folderOf(file) === 'Archive' && folderOfPath(oldPath) !== 'Archive') {
			this.app.workspace
				.getLeavesOfType('markdown')
				.filter((leaf) => leaf.getViewState().state?.file === file.path)
				.forEach((leaf) => leaf.detach());
			await this.changePositions((positions) => delete positions[url]);
		}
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
			this.app.vault.getMarkdownFiles().find((file) => this.highlightsUrlOf(file) === url) ?? null
		);
	}

	async highlightsOf(url: string): Promise<Entry[]> {
		const file = this.highlightsFile(url);
		return parseHighlights(file ? await this.app.vault.cachedRead(file) : '');
	}

	private changeHighlights(url: string, change: (text: string) => string): Promise<void> {
		return this.inOrder(async () => {
			let file = this.highlightsFile(url);
			if (!file) {
				// Right after the app opens, or when iCloud just brought the file.
				await this.whenIndexed();
				file = this.highlightsFile(url);
			}
			if (file) {
				return editFile(this.app, file.path, change);
			}
			const article = this.article(url);
			const name = article?.basename ?? parseUrl(url)?.host ?? 'Article';
			const link = article && this.app.metadataCache.fileToLinktext(article, HIGHLIGHTS);
			const properties = { highlights_of: url, ...(link && { article: `[[${link}]]` }) };
			const empty = newHighlightsFile(
				Object.entries(properties)
					.map(([key, value]) => `${key}: ${JSON.stringify(value)}`)
					.join('\n'),
			);
			await ensureFolder(this.app, HIGHLIGHTS);
			const path = await freePath(this.app, HIGHLIGHTS, `${name}-highlights`);
			this.newFiles.set(url, await this.app.vault.create(path, change(empty)));
		});
	}

	/** `known` are the notes the sender knew: another note in the file stays. */
	highlight(url: string, highlight: Highlight, known?: string[]): Promise<void> {
		return this.changeHighlights(url, (text) => addHighlight(text, highlight, known));
	}

	// Drawings. kobo-draw writes one file for each book on the Kobo, with the
	// title of the book, and for an article also its `link`.

	/** What a drawing is about. Null when the file is not a drawing of a book. */
	private drawingOf(file: TFile): string | null {
		return this.property(file, 'kobodraw-id')
			? subjectOf(this.property(file, 'link'), this.property(file, 'book'))
			: null;
	}

	/** What a drawing on this article can be about, the surest first. */
	private drawingSubjects(article: TFile): string[] {
		const url = this.urlOf(article);
		return url === null ? [] : [url, drawingKey(this.text(article, 'title') || article.basename)];
	}

	/** The drawing on an article, to open it. */
	drawing(article: TFile): TFile | null {
		const files = this.app.vault.getMarkdownFiles();
		return (
			this.drawingSubjects(article)
				.map((subject) => files.find((file) => this.drawingOf(file) === subject))
				.find((file) => file) ?? null
		);
	}

	/** Those that changed while Obsidian was closed. */
	private async showDrawings(): Promise<void> {
		await this.whenIndexed();
		for (const file of this.app.vault.getMarkdownFiles()) {
			await this.showDrawing(file);
		}
	}

	/**
	 * Puts a drawing at the top of the highlights of its article or book, once
	 * for each change. One you take out of the highlights stays out until then.
	 */
	private async showDrawing(drawing: TFile): Promise<void> {
		const subject = this.drawingOf(drawing);
		const seen = (this.app.loadLocalStorage(DRAWINGS_SEEN) ?? {}) as Record<string, number>;
		if (!subject || seen[drawing.path] === drawing.stat.mtime) {
			return;
		}
		this.app.saveLocalStorage(DRAWINGS_SEEN, { ...seen, [drawing.path]: drawing.stat.mtime });
		const show = (folder: string) => (text: string) =>
			addDrawing(text, this.app.metadataCache.fileToLinktext(drawing, folder));
		for (const file of this.app.vault.getMarkdownFiles()) {
			const url = this.urlOf(file);
			if (url !== null && this.drawingSubjects(file).includes(subject)) {
				await this.changeHighlights(url, show(HIGHLIGHTS));
			} else if (file.path.startsWith(`${BOOKS}/`) && drawingKey(this.text(file, 'book')) === subject) {
				await this.inOrder(() => editFile(this.app, file.path, show(BOOKS)));
			}
		}
	}

	/** The most recent position wins. An archived article has none. */
	async setProgress(url: string, progress: number, at: string): Promise<void> {
		const article = this.article(url);
		if (article && this.folderOf(article) === 'Archive') {
			return;
		}
		await this.changePositions((positions) => {
			const known = positions[url];
			if (!known || !(Date.parse(known.at) >= Date.parse(at))) {
				positions[url] = { progress: Math.round(progress * 10000) / 10000, at };
			}
		});
	}

	async saveWord(word: string): Promise<void> {
		await this.inOrder(() => editFile(this.app, WORDS, (list) => addWord(list, word)));
		new Notice('Word saved.');
	}

	/** Puts the web address in a text on the list and starts to fetch it, unless it is saved. */
	async saveLink(text: string): Promise<void> {
		const url = urlsIn(text)[0];
		if (!url) {
			throw new Error('There is no web address in it.');
		}
		if (!(await this.isSaved(cleanUrl(url)))) {
			await this.inOrder(() => editFile(this.app, LINKS, (list) => addLink(list, url)));
			void this.fetchLinks();
		}
		new Notice('Link saved.');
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

	async positions(): Promise<Record<string, Position>> {
		const { adapter } = this.app.vault;
		return (await adapter.exists(PROGRESS)) ? parsePositions(await adapter.read(PROGRESS)) : {};
	}

	private async changePositions(
		change: (positions: Record<string, Position>) => void,
	): Promise<void> {
		await this.inOrder(() =>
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
				const edit = (change: (list: string) => string) =>
					this.inOrder(() => editFile(this.app, LINKS, change));
				// Before the page is read: when the app gets stuck on it, that happens once.
				let marked: Promise<void> | undefined;
				const mark = () =>
					(marked ??= edit((list) => markLink(list, url, Platform.isDesktop ? BY_HAND : FOR_MAC)));
				await ((await this.fetchArticle(url, mark)) ? edit((list) => removeLink(list, url)) : mark());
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
	private async fetchArticle(link: string, beforeRead: () => Promise<void>): Promise<boolean> {
		if (await this.isSaved(cleanUrl(link))) {
			return true;
		}
		const page = await fetchPage(link, beforeRead);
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
