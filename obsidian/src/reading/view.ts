/**
 * What you see of an article: reading mode, the position, the colors and the
 * buttons. Nothing here changes the article itself.
 */
import {
	App,
	Keymap,
	MarkdownPostProcessorContext,
	MarkdownView,
	Modal,
	Notice,
	Platform,
	Plugin,
	Setting,
	TFile,
	WorkspaceLeaf,
	debounce,
	editorInfoField,
	editorLivePreviewField,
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
import { Highlight, Passage, findEntry, parseHighlights } from './highlights';
import { MARK_CLASS, PageText, paint } from './passage';

const MODE_TRIES = 50;
const MODE_RETRY_MS = 20;
const PAINT_DELAY_MS = 50;
const SCROLL_SETTLE_MS = 300;
const SAVE_DELAY_MS = 3000;
const FLASH_MS = 2000;
/** The selection changes all the time while you drag. */
const SELECT_DELAY_MS = 200;
const BAR_GAP_PX = 8;
/** Room for the handles of a selection made by touch. */
const TOUCH_GAP_PX = 28;
/** The phone puts its own menu above the selection, or below it when it starts this near the top. */
const NEAR_TOP_PX = 120;
const PHONE_MENU_PX = 60;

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

/** What is selected in an article. */
interface Selected {
	url: string;
	passage: Passage;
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

	/** The buttons at the text that is selected. */
	private bar: HTMLElement | null = null;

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
		const updateBar = debounce(() => this.updateBar(), SELECT_DELAY_MS, true);
		plugin.registerDomEvent(document, 'selectionchange', updateBar);
		// The buttons would stay behind while the text moves.
		plugin.registerDomEvent(document, 'scroll', updateBar, { capture: true, passive: true });
		plugin.register(() => this.bar?.remove());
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
			const { mode: name, source } = leaf.getViewState().state ?? {};
			const mode = before?.article ? before.mode : { mode: name, source };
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
		const goesToHighlight = this.target?.file === file;
		void setMode(leaf, file, { mode: 'preview' }).then(() =>
			this.place(leaf, view, file, url, goesToHighlight),
		);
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
			// The app hands any other address to the computer, and an obsidian://
			// one in a web page can write over your notes.
			el.querySelectorAll('a[href]:not(.internal-link, .tag)').forEach((link) => {
				if (!/^(?:https?:|mailto:|#)/i.test(link.getAttribute('href') ?? '')) {
					link.replaceWith(...Array.from(link.childNodes));
				}
			});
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
		const index = highlights.indexOf(findEntry(highlights, passage)!);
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

	private updateBar(): void {
		this.bar?.remove();
		const selection = document.getSelection();
		const range = selection && !selection.isCollapsed ? selection.getRangeAt(0) : null;
		const selected = range && this.selected(range);
		if (range && selected) {
			this.showBar(range.getBoundingClientRect(), selected);
		}
	}

	private selected(range: Range): Selected | null {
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

	private showBar(at: DOMRect, { url, passage }: Selected): void {
		const bar = document.body.createDiv('dots-selection-bar');
		this.bar = bar;
		const addButton = (name: string, icon: string, run: () => void) => {
			const button = bar.createEl('button', { attr: { type: 'button' } });
			setIcon(button.createSpan(), icon);
			button.createSpan({ text: name });
			const press = (event: Event) => {
				event.preventDefault();
				bar.remove();
				document.getSelection()?.removeAllRanges();
				run();
			};
			button.addEventListener('click', press);
			// Comes before the click, and preventing it leaves the click out.
			button.addEventListener('touchend', press);
		};
		addButton('Highlight', 'highlighter', () =>
			this.reading.try('highlight', this.reading.highlight(url, { ...passage, note: '' })),
		);
		addButton('Add note', 'message-square', () => void this.addNote(url, passage));
		addButton('Save word', 'book-a', () =>
			this.reading.try('save the word', this.reading.saveWord(passage.text)),
		);
		// A press must not take the selection away before the button is used.
		bar.addEventListener('mousedown', (event) => event.preventDefault());

		const touchGap = TOUCH_GAP_PX + (at.top < NEAR_TOP_PX ? PHONE_MENU_PX : 0);
		const gap = Platform.isMobile ? touchGap : BAR_GAP_PX;
		const center = at.left + (at.width - bar.offsetWidth) / 2;
		const maxLeft = window.innerWidth - bar.offsetWidth - BAR_GAP_PX;
		// The style keeps it above the bottom of the screen for a long selection.
		bar.setCssProps({
			'--dots-left': `${Math.max(BAR_GAP_PX, Math.min(center, maxLeft))}px`,
			'--dots-top': `${at.bottom + gap}px`,
		});
	}

	private async addNote(url: string, passage: Passage): Promise<void> {
		const known = findEntry(await this.reading.highlightsOf(url), passage)?.note ?? '';
		new NoteModal(this.app, passage.text, known, (note) => {
			this.reading.try('save the note', this.reading.highlight(url, { ...passage, note }, known));
		}).open();
	}
}

class NoteModal extends Modal {
	constructor(
		app: App,
		private readonly passage: string,
		private note: string,
		private readonly save: (note: string) => void,
	) {
		super(app);
	}

	onOpen(): void {
		this.setTitle('Add note');
		this.modalEl.addClass('dots-log-modal', 'dots-form');
		this.contentEl.createEl('blockquote', { cls: 'dots-note-passage', text: this.passage });
		const submit = () => {
			this.close();
			this.save(this.note);
		};
		new Setting(this.contentEl).setClass('dots-log-message').addTextArea((text) => {
			text.setValue(this.note).onChange((value) => (this.note = value));
			text.inputEl.rows = 5;
			text.inputEl.addEventListener('keydown', (event) => {
				if (event.key === 'Enter' && (event.metaKey || event.ctrlKey)) {
					event.preventDefault();
					submit();
				}
			});
			text.inputEl.focus();
		});
		new Setting(this.contentEl).addButton((button) =>
			button.setButtonText('Save').setCta().onClick(submit),
		);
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
