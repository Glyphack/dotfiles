import {
	FileSystemAdapter,
	Notice,
	ObsidianProtocolData,
	Platform,
	Plugin,
	TFile,
	getFrontMatterInfo,
	requestUrl,
} from 'obsidian';
import { Extension } from '@codemirror/state';
import { LogEntry, LogInput } from './log';
import { LogModal } from './log-modal';
import {
	DURATION_ERROR,
	TrackTimeInput,
	TrackTimeSession,
	parseDuration,
} from './track-time';
import { TrackTimeModal } from './track-time-modal';
import { WeeklyNote } from './weekly-note';
import { lastFocusSession } from './continue-focus';
import { returnToPreviousApp } from './focus';
import { sendScheduledNotification } from './ntfy';
import { dayHeader, todayStamp } from './dates';
import { ensureFolder, ensureNote } from './vault';
import { DEFAULT_SETTINGS, DotsSettings, DotsSettingTab } from './settings';
import { HugoSync } from './hugo-sync';
import { AutoPublisher } from './auto-publish';
import { linkpath } from './sync';
import type { ExifTool } from './image';
import { typewriterScroll } from './typewriter';
import { Typefully } from './typefully';
import { toXText } from './x-post';
import { ZenMode } from './zen';
import { Reading } from './reading';
import type { Account } from './reading/server';

const DAILY_FOLDER = 'Daily';

export default class DotsPlugin extends Plugin {
	settings!: DotsSettings;
	private hugoSync!: HugoSync;
	private autoPublisher!: AutoPublisher;
	private weeklyNote!: WeeklyNote;
	private exiftool: ExifTool | null = null;
	private typewriterExtension: Extension[] = [];
	private zenMode!: ZenMode;
	private reading!: Reading;

	async onload() {
		this.settings = Object.assign(
			{},
			DEFAULT_SETTINGS,
			(await this.loadData()) as Partial<DotsSettings>,
		);
		this.hugoSync = new HugoSync(this.app, () => this.settings, () =>
			this.loadExifTool(),
		);
		this.hugoSync.removeLegacyManifest().catch((error) => {
			console.error(`Failed to remove legacy manifest: ${message(error)}`);
		});
		this.autoPublisher = new AutoPublisher(
			this.hugoSync,
			() => this.settings.autoPublish,
		);
		this.weeklyNote = new WeeklyNote(this.app);
		this.zenMode = new ZenMode(this.app.workspace);
		this.reading = new Reading(this, () => this.readingAccount());
		this.reading.start();
		this.addSettingTab(new DotsSettingTab(this.app, this));

		this.addCommand({
			id: 'open-weekly-note',
			name: 'Open weekly note',
			callback: () => this.openWeeklyNote(),
		});
		this.registerAction('dots-log', 'log', async (params) => {
			if (!params.message) {
				throw new Error('Log message is required.');
			}
			await this.log({
				message: params.message,
				place: params.place ?? '',
				from: params.from ?? '',
			});
		});
		this.registerAction('dots-track-time', 'track time', async (params) => {
			const duration = parseDuration(params.duration ?? '');
			if (duration === null) {
				throw new Error(DURATION_ERROR);
			}
			await this.trackTime({
				category: params.category ?? '',
				duration,
				message: params.message ?? '',
			});
		});
		this.registerAction('dots-continue-focus', 'continue focus', () =>
			this.continueFocus(),
		);
		this.registerAction('dots-read-later', 'save the link', (params) =>
			this.reading.saveLink(params.url ?? ''),
		);
		this.addCommand({
			id: 'log',
			name: 'Log',
			callback: () => {
				new LogModal(this.app, (input) => {
					this.log(input).catch((error) => {
						new Notice(`Failed to log: ${message(error)}`);
					});
				}).open();
			},
		});
		this.addCommand({
			id: 'track-time',
			name: 'Track time',
			callback: () => {
				new TrackTimeModal(this.app, (input) => {
					this.trackTime(input).catch((error) => {
						new Notice(`Failed to track time: ${message(error)}`);
					});
				}).open();
			},
		});
		this.addCommand({
			id: 'continue-focus',
			name: 'Continue focus',
			callback: () => {
				this.continueFocus().catch((error) => {
					new Notice(`Failed to continue focus: ${message(error)}`);
				});
			},
		});
		this.addCommand({
			id: 'publish-notes',
			name: 'Publish notes',
			callback: () => this.syncToHugo(),
		});
		this.addCommand({
			id: 'remove-exif-current',
			name: 'Remove EXIF data',
			callback: () => {
				this.removeExifFromCurrentNote().catch((error) => {
					new Notice(`Failed to remove EXIF data: ${message(error)}`);
				});
			},
		});
		this.addCommand({
			id: 'remove-exif-all',
			name: 'Remove EXIF data from all files',
			callback: () => {
				this.removeExifFromVault().catch((error) => {
					new Notice(`Failed to remove EXIF data: ${message(error)}`);
				});
			},
		});
		this.registerEditorExtension(this.typewriterExtension);
		this.applyTypewriterMode();
		this.addCommand({
			id: 'toggle-typewriter-mode',
			name: 'Toggle typewriter mode',
			callback: () => {
				this.toggleTypewriterMode().catch((error) => {
					new Notice(`Failed to toggle typewriter mode: ${message(error)}`);
				});
			},
		});
		this.addCommand({
			id: 'toggle-zen-mode',
			name: 'Toggle zen mode',
			callback: () => this.zenMode.toggle(),
		});
		this.addCommand({
			id: 'post-to-x',
			name: 'Post to X',
			editorCallback: (editor) => {
				const note = editor.getValue();
				const body = note.slice(getFrontMatterInfo(note).contentStart);
				const text = (editor.getSelection() || body).trim();
				this.postToX(text).catch((error) => {
					new Notice(`Failed to post to X: ${message(error)}`);
				});
			},
		});
		this.addCommand({
			id: 'copy-x-post',
			name: 'Copy X post',
			editorCallback: (editor) => {
				const note = editor.getValue();
				const body = note.slice(getFrontMatterInfo(note).contentStart);
				navigator.clipboard
					.writeText(toXText(body))
					.then(() => new Notice('Copied X post to clipboard.'))
					.catch((error) => {
						new Notice(`Failed to copy X post: ${message(error)}`);
					});
			},
		});
		this.addRibbonIcon('upload-cloud', 'Publish notes', () => this.syncToHugo());
		this.app.workspace.onLayoutReady(async () => {
			this.watchVault();
			try {
				await this.createTodayNote();
			} catch (error) {
				new Notice(`Failed to create today's note: ${message(error)}`);
			}
		});
	}

	onunload() {
		if (this.zenMode.isActive) {
			this.zenMode.exit();
		}
	}

	async saveSettings() {
		await this.saveData(this.settings);
	}

	syncToHugo() {
		if (!Platform.isDesktopApp) {
			new Notice('Publishing notes is only available on desktop.');
			return;
		}
		this.hugoSync.publishAll().catch((error) => {
			new Notice(`Failed to publish notes: ${message(error)}`);
		});
	}

	private secret(id: string | null): string | null {
		return id ? this.app.secretStorage.getSecret(id) : null;
	}

	/** Null when the reading list is not synced. */
	private readingAccount(): Account | null {
		const address = this.settings.readingServer.trim();
		const token = this.secret(this.settings.readingSecret)?.trim();
		return address && token ? { address, token } : null;
	}

	private async postToX(text: string) {
		const key = this.secret(this.settings.typefullySecret);
		if (!key) {
			new Notice('Set the Typefully API key in Dots settings.');
			return;
		}
		if (!text) {
			new Notice('Nothing to post.');
			return;
		}
		await new Typefully(key, requestUrl).createXDraft(text);
		new Notice('Draft for X made in Typefully.');
	}

	// image.ts pulls in node builtins that only exist in the desktop app, so it
	// is loaded on demand instead of at plugin load.
	private async loadExifTool(): Promise<ExifTool> {
		if (!this.exiftool) {
			const { ExifTool } = await import('./image');
			this.exiftool = new ExifTool();
		}
		return this.exiftool;
	}

	private async removeExifFromCurrentNote() {
		const active = this.app.workspace.getActiveFile();
		if (!active) {
			new Notice('No active note.');
			return;
		}
		const embeds = this.app.metadataCache.getFileCache(active)?.embeds ?? [];
		const files: TFile[] = [];
		const seen = new Set<string>();
		for (const embed of embeds) {
			const target = this.app.metadataCache.getFirstLinkpathDest(
				linkpath(embed.link),
				active.path,
			);
			if (!(target instanceof TFile) || target.extension === 'md') {
				continue;
			}
			if (seen.has(target.path)) {
				continue;
			}
			seen.add(target.path);
			files.push(target);
		}
		if (files.length === 0) {
			new Notice('No attachments in the current note.');
			return;
		}
		await this.removeExif(files);
	}

	private async removeExifFromVault() {
		const files = this.app.vault.getFiles().filter((file) => file.extension !== 'md');
		if (files.length === 0) {
			new Notice('No files to check.');
			return;
		}
		await this.removeExif(files);
	}

	private async removeExif(files: TFile[]) {
		const adapter = this.app.vault.adapter;
		if (!Platform.isDesktopApp || !(adapter instanceof FileSystemAdapter)) {
			new Notice('Removing EXIF data is only available on desktop.');
			return;
		}
		new Notice(`Checking ${files.length} files for EXIF data...`);
		const exiftool = await this.loadExifTool();
		const report = await exiftool.removeMetadata(
			files.map((file) => adapter.getFullPath(file.path)),
		);
		new Notice(report.describe());
		if (report.failures.length > 0) {
			console.error('EXIF removal failures:', report.failures);
			const names = report.failures
				.slice(0, 3)
				.map((failure) => failure.path.split('/').pop() ?? failure.path);
			const more = report.failures.length > 3 ? ', ...' : '';
			new Notice(`Could not clean: ${names.join(', ')}${more} (details in console).`);
		}
	}

	private watchVault() {
		this.registerEvent(
			this.app.metadataCache.on('changed', (file) => this.autoPublisher.queue(file)),
		);
		this.registerEvent(
			this.app.vault.on('delete', (file) => this.autoPublisher.queue(file)),
		);
	}

	async openWeeklyNote() {
		await this.weeklyNote.open();
	}

	async setTypewriterMode(enabled: boolean) {
		this.settings.typewriterMode = enabled;
		await this.saveSettings();
		this.applyTypewriterMode();
	}

	async toggleTypewriterMode() {
		await this.setTypewriterMode(!this.settings.typewriterMode);
		new Notice(`Typewriter mode ${this.settings.typewriterMode ? 'on' : 'off'}.`);
	}

	private applyTypewriterMode() {
		this.typewriterExtension.length = 0;
		if (this.settings.typewriterMode) {
			this.typewriterExtension.push(typewriterScroll());
		}
		this.app.workspace.updateOptions();
	}

	async log(input: LogInput) {
		const entry = LogEntry.fromInput(input, new Date());
		await this.weeklyNote.append(entry);
		new Notice('Logged to weekly note.');
	}

	async trackTime(input: TrackTimeInput) {
		const session = new TrackTimeSession(
			input.category,
			input.duration,
			input.message,
			new Date(),
		);
		await this.weeklyNote.append(session.logEntry());
		new Notice(`Tracking ${session.goal} for ${session.durationMin} min.`);
		this.startFocusSession(session);
		await this.scheduleReminder(session);
	}

	private async continueFocus() {
		const content = await this.weeklyNote.content();
		if (content === null) {
			new Notice('No weekly note found.');
			return;
		}
		const session = lastFocusSession(content, dayHeader(new Date()));
		if (session === null) {
			new Notice('No focus session found today.');
			return;
		}
		await this.trackTime(session);
	}

	private registerAction(
		action: string,
		description: string,
		run: (params: ObsidianProtocolData) => Promise<void>,
	) {
		this.registerObsidianProtocolHandler(action, (params) => {
			run(params)
				.then(() => this.returnFocus(params))
				.catch((error) => {
					new Notice(`Failed to ${description}: ${message(error)}`);
				});
		});
	}

	private returnFocus(params: ObsidianProtocolData): void {
		if (params.background === '1') {
			returnToPreviousApp();
		}
	}

	private startFocusSession(session: TrackTimeSession) {
		if (!Platform.isDesktopApp) {
			return;
		}
		const { shell } = require('electron') as {
			shell: {
				openExternal(url: string, options?: { activate?: boolean }): Promise<void>;
			};
		};
		void shell.openExternal(session.raycastUrl());
		void shell.openExternal(session.oneThingUrl(), { activate: false });
	}

	private async scheduleReminder(session: TrackTimeSession) {
		const topic = this.settings.ntfyTopic.trim();
		if (!topic) {
			return;
		}
		try {
			await sendScheduledNotification(
				{ server: this.settings.ntfyServer, topic },
				session.reminder(),
			);
		} catch (error) {
			new Notice(`Failed to schedule reminder: ${message(error)}`);
		}
	}

	async createTodayNote() {
		await ensureFolder(this.app, DAILY_FOLDER);
		await ensureNote(this.app, `${DAILY_FOLDER}/${todayStamp(new Date())}.md`);
	}
}

function message(error: unknown): string {
	return error instanceof Error ? error.message : String(error);
}
