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
const SELECT_DELAY_MS = 200;
const BAR_GAP_PX = 8;
const TOUCH_GAP_PX = 28;
// The phone puts its own menu above the selection, or below it near the top.
const NEAR_TOP_PX = 120;
const PHONE_MENU_PX = 60;

// Not in the public API.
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

interface Tab {
	file: TFile;
	mode: Mode;
	article: {
		url: string;
		progress: number;
		at: number | null;
		// A hidden tab cannot scroll.
		isWaiting: boolean;
		scrolledAt: string | null;
	} | null;
}

interface Selected {
	url: string;
	passage: Passage;
}

export class ReadingView {
	private readonly app: App;
	private readonly tabs = new Map<WorkspaceLeaf, Tab>();
	private target: { file: TFile; passage: Passage } | null = null;

	private readonly buttons = new Map<MarkdownView, HTMLElement>();

	private painted = new WeakMap<MarkdownView, string>();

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
		plugin.registerDomEvent(document, 'scroll', updateBar, { capture: true, passive: true });
		plugin.register(() => this.bar?.remove());
		update();
	}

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

	// Once, so you can still switch the mode by hand.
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

	showPositions(): void {
		for (const [leaf, { file, article }] of this.tabs) {
			if (article && leaf.view instanceof MarkdownView) {
				void this.place(leaf, leaf.view, file, article.url);
			}
		}
	}

	private async place(
		leaf: WorkspaceLeaf,
		view: MarkdownView,
		file: TFile,
		url: string,
		goesToHighlight = false,
	): Promise<void> {
		await new Promise<void>((done) => view.previewMode.renderer?.onRendered(done));
		const position = (await this.reading.positions())[url];
		const article = this.tabs.get(leaf)?.article;
		if (view.file !== file || !article) {
			return;
		}
		article.isWaiting = !view.previewMode.containerEl.isShown();
		if (article.isWaiting) {
			return;
		}
		// You may be scrolling right now.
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
			// An obsidian:// link in a web page can write over your notes.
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
		// Blocks far away are not in the page.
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
		// A press would take the selection away.
		bar.addEventListener('mousedown', (event) => event.preventDefault());

		const touchGap = TOUCH_GAP_PX + (at.top < NEAR_TOP_PX ? PHONE_MENU_PX : 0);
		const gap = Platform.isMobile ? touchGap : BAR_GAP_PX;
		const center = at.left + (at.width - bar.offsetWidth) / 2;
		const maxLeft = window.innerWidth - bar.offsetWidth - BAR_GAP_PX;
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

// A tab that is still opening its note ignores a change.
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

// The app knows no scroll for a hidden tab, and 0 would be the start.
function progressOf(view: MarkdownView): number | null {
	const scroll = view.previewMode.getScroll() as number | null;
	return scroll === null ? null : Math.min(1, scroll / lineCount(view));
}
