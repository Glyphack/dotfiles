import { App, TFile } from 'obsidian';
import { LogLine, WeeklyLog } from './log';
import { dayHeader, weeklyStamp } from './dates';
import { ensureFolder, insertTemplate } from './vault';

const WEEKLY_FOLDER = 'Weekly';
const WEEKLY_TEMPLATE = 'Templates/Weekly Note Template.md';

export class WeeklyNote {
	constructor(private readonly app: App) {}

	async ensure(): Promise<TFile> {
		await ensureFolder(this.app, WEEKLY_FOLDER);
		const existing = this.find(new Date());
		if (existing) {
			return existing;
		}

		// The core templates plugin inserts into the active editor,
		// so a new note must be opened before applying the template.
		const note = await this.app.vault.create(weeklyPath(new Date()), '');
		await this.app.workspace.getLeaf().openFile(note);
		await insertTemplate(this.app, WEEKLY_TEMPLATE);
		return note;
	}

	async open(): Promise<void> {
		await this.app.workspace.getLeaf().openFile(await this.ensure());
	}

	async content(): Promise<string | null> {
		const file = this.find(new Date());
		return file && this.app.vault.read(file);
	}

	// Changes the log of a day. Returns false, and leaves the note alone, when
	// the note does not exist or change returns false.
	async updateDay(
		day: Date,
		change: (log: WeeklyLog, header: string) => boolean,
	): Promise<boolean> {
		const file = this.find(day);
		if (!file) {
			return false;
		}
		let changed = false;
		await this.app.vault.process(file, (data) => {
			const note = new WeeklyLog(data);
			changed = change(note, dayHeader(day));
			return changed ? note.toString() : data;
		});
		return changed;
	}

	async append(entry: LogLine): Promise<void> {
		await this.ensure();
		await this.updateDay(new Date(), (log, header) => {
			log.insert(header, entry);
			return true;
		});
	}

	private find(day: Date): TFile | null {
		return this.app.vault.getFileByPath(weeklyPath(day));
	}
}

function weeklyPath(day: Date): string {
	return `${WEEKLY_FOLDER}/${weeklyStamp(day)}.md`;
}
