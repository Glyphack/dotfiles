export const TIME_ERROR = 'Start time must be a time like 09:30 or 0930.';

const TIME_PATTERN = /^(\d{1,2}):?(\d{2})$/;
// Log lines may use a 24-hour clock or a 12-hour clock with AM or PM.
const STAMP = String.raw`\d{1,2}:\d{2}(?:\s*[AP]M)?`;
const STAMP_PARTS = /^(\d{1,2}):(\d{2})(?:\s*([AP]M))?$/i;

export interface ClockTime {
	hour: number;
	minute: number;
}

export function parseTime(text: string): ClockTime | null {
	const match = TIME_PATTERN.exec(text.trim());
	if (!match) {
		return null;
	}
	const hour = Number(match[1]);
	const minute = Number(match[2]);
	if (hour > 23 || minute > 59) {
		return null;
	}
	return { hour, minute };
}

export function parseStamp(text: string): ClockTime | null {
	const match = STAMP_PARTS.exec(text.trim());
	if (!match) {
		return null;
	}
	const hour = Number(match[1]);
	const minute = Number(match[2]);
	const period = match[3]?.toUpperCase();
	if (!period) {
		return { hour, minute };
	}
	return { hour: (hour % 12) + (period === 'PM' ? 12 : 0), minute };
}

// One line of the log. startText and endText keep the clock style of the line.
export class LogLine {
	constructor(
		private readonly startText: string,
		private readonly endText: string | null,
		public readonly message: string,
	) {}

	static at(message: string, start: Date, end: Date | null): LogLine {
		return new LogLine(formatTime(start), end && formatTime(end), message);
	}

	static fromInput(input: LogInput, now: Date): LogLine {
		const message = input.place ? `${input.message} place: ${input.place}` : input.message;
		if (!input.from) {
			return LogLine.at(message, now, null);
		}
		const time = parseTime(input.from);
		if (time === null) {
			throw new Error(TIME_ERROR);
		}
		return LogLine.at(message, applyTime(now, time), now);
	}

	static parse(line: string): LogLine | null {
		const match = LOG_LINE_PARTS.exec(line.trim());
		if (!match) {
			return null;
		}
		return new LogLine(match[1] ?? '', match[2] ?? null, match[3] ?? '');
	}

	get isOpen(): boolean {
		return this.endText === null;
	}

	get minutes(): number {
		const start = parseStamp(this.startText);
		const end = parseStamp(this.endText ?? '');
		if (start === null || end === null) {
			return 0;
		}
		const elapsed = minutesOfDay(end) - minutesOfDay(start);
		return elapsed < 0 ? elapsed + 24 * 60 : elapsed;
	}

	startsAt(time: ClockTime): boolean {
		return isSameTime(parseStamp(this.startText), time);
	}

	withEnd(end: Date): LogLine {
		return new LogLine(this.startText, formatTime(end), this.message);
	}

	withNote(note: string): LogLine {
		return new LogLine(this.startText, this.endText, `${this.message} (${note})`);
	}

	format(): string {
		const range = this.endText === null ? '' : `-${this.endText}`;
		return `${this.startText}${range} > ${this.message}`;
	}
}

export interface LogInput {
	message: string;
	place: string;
	from: string;
}

const LOG_SEPARATOR = '***';
const DATE_HEADER = /^# (?:\[\[)?\d{4}-\d{2}-\d{2}(?:\]\])?$/;
const LOG_LINE_PARTS = new RegExp(`^(${STAMP})(?:-(${STAMP}))? > (.*)$`, 'i');

export interface PlacedLine {
	index: number;
	line: LogLine;
}

export class WeeklyLog {
	private readonly lines: string[];

	constructor(content: string) {
		this.lines = content.split('\n');
		if (this.lines[this.lines.length - 1] === '') {
			this.lines.pop();
		}
	}

	insert(dateHeader: string, entry: LogLine): void {
		const headerIdx = this.findSection(dateHeader);
		if (headerIdx === null) {
			this.createSection(dateHeader, entry);
			return;
		}

		const sectionEnd = this.findSectionEnd(headerIdx);
		let insertAt = sectionEnd;
		while (insertAt > headerIdx + 1 && this.lines[insertAt - 1]?.trim() === '') {
			insertAt--;
		}
		if (this.hasSeparator(headerIdx, sectionEnd)) {
			const lastLog = this.entries(dateHeader).pop();
			this.lines.splice(lastLog ? lastLog.index + 1 : insertAt, 0, entry.format());
			return;
		}
		this.lines.splice(insertAt, 0, '', LOG_SEPARATOR, '', entry.format());
	}

	// The log lines of a day, each with its position in the note.
	entries(dateHeader: string): PlacedLine[] {
		const headerIdx = this.findSection(dateHeader);
		if (headerIdx === null) {
			return [];
		}
		const sectionEnd = this.findSectionEnd(headerIdx);
		const entries: PlacedLine[] = [];
		for (let index = headerIdx + 1; index < sectionEnd; index++) {
			const line = LogLine.parse(this.lines[index] ?? '');
			if (line !== null) {
				entries.push({ index, line });
			}
		}
		return entries;
	}

	replace(index: number, line: LogLine): void {
		this.lines[index] = line.format();
	}

	remove(index: number): void {
		this.lines.splice(index, 1);
	}

	toString(): string {
		return this.lines.join('\n') + '\n';
	}

	private createSection(dateHeader: string, entry: LogLine): void {
		const section = [dateHeader, '', LOG_SEPARATOR, '', entry.format(), ''];
		const firstDateIdx = this.lines.findIndex((line) => DATE_HEADER.test(line.trim()));
		if (firstDateIdx === -1) {
			this.lines.push('', ...section);
			return;
		}
		this.lines.splice(firstDateIdx, 0, ...section);
	}

	private findSection(header: string): number | null {
		const plain = header.replace('[[', '').replace(']]', '');
		const idx = this.lines.findIndex((line) => {
			const trimmed = line.trim();
			return trimmed === header || trimmed === plain;
		});
		return idx === -1 ? null : idx;
	}

	private hasSeparator(from: number, to: number): boolean {
		return this.lines
			.slice(from + 1, to)
			.some((line) => line.trim() === LOG_SEPARATOR);
	}

	private findSectionEnd(headerIdx: number): number {
		const next = this.lines.findIndex((line, i) => i > headerIdx && line.startsWith('# '));
		return next === -1 ? this.lines.length : next;
	}
}

export function clockTime(date: Date): ClockTime {
	return { hour: date.getHours(), minute: date.getMinutes() };
}

function minutesOfDay(time: ClockTime): number {
	return time.hour * 60 + time.minute;
}

function isSameTime(a: ClockTime | null, b: ClockTime): boolean {
	return a !== null && a.hour === b.hour && a.minute === b.minute;
}

function formatTime(date: Date): string {
	const hours = String(date.getHours()).padStart(2, '0');
	const minutes = String(date.getMinutes()).padStart(2, '0');
	return `${hours}:${minutes}`;
}

function applyTime(now: Date, time: ClockTime): Date {
	const start = new Date(now);
	start.setHours(time.hour, time.minute, 0, 0);
	return start;
}
