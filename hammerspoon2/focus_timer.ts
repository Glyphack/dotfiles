import { Tasks } from "./tasks";

const SETTINGS_KEY = "focusTimer.session";
const LAST_KEY = "focusTimer.last";
const OPEN = "/usr/bin/open";
const OBSIDIAN = "md.obsidian";
const START_SOUND = "Blow";
const END_SOUND = "Glass";
const MAX_TITLE_LENGTH = 30;
const ALERT_SECONDS = 2;
const END_MESSAGE_SECONDS = 5;
// A session that ended longer ago than this, such as during sleep, is cleared
// without a sound.
const LATE_SECONDS = 30;

// The values of a focus link. They are text when they come from the link.
export interface FocusParams {
	title?: string;
	minutes?: string | number;
	start?: string | number;
	vault?: string;
}

// The values Obsidian needs to find a session in the log.
export interface LinkParams {
	vault?: string;
	title: string;
	planned: number;
	start: number;
	end: number;
	paused?: number;
	at: number;
	background?: number;
}

interface SavedSession {
	title: string;
	vault?: string;
	planned: number;
	start: number;
	endsAt: number;
	pausedAt?: number;
}

function epochSeconds(): number {
	return Math.floor(Date.now() / 1000);
}

function twoDigits(value: number): string {
	return String(value).padStart(2, "0");
}

// Returns null when value is not a whole number.
function toInteger(value: string | number | undefined): number | null {
	if (value === undefined || String(value).trim() === "") {
		return null;
	}
	const number = Number(value);
	return Number.isInteger(number) ? number : null;
}

// One focus session. Times are in seconds since the epoch. start is when the
// current stretch of focus began, so it moves forward on every resume. pausedAt
// is only set while the session is paused. vault is not set when the session is
// not logged in Obsidian.
export class Session {
	title: string;
	vault?: string;
	planned: number;
	start: number;
	endsAt: number;
	pausedAt?: number;

	constructor(saved: SavedSession) {
		this.title = saved.title;
		this.vault = saved.vault;
		this.planned = saved.planned;
		this.start = saved.start;
		this.endsAt = saved.endsAt;
		this.pausedAt = saved.pausedAt;
	}

	// Returns null when the link has no usable title, minutes or start.
	static fromParams(params: FocusParams): Session | null {
		const minutes = toInteger(params.minutes);
		const start = toInteger(params.start);
		if (params.title === undefined || minutes === null || minutes <= 0 || start === null) {
			return null;
		}
		return new Session({
			title: params.title,
			vault: params.vault,
			planned: minutes,
			start,
			endsAt: start + minutes * 60,
		});
	}

	isPaused(): boolean {
		return this.pausedAt !== undefined;
	}

	secondsLeft(now: number): number {
		return Math.max(0, this.endsAt - (this.pausedAt ?? now));
	}

	isOver(now: number): boolean {
		return this.secondsLeft(now) === 0;
	}

	pause(now: number): void {
		this.pausedAt = now;
	}

	resume(now: number): void {
		if (this.pausedAt === undefined) {
			return;
		}
		this.start = now;
		this.endsAt = now + this.endsAt - this.pausedAt;
		this.pausedAt = undefined;
	}

	shortTitle(): string {
		const characters = Array.from(this.title);
		if (characters.length <= MAX_TITLE_LENGTH) {
			return this.title;
		}
		return characters.slice(0, MAX_TITLE_LENGTH - 1).join("") + "…";
	}

	label(now: number): string {
		const left = this.secondsLeft(now);
		const label = `${this.shortTitle()}  ${twoDigits(Math.floor(left / 60))}:${twoDigits(left % 60)}`;
		return this.isPaused() ? `${label} paused` : label;
	}

	linkParams(now: number): LinkParams {
		return {
			vault: this.vault,
			title: this.title,
			planned: this.planned,
			start: this.start,
			end: this.endsAt,
			paused: this.pausedAt,
			at: now,
		};
	}
}

// Shows the running focus session as a countdown in the menubar. These links
// control it:
//   hammerspoon2://focus-start?title=...&minutes=...&start=...&vault=...
//   hammerspoon2://focus-continue resumes the paused session, or starts the last
//   session again when none is paused.
// With a vault, Obsidian is told about every pause, resume and early stop
// through obsidian://dots-*-focus links. Without one nothing is logged.
export class FocusTimer {
	session: Session | null = null;
	menubar: HSMenuBarItem | null = null;
	ticker: HSTimer | null = null;

	start(): this {
		hs.urlevent.bind("focus-start", (_, params) => this.begin(params));
		hs.urlevent.bind("focus-continue", () => this.continue());

		const saved: SavedSession | null = hs.userdefaults.get(SETTINGS_KEY);
		if (saved) {
			this.session = new Session(saved);
			this.show();
		}
		return this;
	}

	begin(params: FocusParams): void {
		const session = Session.fromParams(params);
		if (!session) {
			hs.ui.alert("The focus link has no title, minutes or start").duration(ALERT_SECONDS).show();
			return;
		}
		this.stop();
		this.session = session;
		hs.userdefaults.set(LAST_KEY, params);
		this.enterFocus();
	}

	continue(): void {
		if (this.session?.isPaused()) {
			this.resume();
			return;
		}
		const last: FocusParams | null = hs.userdefaults.get(LAST_KEY);
		if (!last) {
			hs.ui.alert("No focus session to continue").duration(ALERT_SECONDS).show();
			return;
		}
		last.start = epochSeconds();
		this.begin(last);
	}

	pause(): void {
		const now = epochSeconds();
		const session = this.session;
		if (!session || session.isPaused() || session.isOver(now)) {
			return;
		}
		this.tellObsidian("pause", session.linkParams(now));
		session.pause(now);
		this.save();
		this.show();
	}

	resume(): void {
		const session = this.session;
		if (!session) {
			return;
		}
		const now = epochSeconds();
		session.resume(now);
		this.tellObsidian("resume", session.linkParams(now));
		this.enterFocus();
	}

	stop(): void {
		const now = epochSeconds();
		const session = this.session;
		if (!session) {
			return;
		}
		if (!session.isOver(now)) {
			this.tellObsidian("stop", session.linkParams(now));
		}
		this.clear();
	}

	enterFocus(): void {
		this.save();
		this.show();
		this.play(START_SOUND);
	}

	finish(now: number): void {
		const session = this.session;
		this.clear();
		if (!session || now - session.endsAt > LATE_SECONDS) {
			return;
		}
		this.play(END_SOUND);
		hs.ui.alert(`${session.title}\nTime is up`).duration(END_MESSAGE_SECONDS).show();
	}

	save(): void {
		hs.userdefaults.set(SETTINGS_KEY, { ...this.session });
	}

	clear(): void {
		this.session = null;
		hs.userdefaults.clear(SETTINGS_KEY);
		this.ticker?.stop();
		this.ticker = null;
		this.menubar?.destroy();
		this.menubar = null;
	}

	show(): void {
		if (!this.menubar) {
			this.menubar = hs.menubar.create();
			this.menubar.setMenu(() => this.menu());
			this.ticker = hs.timer.doEvery(1, () => this.tick());
		}
		this.tick();
	}

	tick(): void {
		const now = epochSeconds();
		if (!this.session || !this.menubar) {
			return;
		}
		if (this.session.isOver(now)) {
			this.finish(now);
			return;
		}
		this.menubar.title = this.session.label(now);
	}

	menu(): HSMenuItem[] {
		const session = this.session;
		if (!session) {
			return [];
		}
		const paused = session.isPaused();
		const at = new Date((session.pausedAt ?? session.endsAt) * 1000);
		const time = `${twoDigits(at.getHours())}:${twoDigits(at.getMinutes())}`;
		return [
			{ title: session.title, disabled: true },
			{ title: (paused ? "Paused at " : "Ends at ") + time, disabled: true },
			{ title: "-" },
			paused ? { title: "Resume", fn: () => this.resume() } : { title: "Pause", fn: () => this.pause() },
			{ title: "Stop", fn: () => this.stop() },
		];
	}

	play(name: string): void {
		hs.sound.named(name)?.play();
	}

	// Opens Obsidian behind the current app. It hides itself again when it was not
	// the app in front.
	tellObsidian(action: string, params: LinkParams): void {
		if (params.vault === undefined) {
			return;
		}
		if (hs.application.frontmost()?.bundleID !== OBSIDIAN) {
			params.background = 1;
		}
		const query: string[] = [];
		for (const [key, value] of Object.entries(params)) {
			if (value !== undefined) {
				query.push(`${key}=${hs.http.encodeForQuery(String(value))}`);
			}
		}
		const url = `obsidian://dots-${action}-focus?${query.join("&")}`;
		Tasks.run({ path: OPEN, args: ["-g", url] }, (result) => {
			if (!result.ok) {
				hs.ui.alert(`Obsidian did not log the ${action}`).duration(ALERT_SECONDS).show();
			}
		});
	}
}
