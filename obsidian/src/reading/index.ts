/**
 * The reading list: articles are notes in Reading/Later, Inbox and Archive
 * with the address of the page as `source`. The folder is the status and the
 * source is the ID. Reading and highlighting never change an article.
 */
import {
	App,
	FrontMatterCache,
	Menu,
	Modal,
	Notice,
	Plugin,
	Setting,
	TAbstractFile,
	TFile,
} from 'obsidian';
import { editFile, ensureFolder, freePath } from '../vault';
import {
	Entry,
	Highlight,
	addDrawing,
	addHighlight,
	drawingKey,
	newHighlightsFile,
	parseHighlights,
} from './highlights';
import { LINKS, Links, cleanUrl, parseUrl, urlsIn, withoutDataview } from './links';
import { collapse } from './passage';
import { ReadingView } from './view';

const ROOT = 'Reading';
const FOLDERS = ['Later', 'Inbox', 'Archive'] as const;
const HIGHLIGHTS = `${ROOT}/Highlights`;
const BOOKS = 'Clippings';
/** The time of each drawing that Dots has shown, on this device. */
const DRAWINGS_SEEN = 'dots-drawings-seen';
const WORDS = `${ROOT}/Words.md`;
const PROGRESS = `${ROOT}/progress.json`;
const INDEX_TRIES = 120;
const INDEX_RETRY_MS = 500;

type Folder = (typeof FOLDERS)[number];

interface Position {
	/** From 0 to 1. */
	progress: number;
	/** ISO time. */
	at: string;
}

/** The three lists with their pictures. */
const BASE = `${ROOT}/Reading.base`;
const BASE_TEXT = `filters:
  and:
    - file.ext == "md"
    - source
properties:
  note.title:
    displayName: Title
  note.site:
    displayName: Site
views:
${FOLDERS.map(
	(folder) => `  - type: cards
    name: ${folder}
    filters:
      and:
        - file.inFolder("${ROOT}/${folder}")
    order:
      - note.title
      - note.site
    sort:
      - property: file.ctime
        direction: DESC
    image: note.image
`,
).join('')}`;

export class Reading {
	readonly app: App;
	readonly links: Links;
	private readonly view: ReadingView;
	private queue: Promise<unknown> = Promise.resolve();
	/**
	 * The properties of each note as they were last. After every change the app
	 * has none until it has read the note again, and then an article or its
	 * highlights would seem to be gone.
	 */
	private readonly properties = new WeakMap<TFile, FrontMatterCache | undefined>();

	constructor(private readonly plugin: Plugin) {
		this.app = plugin.app;
		this.links = new Links(this);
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
						.onClick(() => this.try('save the link', this.links.save(url))),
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
				if (!file || this.urlOf(file) === null || folderOf(file.path) === folder) {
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
			await this.app.vault.create(BASE, BASE_TEXT);
		}
		const { metadataCache, vault } = this.app;
		this.plugin.registerEvent(
			metadataCache.on('changed', (file) => {
				this.try('clean the source', this.cleanSource(file));
				this.try('show the drawing', this.showDrawing(file));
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
		// Also what Web Clipper, Cobble or another device wrote.
		const onChanged = (file: TAbstractFile) => {
			if (file.path.startsWith(`${ROOT}/`) && file.path.endsWith('.md')) {
				this.try('clean the note', editFile(this.app, file.path, withoutDataview));
			}
			if (file.path === LINKS) {
				this.links.fetchSoon();
			}
			if (file.path === PROGRESS) {
				this.view.showPositions();
			}
		};
		this.plugin.registerEvent(vault.on('modify', onChanged));
		this.plugin.registerEvent(vault.on('create', onChanged));
		this.plugin.registerDomEvent(window, 'online', () => this.links.fetchSoon());
		this.view.start(this.plugin);
		this.links.fetch();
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
	inOrder<T>(change: () => Promise<T>): Promise<T> {
		const result = this.queue.then(change);
		this.queue = result.catch(() => undefined);
		return result;
	}

	// Articles

	/** The ID of an article: its clean source. Null when the note is not an article. */
	urlOf(file: TFile): string | null {
		return folderOf(file.path) === null ? null : this.address(file, 'source');
	}

	/** With more than one note of an article: the one you are reading, else the one to read, the oldest first. */
	article(url: string): TFile | null {
		const files = this.app.vault.getMarkdownFiles().filter((file) => this.urlOf(file) === url);
		const place = (file: TFile) => ['Inbox', 'Later', 'Archive'].indexOf(folderOf(file.path)!);
		files.sort((a, b) => place(a) - place(b) || a.stat.ctime - b.stat.ctime);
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
		if (url !== null && this.property(file, 'source') !== url) {
			await this.app.fileManager.processFrontMatter(file, (properties) => {
				(properties as Record<string, unknown>).source = url;
			});
		}
	}

	/** Only this command removes notes, and only the ones you saw and confirmed. */
	private async tidy(): Promise<void> {
		await this.whenIndexed();
		const doubles: { kept: TFile; copy: TFile }[] = [];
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
		const modal = new Modal(this.app);
		modal.setTitle(`Move ${doubles.length} double ${doubles.length === 1 ? 'note' : 'notes'} to the trash?`);
		modal.contentEl.createEl('p', { text: 'These articles are saved more than once. Highlights stay.' });
		const list = modal.contentEl.createEl('ul');
		for (const { kept, copy } of doubles) {
			const item = list.createEl('li');
			item.createEl('strong', { text: copy.path });
			item.createDiv({ text: `Stays: ${kept.path}` });
		}
		new Setting(modal.contentEl)
			.addButton((button) =>
				button
					.setButtonText('Move to trash')
					.setWarning()
					.onClick(() => {
						modal.close();
						this.try('tidy', this.removeDoubles(doubles));
					}),
			)
			.addButton((button) => button.setButtonText('Cancel').onClick(() => modal.close()));
		modal.open();
	}

	private async removeDoubles(doubles: { kept: TFile; copy: TFile }[]): Promise<void> {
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
		const path = await freePath(this.app, `${ROOT}/${folder}`, file.basename);
		await this.app.fileManager.renameFile(file, path);
	}

	/** Saving an article again brings it back from the archive. */
	async isSaved(url: string): Promise<boolean> {
		const file = this.article(url);
		if (file && folderOf(file.path) === 'Archive') {
			await this.moveFile(file, 'Later');
		}
		return file !== null;
	}

	/** Dragging the file is the same as the command. */
	private async onMoved(file: TFile, oldPath: string): Promise<void> {
		const url = this.urlOf(file);
		if (url && folderOf(file.path) === 'Archive' && folderOf(oldPath) !== 'Archive') {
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
				// Right after the app opens, or when the file was only just made.
				await this.whenIndexed();
				file = this.highlightsFile(url);
			}
			if (file) {
				return editFile(this.app, file.path, change);
			}
			const article = this.article(url);
			const name = article?.basename ?? parseUrl(url)?.host ?? 'Article';
			const link = article && this.app.metadataCache.fileToLinktext(article, HIGHLIGHTS);
			await ensureFolder(this.app, HIGHLIGHTS);
			const path = await freePath(this.app, HIGHLIGHTS, `${name}-highlights`);
			await this.app.vault.create(path, change(newHighlightsFile(url, link)));
		});
	}

	/** `known` is the note you saw: another one in the file stays. */
	highlight(url: string, highlight: Highlight, known?: string): Promise<void> {
		return this.changeHighlights(url, (text) => addHighlight(text, highlight, known));
	}

	// Drawings. kobo-draw writes one file for each book on the Kobo, with the
	// title of the book, and for an article also its `link`.

	/**
	 * What a drawing is about: the link to its article, or else what its title
	 * comes to, for a book of your own. Null when the file is not a drawing.
	 */
	private drawingOf(file: TFile): string | null {
		return this.property(file, 'kobodraw-id')
			? (this.address(file, 'link') ?? this.drawingKeyOf(file, 'book'))
			: null;
	}

	/** Null without that property. */
	private drawingKeyOf(file: TFile, property: string): string | null {
		const title = this.property(file, property);
		return typeof title === 'string' && title ? drawingKey(title) : null;
	}

	/** What a drawing on this article can be about, the surest first. */
	private drawingSubjects(article: TFile): string[] {
		const url = this.urlOf(article);
		const title = this.drawingKeyOf(article, 'title') ?? drawingKey(article.basename);
		return url === null ? [] : [url, title];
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
			} else if (file.path.startsWith(`${BOOKS}/`) && this.drawingKeyOf(file, 'book') === subject) {
				await this.inOrder(() => editFile(this.app, file.path, show(BOOKS)));
			}
		}
	}

	/** The most recent position wins. An archived article has none. */
	async setProgress(url: string, progress: number, at: string): Promise<void> {
		const article = this.article(url);
		if (article && folderOf(article.path) === 'Archive') {
			return;
		}
		await this.changePositions((positions) => {
			const known = positions[url];
			if (!known || !(Date.parse(known.at) >= Date.parse(at))) {
				positions[url] = { progress: Math.round(progress * 10000) / 10000, at };
			}
		});
	}

	/** Adds a word on its own line, unless it is there already. */
	async saveWord(selected: string): Promise<void> {
		const word = collapse(selected).replace(/^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$/gu, '');
		await this.inOrder(() =>
			editFile(this.app, WORDS, (list) => {
				const known = list.split('\n').map((line) => line.trim().toLowerCase());
				const gap = list === '' || list.endsWith('\n') ? '' : '\n';
				return !word || known.includes(word.toLowerCase()) ? list : `${list}${gap}${word}\n`;
			}),
		);
		new Notice('Word saved.');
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
}

function folderOf(path: string): Folder | null {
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
