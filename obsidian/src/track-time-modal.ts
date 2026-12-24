import { App, Modal, Notice, Setting } from 'obsidian';
import {
	DEFAULT_DURATION_MIN,
	DURATION_ERROR,
	CATEGORIES,
	FocusStretch,
	focusTitle,
	parseDuration,
} from './track-time';

export class TrackTimeModal extends Modal {
	private category = 'Writing';
	private duration = String(DEFAULT_DURATION_MIN);
	private message = '';
	private preview!: HTMLElement;

	constructor(
		app: App,
		private readonly onSubmit: (title: string, minutes: number) => void,
	) {
		super(app);
	}

	onOpen(): void {
		this.setTitle('Track time');
		this.modalEl.addClass('dots-form');
		const { contentEl } = this;

		new Setting(contentEl).setName('Category').addDropdown((dropdown) => {
			for (const category of CATEGORIES) {
				dropdown.addOption(category, category);
			}
			dropdown.setValue(this.category);
			dropdown.onChange((value) => {
				this.category = value;
				this.renderPreview();
			});
		});

		new Setting(contentEl).setName('Duration (minutes)').addText((text) => {
			text.setPlaceholder(String(DEFAULT_DURATION_MIN));
			text.setValue(this.duration);
			text.onChange((value) => {
				this.duration = value;
				this.renderPreview();
			});
			text.inputEl.inputMode = 'numeric';
		});

		new Setting(contentEl).setName('Message').addText((text) => {
			text.setPlaceholder('What are you focusing on?');
			text.onChange((value) => {
				this.message = value;
				this.renderPreview();
			});
			text.inputEl.addEventListener('keydown', (event) => {
				if (event.key === 'Enter') {
					event.preventDefault();
					this.submit();
				}
			});
			text.inputEl.focus();
		});

		this.preview = contentEl.createDiv({ cls: 'dots-track-time-preview' });

		new Setting(contentEl).addButton((button) => {
			button
				.setButtonText('Start')
				.setCta()
				.onClick(() => this.submit());
		});

		this.renderPreview();
	}

	private get title(): string {
		return focusTitle(this.category, this.message.trim());
	}

	private renderPreview(): void {
		this.preview.empty();
		const duration = parseDuration(this.duration);
		if (duration === null) {
			this.preview.setText('Enter a positive number of minutes.');
			return;
		}

		this.preview.createEl('div', {
			cls: 'dots-track-time-preview-line',
			text: FocusStretch.fromNow(this.title, duration).logEntry().format(),
		});
	}

	private submit(): void {
		const duration = parseDuration(this.duration);
		if (duration === null) {
			new Notice(DURATION_ERROR);
			return;
		}

		this.close();
		this.onSubmit(this.title, duration);
	}
}
