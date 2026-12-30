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
	getFrontMatterInfo,
	parseFrontMatterStringArray,
	parseFrontMatterTags,
	parseYaml,
} from 'obsidian';
import { editFile, ensureFolder, freePath } from '../vault';
import {
	Entry,
	Highlight,
	Passage,
	addDrawing,
	addHighlight,
	drawingKey,
	newHighlightsFile,
	parseHighlights,
} from './highlights';
import { LINKS, Links, cleanUrl, parseUrl, urlsIn, withoutDataview } from './links';
import { collapse, comparable } from './passage';
import { unwrapWikilinks } from '../sync';
import { ReadingView } from './view';

const ROOT = 'Reading';
const FOLDERS = ['Later', 'Inbox', 'Archive'] as const;
const HIGHLIGHTS = `${ROOT}/Highlights`;
const BOOKS = 'Clippings';
const DRAWINGS_SEEN = 'dots-drawings-seen';
const WORDS = `${ROOT}/Words.md`;
const PROGRESS = `${ROOT}/Progress.md`;
const FAVORITE_TAG = '#favorite';
const INDEX_TRIES = 120;
const INDEX_RETRY_MS = 500;

type Folder = (typeof FOLDERS)[number];

interface Position {
	progress: number;
	at: string;
}

export interface Favorite {
	title: string;
	url: string;
	authors: string[];
}

export class Reading {
	readonly app: App;
	readonly links: Links;
	private readonly view: ReadingView;
	private queue: Promise<unknown> = Promise.resolve();
	// The app has no properties for a moment after each change, and then an article
	// would seem to be gone.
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
		// The share menu of the phone. Not in the public API.
		this.plugin.registerEvent(
			workspace.on('receive-text-menu' as 'url-menu', addItem),
		);
		workspace.onLayoutReady(() => this.watch());
	}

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

	// Before the layout is ready every file in the vault is announced as new.
	private watch(): void {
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

	// Obsidian reads the properties of the notes a while after it opens.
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

	inOrder<T>(change: () => Promise<T>): Promise<T> {
		const result = this.queue.then(change);
		this.queue = result.catch(() => undefined);
		return result;
	}

	urlOf(file: TFile): string | null {
		return folderOf(file.path) === null ? null : this.address(file, 'source');
	}

	article(url: string): TFile | null {
		const files = this.app.vault.getMarkdownFiles().filter((file) => this.urlOf(file) === url);
		const place = (file: TFile) => ['Inbox', 'Later', 'Archive'].indexOf(folderOf(file.path)!);
		files.sort((a, b) => place(a) - place(b) || a.stat.ctime - b.stat.ctime);
		return files[0] ?? null;
	}

	async favorites(): Promise<Favorite[]> {
		await this.whenIndexed();
		const found: { created: string; favorite: Favorite }[] = [];
		for (const file of this.app.vault.getMarkdownFiles()) {
			const url = this.urlOf(file);
			const properties = this.app.metadataCache.getFileCache(file)?.frontmatter;
			if (url === null || !parseFrontMatterTags(properties)?.includes(FAVORITE_TAG)) {
				continue;
			}
			const authors = parseFrontMatterStringArray(properties, 'author') ?? [];
			found.push({
				created: String(properties?.created),
				favorite: {
					title: collapse(String(properties?.title)),
					url,
					authors: authors.map(unwrapWikilinks),
				},
			});
		}
		found.sort(
			(a, b) =>
				b.created.localeCompare(a.created) || a.favorite.url.localeCompare(b.favorite.url),
		);
		return found.map(({ favorite }) => favorite);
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

	private async cleanSource(file: TFile): Promise<void> {
		const url = this.urlOf(file);
		if (url !== null && this.property(file, 'source') !== url) {
			await this.app.fileManager.processFrontMatter(file, (properties) => {
				(properties as Record<string, unknown>).source = url;
			});
		}
	}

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

	async isSaved(url: string): Promise<boolean> {
		const file = this.article(url);
		if (file && folderOf(file.path) === 'Archive') {
			await this.moveFile(file, 'Later');
		}
		return file !== null;
	}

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

	highlight(url: string, highlight: Highlight, known?: string): Promise<void> {
		return this.changeHighlights(url, (text) => addHighlight(text, highlight, known));
	}

	private drawingOf(file: TFile): string | null {
		return this.property(file, 'kobodraw-id')
			? (this.address(file, 'link') ?? this.drawingKeyOf(file, 'book'))
			: null;
	}

	private drawingKeyOf(file: TFile, property: string): string | null {
		const title = this.property(file, property);
		return typeof title === 'string' && title ? drawingKey(title) : null;
	}

	private drawingSubjects(article: TFile): string[] {
		const url = this.urlOf(article);
		const title = this.drawingKeyOf(article, 'title') ?? drawingKey(article.basename);
		return url === null ? [] : [url, title];
	}

	drawing(article: TFile): TFile | null {
		const files = this.app.vault.getMarkdownFiles();
		return (
			this.drawingSubjects(article)
				.map((subject) => files.find((file) => this.drawingOf(file) === subject))
				.find((file) => file) ?? null
		);
	}

	private async showDrawings(): Promise<void> {
		await this.whenIndexed();
		for (const file of this.app.vault.getMarkdownFiles()) {
			await this.showDrawing(file);
		}
	}

	// One that you take out of the highlights stays out until it changes.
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

	// A word is a highlight too: its sentence is the context, and its meaning the note.
	async saveWord({ text, context }: Passage): Promise<void> {
		const word = collapse(text).replace(/^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$/gu, '');
		const key = (name: string) => comparable(name).toLowerCase();
		await this.inOrder(() =>
			editFile(this.app, WORDS, (list) =>
				!word || parseHighlights(list).some((entry) => key(entry.text) === key(word))
					? list
					: addHighlight(list || '***\n', { text: word, context, note: '' }),
			),
		);
		new Notice('Word saved.');
	}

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
					: `---\n${JSON.stringify({ positions }, null, 2)}\n---\n${text.slice(getFrontMatterInfo(text).contentStart)}`;
			}),
		);
	}
}

function folderOf(path: string): Folder | null {
	return FOLDERS.find((folder) => path.startsWith(`${ROOT}/${folder}/`)) ?? null;
}

function parsePositions(text: string): Record<string, Position> {
	try {
		const properties = parseYaml(getFrontMatterInfo(text).frontmatter) as {
			positions?: Record<string, Position>;
		} | null;
		return properties?.positions ?? {};
	} catch {
		return {};
	}
}
