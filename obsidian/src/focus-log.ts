import { LogLine, PlacedLine, WeeklyLog, clockTime } from './log';

export const FOCUS_TAG = '#focus-session';
const PAUSE = 'Pause';
const STOPPED_NOTE = /\s*\(stopped early, planned (\d+) min\)$/;

// A change to a running focus session, sent by the timer outside Obsidian.
// start is when the current stretch of focus began and end is when it is due.
export interface FocusChange {
	title: string;
	plannedMin: number;
	start: Date;
	end: Date;
	at: Date;
	pausedAt: Date | null;
}

export function parseFocusChange(params: Record<string, string>): FocusChange {
	return {
		title: params.title ?? '',
		plannedMin: Number(params.planned),
		start: parseEpoch(params.start),
		end: parseEpoch(params.end),
		at: parseEpoch(params.at),
		pausedAt: params.paused ? parseEpoch(params.paused) : null,
	};
}

function parseEpoch(seconds: string | undefined): Date {
	return new Date(Number(seconds) * 1000);
}

export interface FocusLabel {
	goal: string;
	message: string;
}

export function parseFocusLabel(title: string): FocusLabel {
	const colonIdx = title.indexOf(':');
	if (colonIdx === -1) {
		return { goal: title.trim(), message: '' };
	}
	return {
		goal: title.slice(0, colonIdx).trim(),
		message: title.slice(colonIdx + 1).trim(),
	};
}

export interface LastFocus {
	title: string;
	minutes: number;
	isPaused: boolean;
}

// The focus sessions of one day. A session has one line for each stretch of
// focus, with a pause line between them.
export class FocusLog {
	constructor(
		private readonly log: WeeklyLog,
		private readonly dateHeader: string,
	) {}

	// Ends the running line and opens a pause line. Returns false when the
	// running line is not in the log.
	pause(change: FocusChange): boolean {
		const focus = this.findFocus(change);
		if (!focus) {
			return false;
		}
		this.log.replace(focus.index, focus.line.withEnd(change.at));
		this.log.insert(this.dateHeader, LogLine.at(PAUSE, change.at, null));
		return true;
	}

	// Ends the open pause line. Returns false when there is none.
	endPause(at: Date): boolean {
		const pause = this.findLast(isOpenPause);
		if (!pause) {
			return false;
		}
		this.log.replace(pause.index, pause.line.withEnd(at));
		return true;
	}

	// Marks the session as stopped early. Returns false when its line is not in
	// the log. The line of a paused session already has its end, so only the open
	// pause line is removed.
	stop(change: FocusChange): boolean {
		const focus = this.findFocus(change);
		if (!focus) {
			return false;
		}
		const line = change.pausedAt ? focus.line : focus.line.withEnd(change.at);
		const note = `stopped early, planned ${change.plannedMin} min`;
		this.log.replace(focus.index, line.withNote(note));
		const pause = change.pausedAt && this.findLast(isOpenPause);
		if (pause) {
			this.log.remove(pause.index);
		}
		return true;
	}

	last(): LastFocus | null {
		const focus = this.findLast((line) => line.message.includes(FOCUS_TAG));
		if (!focus) {
			return null;
		}
		const { message } = focus.line;
		const text = message.slice(message.indexOf(FOCUS_TAG) + FOCUS_TAG.length).trim();
		const title = text.replace(STOPPED_NOTE, '');
		const planned = STOPPED_NOTE.exec(text)?.[1];
		const pause = this.findLast(isOpenPause);
		return {
			title,
			minutes: planned ? Number(planned) : this.sessionMinutes(focus, title),
			isPaused: pause !== undefined && pause.index > focus.index,
		};
	}

	// Adds up the lines of the session that ends with the line last, going back
	// over the pauses between them.
	private sessionMinutes(last: PlacedLine, title: string): number {
		const earlier = this.log
			.entries(this.dateHeader)
			.filter(({ index }) => index < last.index)
			.reverse();
		let minutes = last.line.minutes;
		let afterPause = false;
		for (const { line } of earlier) {
			if (isPause(line)) {
				afterPause = true;
				continue;
			}
			if (!afterPause || !isFocusOf(line, title)) {
				break;
			}
			minutes += line.minutes;
			afterPause = false;
		}
		return minutes;
	}

	private findFocus(change: FocusChange): PlacedLine | undefined {
		const start = clockTime(change.start);
		return this.findLast((line) => isFocusOf(line, change.title) && line.startsAt(start));
	}

	private findLast(matches: (line: LogLine) => boolean): PlacedLine | undefined {
		return this.log
			.entries(this.dateHeader)
			.filter(({ line }) => matches(line))
			.pop();
	}
}

function isPause(line: LogLine): boolean {
	return line.message.trim() === PAUSE;
}

function isOpenPause(line: LogLine): boolean {
	return isPause(line) && line.isOpen;
}

function isFocusOf(line: LogLine, title: string): boolean {
	const message = line.message.trim();
	const wanted = `${FOCUS_TAG} ${title}`;
	return message === wanted || message.startsWith(`${wanted} `);
}
