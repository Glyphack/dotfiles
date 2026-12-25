import { FOCUS_TAG, parseFocusLabel } from './focus-log';
import { LogLine } from './log';
import type { ScheduledNotification } from './ntfy';

export const CATEGORIES = ['Writing', 'Programming', 'Work', 'Reading', 'AFK', 'Break', 'Track'];
const FALLBACK_CATEGORY = 'Focus';
export const DEFAULT_DURATION_MIN = 30;
export const DURATION_ERROR = 'Duration must be a positive whole number of minutes.';

export const CONTINUE_TIMER_URL = 'hammerspoon2://focus-continue';

function epochSeconds(date: Date): number {
	return Math.floor(date.getTime() / 1000);
}

// The id of the reminder for the stretch of focus that began at start.
export function reminderId(start: Date): string {
	return `focus-${epochSeconds(start)}`;
}

// The category is accepted in any letter case.
export function focusTitle(category: string, message: string): string {
	const wanted = category.toLowerCase();
	const goal = CATEGORIES.find((name) => name.toLowerCase() === wanted) ?? FALLBACK_CATEGORY;
	return message ? `${goal}: ${message}` : goal;
}

// One unbroken stretch of focus.
export class FocusStretch {
	constructor(
		public readonly title: string,
		public readonly start: Date,
		public readonly end: Date,
	) {}

	static fromNow(title: string, minutes: number): FocusStretch {
		const now = new Date();
		return new FocusStretch(title, now, new Date(now.getTime() + minutes * 60_000));
	}

	logEntry(): LogLine {
		return LogLine.at(`${FOCUS_TAG} ${this.title}`, this.start, this.end);
	}

	reminder(): ScheduledNotification {
		const { goal, message } = parseFocusLabel(this.title);
		return {
			id: reminderId(this.start),
			title: goal,
			body: message ? `Time is up: ${message}` : 'Time is up',
			at: epochSeconds(this.end),
		};
	}

	// The link that starts the countdown. The vault is where the timer reports
	// pauses and early stops.
	timerUrl(minutes: number, vault: string): string {
		const params = [
			`title=${encodeURIComponent(this.title)}`,
			`minutes=${minutes}`,
			`start=${epochSeconds(this.start)}`,
			`vault=${encodeURIComponent(vault)}`,
		];
		return `hammerspoon2://focus-start?${params.join('&')}`;
	}
}

export function parseDuration(raw: string): number | null {
	const minutes = Number(raw.trim() || DEFAULT_DURATION_MIN);
	return Number.isInteger(minutes) && minutes > 0 ? minutes : null;
}
