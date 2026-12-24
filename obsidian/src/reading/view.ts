/**
 * What you see of an article: reading mode, the position, the colors and the
 * buttons. Nothing here changes the article itself.
 */
import {
	App,
	MarkdownPostProcessorContext,
	MarkdownView,
	Notice,
	Plugin,
	TFile,
	WorkspaceLeaf,
	debounce,
	editorInfoField,
	editorLivePreviewField,
	Keymap,
	setIcon,
} from 'obsidian';
import { RangeSetBuilder } from '@codemirror/state';
import {
	Decoration,
	DecorationSet,
	EditorView,
	ViewPlugin,
	ViewUpdate,
	WidgetType,
} from '@codemirror/view';
import type { Reading } from './index';
import { Entry, Highlight, Passage, findEntry, parseHighlights } from './highlights';
import { MARK_CLASS, PageText, paint } from './passage';
import { keepWebLinks } from './safe';
import { NoteModal, SelectionBar } from './selection';

const MODE_TRIES = 50;
const MODE_RETRY_MS = 20;
const PAINT_DELAY_MS = 50;
const SCROLL_SETTLE_MS = 300;
const SAVE_DELAY_MS = 3000;
const FLASH_MS = 2000;

// The renderer of reading mode is not in the public API. It has the blocks of
// the whole note, also those that are not on screen.
declare module 'obsidian' {
	interface MarkdownPreviewView {
		renderer?: {
			sections: { el: HTMLElement; rendered: boolean; start?: { line: number } }[];
			onRendered(callback: () => void): void;
		};
	}

	interface Vault {
		getConfig?(name: string): unknown;
	}
}

interface Mode {
	mode?: unknown;
	source?: unknown;
}

/** What Dots knows about a tab. */
interface Tab {
	file: TFile;
	/** The mode of the tab outside the articles. */
	mode: Mode;
	/** Set when the tab shows an article. */
	article: {
		url: string;
		progress: number;
		/** The time of the position it is at, to know a newer one. Null until it is placed. */
		at: number | null;
		/** A hidden tab cannot scroll: it goes to its position when you see it. */
		isWaiting: boolean;
		scrolledAt: string | null;
	} | null;
}

export class ReadingView {
	private readonly app: App;
	private readonly tabs = new Map<WorkspaceLeaf, Tab>();
	/** The highlight to go to when its article is on screen. */
	private target: { file: TFile; passage: Passage } | null = null;

	/** The buttons that open the drawing on an article. */
	private readonly buttons = new Map<MarkdownView, HTMLElement>();

	/** The highlights that are colored now, to leave alone what is right already. */
	private painted = new WeakMap<MarkdownView, string>();

	private readonly paintSoon = debounce(() => void this.paintAll(), PAINT_DELAY_MS, true);
	private readonly saveSoon = debounce(() => this.savePositions(), SAVE_DELAY_MS, true);

	constructor(private readonly reading: Reading) {
		this.app = reading.app;
	}

	start(plugin: Plugin): void {
		const { workspace } = this.app;
		const update = () => this.update();
		plugin.registerEvent(workspace.on('file-open', update));
		plugin.registerEvent(workspace.on('layout-change', update));
		plugin.registerEvent(workspace.on('active-leaf-change', update));
		plugin.registerDomEvent(
			document,
			'scroll',
			debounce(() => this.notePositions(), SCROLL_SETTLE_MS, true),
			{ capture: true, passive: true },
		);
		plugin.register(() => void this.savePositions());
		// The phone stops the app soon after you leave it.
		plugin.registerDomEvent(document, 'visibilitychange', () => void this.savePositions());
		plugin.registerEvent(
			workspace.on('quit', (tasks) => tasks.addPromise(this.savePositions())),
		);
		plugin.register(() => this.buttons.forEach((button) => button.remove()));

		plugin.registerMarkdownPostProcessor((el, context) => this.onRender(el, context));
		plugin.registerEditorExtension(this.backLinks());
		new SelectionBar((range) => this.selected(range), [
			{ name: 'Highlight', icon: 'highlighter', run: (at) => this.highlight(at) },
			{ name: 'Add note', icon: 'message-square', run: (at) => void this.addNote(at) },
			{
				name: 'Save word',
				icon: 'book-a',
				run: ({ passage }) => this.reading.try('save the word', this.reading.saveWord(passage.text)),
			},
		]).start(plugin);
		update();
	}

	/** Looks again at every tab, after an article or its highlights changed. */
	update(): void {
		void this.savePositions();
		const leaves = new Set<WorkspaceLeaf>();
		this.app.workspace.iterateAllLeaves((leaf) => {
			leaves.add(leaf);
			this.updateTab(leaf);
			this.updateButton(leaf);
		});
		for (const leaf of this.tabs.keys()) {
			if (!leaves.has(leaf)) {
				this.tabs.delete(leaf);
			}
		}
		this.paintSoon();
	}

	/**
	 * An article opens in reading mode, once: you can switch it by hand until
	 * you leave it. Any other note gets the mode back that the tab had.
	 */
	private updateTab(leaf: WorkspaceLeaf): void {
		const { view } = leaf;
		if (!(view instanceof MarkdownView) || !view.file) {
			return;
		}
		const { file } = view;
		const before = this.tabs.get(leaf);
		const url = this.reading.urlOf(file);
		if (url === null) {
			const mode = before?.article ? before.mode : modeOf(leaf);
			this.tabs.set(leaf, { file, mode, article: null });
			if (before?.article) {
				void setMode(leaf, file, mode);
			}
			return;
		}
		if (before?.article && before.file === file) {
			if (before.article.isWaiting) {
				void this.place(leaf, view, file, url);
			}
			return;
		}
		this.tabs.set(leaf, {
			file,
			mode: before?.mode ?? { mode: this.app.vault.getConfig?.('defaultViewMode') ?? 'source' },
			article: { url, progress: 0, at: null, isWaiting: false, scrolledAt: null },
		});
		void this.openAtPosition(leaf, view, file, url);
	}

	private updateButton(leaf: WorkspaceLeaf): void {
		const tab = this.tabs.get(leaf);
		const { view } = leaf;
		if (!tab || !(view instanceof MarkdownView)) {
			return;
		}
		const drawing = tab.article && this.reading.drawing(tab.file);
		this.buttons.get(view)?.remove();
		this.buttons.delete(view);
		if (drawing) {
			const open = (event: MouseEvent) =>
				void this.app.workspace.getLeaf(Keymap.isModEvent(event) || 'tab').openFile(drawing);
			this.buttons.set(view, view.addAction('pencil-line', 'Open drawing', open));
		}
	}

	private async openAtPosition(
		leaf: WorkspaceLeaf,
		view: MarkdownView,
		file: TFile,
		url: string,
	): Promise<void> {
		const goesToHighlight = this.target?.file === file;
		await setMode(leaf, file, { mode: 'preview' });
		await this.place(leaf, view, file, url, goesToHighlight);
	}

	/** After the file with the positions changed: the articles that are open go to a newer one. */
	showPositions(): void {
		for (const [leaf, { file, article }] of this.tabs) {
			if (article && leaf.view instanceof MarkdownView) {
				void this.place(leaf, leaf.view, file, article.url);
			}
		}
	}

	/** The one place that moves an article to its position. */
	private async place(
		leaf: WorkspaceLeaf,
		view: MarkdownView,
		file: TFile,
		url: string,
		goesToHighlight = false,
	): Promise<void> {
		await new Promise<void>((done) => view.previewMode.renderer?.onRendered(done));
		// Read as late as possible: the file can change meanwhile.
		const position = (await this.reading.positions())[url];
		const article = this.tabs.get(leaf)?.article;
		if (view.file !== file || !article) {
			return;
		}
		article.isWaiting = !view.previewMode.containerEl.isShown();
		if (article.isWaiting) {
			return;
		}
		// You may be scrolling right now, and that is the most recent position.
		this.notePositions();
		const at = position ? Date.parse(position.at) : 0;
		if (article.at === null && (goesToHighlight || view.previewMode.getScroll())) {
			// A link to a heading or the back button already scrolled.
			article.at = Date.now();
		} else if (article.at === null || at > article.at) {
			if (position) {
				view.setEphemeralState({ scroll: position.progress * lineCount(view) });
			}
			article.at = at;
		} else {
			return;
		}
		article.progress = progressOf(view) ?? position?.progress ?? 0;
	}

	private notePositions(): void {
		for (const [leaf, { file, article }] of this.tabs) {
			const { view } = leaf;
			if (
				!article ||
				article.at === null ||
				!(view instanceof MarkdownView) ||
				view.file !== file ||
				view.getMode() !== 'preview'
			) {
				continue;
			}
			const progress = progressOf(view);
			if (progress !== null && Math.abs(progress - article.progress) > 0.001) {
				article.progress = progress;
				article.at = Date.now();
				article.scrolledAt = new Date(article.at).toISOString();
				// Another tab with the same article stays where it is.
				for (const { article: other } of this.tabs.values()) {
					if (other?.url === article.url && other.at !== null) {
						other.at = article.at;
					}
				}
				this.saveSoon();
			}
		}
	}

	async savePositions(): Promise<void> {
		for (const { article } of this.tabs.values()) {
			if (!article?.scrolledAt) {
				continue;
			}
			const at = article.scrolledAt;
			article.scrolledAt = null;
			await this.reading.setProgress(article.url, article.progress, at);
		}
	}

	private articleViews(): { view: MarkdownView; url: string }[] {
		return [...this.tabs].flatMap(([{ view }, { file, article }]) =>
			article && view instanceof MarkdownView && view.file === file
				? [{ view, url: article.url }]
				: [],
		);
	}

	private onRender(el: HTMLElement, context: MarkdownPostProcessorContext): void {
		const file = this.app.vault.getFileByPath(context.sourcePath);
		if (file && this.reading.urlOf(file) !== null) {
			keepWebLinks(el);
			this.painted = new WeakMap();
			this.paintSoon();
			return;
		}
		const url = file && this.reading.highlightsUrlOf(file);
		const info = url ? context.getSectionInfo(el) : null;
		const quote = el.querySelector<HTMLElement>(':scope > blockquote');
		if (!url || !info || !quote) {
			return;
		}
		const entry = parseHighlights(info.text).find(
			({ line }) => info.lineStart <= line && line <= info.lineEnd,
		);
		if (entry) {
			(quote.querySelector(':scope > p:last-child') ?? quote).appendChild(
				this.backLink(url, entry),
			);
		}
	}

	private async paintAll(): Promise<void> {
		for (const { view, url } of this.articleViews()) {
			const highlights = await this.reading.highlightsOf(url);
			const sections = view.previewMode.renderer?.sections ?? [];
			// A long article renders in steps. The last one comes here again.
			if (sections.length === 0 || sections.some(({ rendered }) => !rendered)) {
				continue;
			}
			const state = JSON.stringify([url, highlights]);
			if (this.painted.get(view) !== state) {
				this.painted.set(view, state);
				paint(sections.map(({ el }) => el), highlights, (el, highlight) =>
					this.fillIcon(el, url, highlight),
				);
			}
			this.goToTarget(view, highlights);
		}
	}

	private fillIcon(el: HTMLElement, url: string, highlight: Highlight): void {
		setIcon(el, highlight.note ? 'message-square-text' : 'highlighter');
		el.toggleClass('has-note', highlight.note !== '');
		el.ariaLabel = 'Open highlight';
		el.addEventListener('click', (event) => {
			event.preventDefault();
			event.stopPropagation();
			this.reading.try('open the highlight', this.openHighlight(url, highlight, event));
		});
	}

	/** From the article to the highlights file. */
	private async openHighlight(url: string, highlight: Passage, event: MouseEvent): Promise<void> {
		const file = this.reading.highlightsFile(url);
		const entry = findEntry(await this.reading.highlightsOf(url), highlight);
		if (!file || !entry) {
			throw new Error('It is no longer in the highlights file.');
		}
		const leaf = this.app.workspace.getLeaf(Keymap.isModEvent(event));
		await leaf.openFile(file, {
			state: this.tabs.get(leaf)?.mode as Record<string, unknown>,
			eState: { line: entry.line },
		});
	}

	/** From the highlights file to the article. */
	private async showInArticle(url: string, passage: Passage, event: MouseEvent): Promise<void> {
		const file = this.reading.article(url);
		if (!file) {
			throw new Error('The article is no longer there.');
		}
		this.target = { file, passage };
		const leaf = this.app.workspace.getLeaf(Keymap.isModEvent(event));
		await leaf.openFile(file, { state: { mode: 'preview' } });
		this.paintSoon();
	}

	private goToTarget(view: MarkdownView, highlights: Highlight[]): void {
		if (!this.target || view.file !== this.target.file) {
			return;
		}
		const { passage } = this.target;
		this.target = null;
		const sections = view.previewMode.renderer?.sections ?? [];
		const index = highlights.findIndex((known) => known === findEntry(highlights, passage));
		const marks = `mark.${MARK_CLASS}[data-highlights~="${index}"]`;
		const section = sections.find(({ el }) => el.querySelector(marks));
		if (!section) {
			new Notice('This passage is not in the article.');
			return;
		}
		// Puts the block on screen first, because blocks far away are taken out of the page.
		view.previewMode.applyScroll(section.start?.line ?? 0);
		section.el.querySelector(marks)?.scrollIntoView({ block: 'center' });
		const pieces = view.containerEl.querySelectorAll(marks);
		pieces.forEach((piece) => piece.addClass('is-target'));
		window.setTimeout(
			() => pieces.forEach((piece) => piece.removeClass('is-target')),
			FLASH_MS,
		);
	}

	private backLink(url: string, passage: Passage): HTMLElement {
		const link = createEl('button', {
			cls: 'dots-show-in-article',
			attr: { type: 'button' },
		});
		setIcon(link.createSpan(), 'locate');
		link.createSpan({ text: 'Show in article' });
		link.addEventListener('click', (event) => {
			event.preventDefault();
			event.stopPropagation();
			this.reading.try('show the article', this.showInArticle(url, passage, event));
		});
		return link;
	}

	/** The same link after each passage while you edit the highlights file. */
	private backLinks() {
		const build = (editor: EditorView): DecorationSet => {
			const { state } = editor;
			const file = state.field(editorInfoField, false)?.file;
			const url = file && this.reading.highlightsUrlOf(file);
			const builder = new RangeSetBuilder<Decoration>();
			if (url && state.field(editorLivePreviewField, false)) {
				for (const entry of parseHighlights(state.doc.toString())) {
					const at = state.doc.line(entry.lastLine + 1).to;
					const widget = new BackLinkWidget(entry, () => this.backLink(url, entry));
					builder.add(at, at, Decoration.widget({ widget, side: 1 }));
				}
			}
			return builder.finish();
		};
		return ViewPlugin.define(
			(editor) => ({
				decorations: build(editor),
				update(change: ViewUpdate) {
					const switched =
						change.startState.field(editorLivePreviewField, false) !==
						change.state.field(editorLivePreviewField, false);
					if (change.docChanged || switched) {
						this.decorations = build(change.view);
					}
				},
			}),
			{ decorations: (value) => value.decorations },
		);
	}

	private selected(range: Range): { url: string; passage: Passage } | null {
		const article = this.articleViews().find(
			({ view }) =>
				view.getMode() === 'preview' &&
				view.previewMode.containerEl.contains(range.startContainer),
		);
		const blocks = article?.view.previewMode.renderer?.sections
			.map(({ el }) => el)
			.filter((el) => el.isConnected && range.intersectsNode(el));
		if (!article || !blocks) {
			return null;
		}
		const page = new PageText(blocks);
		const span = page.spanOf(range);
		return (
			span && {
				url: article.url,
				passage: { text: page.passage(span), context: page.context(span) },
			}
		);
	}

	private highlight({ url, passage }: { url: string; passage: Passage }): void {
		this.reading.try('highlight', this.reading.highlight(url, { ...passage, note: '' }));
	}

	private async addNote({ url, passage }: { url: string; passage: Passage }): Promise<void> {
		const known = findEntry<Entry>(await this.reading.highlightsOf(url), passage);
		const was = known?.note ?? '';
		new NoteModal(this.app, passage.text, was, (note) => {
			this.reading.try('save the note', this.reading.highlight(url, { ...passage, note }, [was]));
		}).open();
	}
}

class BackLinkWidget extends WidgetType {
	constructor(
		private readonly passage: Passage,
		private readonly make: () => HTMLElement,
	) {
		super();
	}

	eq(other: BackLinkWidget): boolean {
		return (
			other.passage.text === this.passage.text && other.passage.context === this.passage.context
		);
	}

	toDOM(): HTMLElement {
		return this.make();
	}

	ignoreEvent(): boolean {
		return true;
	}
}

function modeOf(leaf: WorkspaceLeaf): Mode {
	const { mode, source } = leaf.getViewState().state ?? {};
	return { mode, source };
}

/** A tab that is still opening its note ignores a change, so this tries again. */
async function setMode(leaf: WorkspaceLeaf, file: TFile, mode: Mode): Promise<void> {
	const isDone = () => {
		const { state } = leaf.getViewState();
		return state?.file !== file.path || state.mode === mode.mode;
	};
	for (let i = 0; i < MODE_TRIES && !isDone(); i++) {
		const state = leaf.getViewState();
		await leaf.setViewState({ ...state, state: { ...state.state, ...mode } });
		if (!isDone()) {
			await sleep(MODE_RETRY_MS);
		}
	}
}

function lineCount(view: MarkdownView): number {
	return view.getViewData().split('\n').length;
}

/** Null when the tab is hidden: the app knows no scroll then, and 0 would be the start. */
function progressOf(view: MarkdownView): number | null {
	const scroll = view.previewMode.getScroll() as number | null;
	return scroll === null ? null : Math.min(1, scroll / lineCount(view));
}
