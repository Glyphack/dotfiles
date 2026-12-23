/** Shows which notes are double. Nothing is removed before you confirm. */
import { App, Modal, Setting, TFile } from 'obsidian';

export interface Double {
	kept: TFile;
	copy: TFile;
}

export class TidyModal extends Modal {
	constructor(
		app: App,
		private readonly doubles: Double[],
		private readonly remove: () => void,
	) {
		super(app);
	}

	onOpen(): void {
		const { contentEl, doubles } = this;
		this.setTitle(`Move ${doubles.length} double ${doubles.length === 1 ? 'note' : 'notes'} to the trash?`);
		contentEl.createEl('p', { text: 'These articles are saved more than once. Highlights stay.' });
		const list = contentEl.createEl('ul');
		for (const { kept, copy } of doubles) {
			const item = list.createEl('li');
			item.createEl('strong', { text: copy.path });
			item.createDiv({ text: `Stays: ${kept.path}` });
		}
		new Setting(contentEl)
			.addButton((button) =>
				button
					.setButtonText('Move to trash')
					.setWarning()
					.onClick(() => {
						this.close();
						this.remove();
					}),
			)
			.addButton((button) => button.setButtonText('Cancel').onClick(() => this.close()));
	}

	onClose(): void {
		this.contentEl.empty();
	}
}
