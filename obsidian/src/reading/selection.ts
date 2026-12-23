/** The buttons that appear when you select text in an article. */
import { App, Modal, Platform, Plugin, Setting, debounce, setIcon } from 'obsidian';

const BAR_CLASS = 'dots-selection-bar';
/** The selection changes all the time while you drag. */
const SETTLE_MS = 200;
const GAP_PX = 8;
/** Room for the handles of a selection made by touch. */
const TOUCH_GAP_PX = 28;
/** The phone puts its own menu above the selection, or below it when it starts this near the top. */
const NEAR_TOP_PX = 120;
const PHONE_MENU_PX = 60;

export interface SelectionAction<T> {
	name: string;
	icon: string;
	run: (selected: T) => void;
}

/**
 * `read` tells what is selected, or null when it is nothing to act on. That
 * answer is kept with the buttons, so they still work when a tap on them
 * clears the selection.
 */
export class SelectionBar<T> {
	private bar: HTMLElement | null = null;

	constructor(
		private readonly read: (range: Range) => T | null,
		private readonly actions: SelectionAction<T>[],
	) {}

	start(plugin: Plugin): void {
		const update = debounce(() => this.update(), SETTLE_MS, true);
		plugin.registerDomEvent(document, 'selectionchange', update);
		// The buttons would stay behind while the text moves.
		plugin.registerDomEvent(document, 'scroll', update, { capture: true, passive: true });
		plugin.register(() => this.hide());
	}

	private update(): void {
		const selection = document.getSelection();
		const range = selection && !selection.isCollapsed ? selection.getRangeAt(0) : null;
		const selected = range && this.read(range);
		this.hide();
		if (range && selected !== null) {
			this.show(range, selected);
		}
	}

	private hide(): void {
		this.bar?.remove();
		this.bar = null;
	}

	private show(range: Range, selected: T): void {
		const bar = document.body.createDiv(BAR_CLASS);
		this.bar = bar;
		for (const { name, icon, run } of this.actions) {
			const button = bar.createEl('button', { attr: { type: 'button' } });
			setIcon(button.createSpan(), icon);
			button.createSpan({ text: name });
			const press = (event: Event) => {
				event.preventDefault();
				this.hide();
				document.getSelection()?.removeAllRanges();
				run(selected);
			};
			button.addEventListener('click', press);
			// Comes before the click, and preventing it leaves the click out.
			button.addEventListener('touchend', press);
		}
		// A press must not take the selection away before the button is used.
		bar.addEventListener('mousedown', (event) => event.preventDefault());
		this.place(bar, range.getBoundingClientRect());
	}

	private place(bar: HTMLElement, selection: DOMRect): void {
		const touchGap =
			TOUCH_GAP_PX + (selection.top < NEAR_TOP_PX ? PHONE_MENU_PX : 0);
		const gap = Platform.isMobile ? touchGap : GAP_PX;
		const center = selection.left + (selection.width - bar.offsetWidth) / 2;
		const maxLeft = window.innerWidth - bar.offsetWidth - GAP_PX;
		// The style keeps it above the bottom of the screen for a long selection.
		bar.setCssProps({
			'--dots-left': `${Math.max(GAP_PX, Math.min(center, maxLeft))}px`,
			'--dots-top': `${selection.bottom + gap}px`,
		});
	}
}

export class NoteModal extends Modal {
	constructor(
		app: App,
		private readonly passage: string,
		private note: string,
		private readonly onSubmit: (note: string) => void,
	) {
		super(app);
	}

	onOpen(): void {
		this.setTitle('Add note');
		this.modalEl.addClass('dots-log-modal', 'dots-form');
		this.contentEl.createEl('blockquote', { cls: 'dots-note-passage', text: this.passage });
		new Setting(this.contentEl).setClass('dots-log-message').addTextArea((text) => {
			text.setValue(this.note).onChange((value) => (this.note = value));
			text.inputEl.rows = 5;
			text.inputEl.addEventListener('keydown', (event) => {
				if (event.key === 'Enter' && (event.metaKey || event.ctrlKey)) {
					event.preventDefault();
					this.submit();
				}
			});
			text.inputEl.focus();
		});
		new Setting(this.contentEl).addButton((button) =>
			button
				.setButtonText('Save')
				.setCta()
				.onClick(() => this.submit()),
		);
	}

	onClose(): void {
		this.contentEl.empty();
	}

	private submit(): void {
		this.close();
		this.onSubmit(this.note);
	}
}
