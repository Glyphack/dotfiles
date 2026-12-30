import { App, Notice, PluginSettingTab, SecretComponent, Setting } from 'obsidian';
import type DotsPlugin from './main';
import { AUTO_DETECT } from './voice';
import { LANGUAGES, Language } from './voice/models';

export interface DotsSettings {
	hugoContentPath: string;
	autoPublish: boolean;
	ntfyServer: string;
	ntfyTopic: string;
	typewriterMode: boolean;
	typefullySecret: string | null;
	voiceLanguage: string;
}

export const DEFAULT_SETTINGS: DotsSettings = {
	hugoContentPath: '',
	autoPublish: false,
	ntfyServer: 'https://ntfy.sh',
	ntfyTopic: '',
	typewriterMode: false,
	typefullySecret: null,
	voiceLanguage: AUTO_DETECT,
};

export class DotsSettingTab extends PluginSettingTab {
	constructor(
		app: App,
		private readonly plugin: DotsPlugin,
	) {
		super(app, plugin);
	}

	display(): void {
		const { containerEl } = this;
		containerEl.empty();

		new Setting(containerEl)
			.setName('Typewriter mode')
			.setDesc(
				'Keep the line you are typing vertically centered, the way scrolloff=999 works in vim.',
			)
			.addToggle((toggle) =>
				toggle
					.setValue(this.plugin.settings.typewriterMode)
					.onChange(async (value) => {
						await this.plugin.setTypewriterMode(value);
					}),
			);

		new Setting(containerEl)
			.setName('Hugo content path')
			.setDesc(
				'Path to your Hugo content directory. Can start with a tilde for your home folder. Notes with publish: true are exported here as leaf bundles. Desktop only.',
			)
			.addText((text) =>
				text
					.setPlaceholder('~/path/to/site/content')
					.setValue(this.plugin.settings.hugoContentPath)
					.onChange(async (value) => {
						this.plugin.settings.hugoContentPath = value;
						await this.plugin.saveSettings();
					}),
			);

		new Setting(containerEl)
			.setName('Auto publish')
			.setDesc(
				'Publish a note a few seconds after you edit it, without running the command. Only notes with share: true and a dest are touched. Failures show a notice. Desktop only.',
			)
			.addToggle((toggle) =>
				toggle
					.setValue(this.plugin.settings.autoPublish)
					.onChange(async (value) => {
						this.plugin.settings.autoPublish = value;
						await this.plugin.saveSettings();
					}),
			);

		new Setting(containerEl)
			.setName('Ntfy server')
			.setDesc('Base URL of the ntfy server used to send time-tracking reminders.')
			.addText((text) =>
				text
					.setPlaceholder('https://ntfy.sh')
					.setValue(this.plugin.settings.ntfyServer)
					.onChange(async (value) => {
						this.plugin.settings.ntfyServer = value;
						await this.plugin.saveSettings();
					}),
			);

		new Setting(containerEl)
			.setName('Ntfy topic')
			.setDesc(
				'Topic to publish time-tracking reminders to. Leave empty to send no reminder. Anyone who knows the topic can read it, so pick something hard to guess.',
			)
			.addText((text) =>
				text
					.setPlaceholder('Pick a hard-to-guess name')
					.setValue(this.plugin.settings.ntfyTopic)
					.onChange(async (value) => {
						this.plugin.settings.ntfyTopic = value;
						await this.plugin.saveSettings();
					}),
			);

		new Setting(containerEl)
			.setName('Typefully API key')
			.setDesc(
				'Secret that holds your Typefully API key. It is used to send the selection or the note to Typefully as a draft for X.',
			)
			.addComponent((el) =>
				new SecretComponent(this.app, el)
					.setValue(this.plugin.settings.typefullySecret ?? '')
					.onChange(async (value) => {
						this.plugin.settings.typefullySecret = value;
						await this.plugin.saveSettings();
					}),
			);

		this.displayVoiceTyping(containerEl);
	}

	hide(): void {
		this.plugin.voice.files.onChange = () => undefined;
	}

	private displayVoiceTyping(containerEl: HTMLElement): void {
		new Setting(containerEl).setName('Voice typing').setHeading();

		new Setting(containerEl)
			.setName('Language')
			.setDesc('The language you speak. Auto detect chooses one of the languages you downloaded.')
			.addDropdown((dropdown) =>
				dropdown
					.addOption(AUTO_DETECT, 'Auto detect')
					.addOptions(Object.fromEntries(LANGUAGES.map(({ code, name }) => [code, name])))
					.setValue(this.plugin.settings.voiceLanguage)
					.onChange(async (value) => {
						this.plugin.settings.voiceLanguage = value;
						await this.plugin.saveSettings();
					}),
			);

		const languagesEl = containerEl.createDiv();
		const show = () => {
			this.showLanguages(languagesEl).catch((error) => {
				new Notice(`Failed to read the downloads: ${message(error)}`);
			});
		};
		this.plugin.voice.files.onChange = show;
		show();
	}

	private async showLanguages(languagesEl: HTMLElement): Promise<void> {
		const { files } = this.plugin.voice;
		const downloaded = await files.downloaded();
		languagesEl.empty();
		for (const language of LANGUAGES) {
			const percent = files.downloads.get(language);
			const setting = new Setting(languagesEl)
				.setName(language.name)
				.setDesc(`${language.megabytes} MB, kept on this device.`);
			if (downloaded.includes(language)) {
				setting.addButton((button) =>
					button.setButtonText('Delete').onClick(() => this.try('delete', language, files.remove(language))),
				);
				continue;
			}
			setting.addButton((button) =>
				button
					.setButtonText(percent === undefined ? 'Download' : `${percent}%`)
					.setDisabled(percent !== undefined)
					.onClick(() => this.try('download', language, files.download(language))),
			);
		}
	}

	private try(what: string, { name }: Language, work: Promise<void>): void {
		work.catch((error) => {
			new Notice(`Failed to ${what} ${name}: ${message(error)}`);
		});
	}
}

function message(error: unknown): string {
	return error instanceof Error ? error.message : String(error);
}
