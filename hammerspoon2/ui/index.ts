import { closeConsoleBehind } from "../Spoons/Clay/console";
import { logger } from "../Spoons/Clay/log";
import { onShutdown } from "../Spoons/Clay/on_shutdown";

const SCREEN_MARGIN = 40;
// Share of the screen above the panel.
const TOP_SHARE = 0.2;
const MESSAGE_PORT = "panel";
// Seconds after the start at which the page is loaded, so the first opening is fast.
const PRELOAD_DELAY = 2;
// Seconds to wait for the page before the panel goes on without its answer.
const PAGE_TIMEOUT = 0.25;
// Seconds the other app has to become active before the panel is hidden anyway.
const HIDE_TIMEOUT = 0.3;
// Seconds between two looks at whether the panel before is closed.
const OPEN_INTERVAL = 0.02;
// The folder that has the folder of each panel.
const ROOT = __dirname.replace(/\/[^/]*$/, "");

const log = logger("ui");

export interface PanelSize {
	w: number;
	h: number;
}

export interface Query {
	// text the rows are for, and the number the page gave it
	text: string;
	seq: number;
}

export interface PageMessage {
	type: string;
	[field: string]: unknown;
}

export type Handler = (message: PageMessage) => void;

// The window and app that were active before the panel opened.
export class Origin {
	constructor(
		public window: HSWindow | null,
		public app: HSApplication | null,
	) {}

	static current(): Origin {
		return new Origin(hs.window.focusedWindow(), hs.application.frontmost());
	}

	isInFront(): boolean {
		const front = hs.application.frontmost();
		return front !== null && this.app !== null && front.pid === this.app.pid;
	}

	focus(): void {
		if (this.window?.role) {
			this.window.focus();
			return;
		}
		if (this.app?.isRunning) {
			this.app.activate();
		}
	}
}

function hammerspoonIsInFront(): boolean {
	return hs.application.frontmost()?.pid === hs.appinfo.pid;
}

// Base for a panel that is drawn by a web page and floats over the other apps.
//
// The page is panel.html in the folder with the name of the panel. It has a global
// object with that name too, with the functions open, update, clear and
// reportPaint. It sends "ready" once they can be called and "painted" as the
// answer to reportPaint.
//
// The page is loaded once and kept, so opening only sends the content. Typing only
// reaches it while Hammerspoon is the active app, so the panel makes it active and
// gives the keyboard back to the other app when it closes.
export abstract class Panel {
	// The panel that was opened last.
	private static latest: Panel | null = null;
	// The panel that opens once the latest one is closed.
	private static waiting: Panel | null = null;

	abstract readonly name: string;
	// width and height on a screen that is large enough
	abstract readonly size: PanelSize;
	// functions by type of message from the page
	abstract readonly handlers: Record<string, Handler>;

	webview: UIWebView | null = null;
	window: HSUIWindow | null = null;
	// true once the page can be called
	ready = false;
	visible = false;
	// true once the open panel is at its place on screen
	placed = false;
	// true when the page is painted already, so it can be seen at once
	painted = false;
	// true once the open panel is painted and can be seen
	shown = false;
	// true once the keyboard was asked for, by this panel or by the one it replaced
	asked = false;
	// true while the panel has the keyboard
	focused = false;
	// true while a page that stopped working is replaced by a new one
	replaced = false;
	// true while the window is on screen, also when it is moved aside
	onScreen = false;
	// where the open panel belongs
	frame: { x: number; y: number; w: number; h: number } | null = null;
	query: Query = { text: "", seq: 0 };
	// what to go back to when the panel is closed
	origin: Origin | null = null;
	// running timers by name, stopped when the page is deleted
	timers = new Map<string, HSTimer>();

	constructor() {
		this.startTimer("preload", PRELOAD_DELAY, () => {
			if (!this.webview) {
				this.preload();
			}
		});
		onShutdown(() => this.deletePage());
		hs.application.on("didActivate", (app) => {
			if (app?.pid === hs.appinfo.pid) {
				this.onFocusChange(true);
			}
		});
		hs.application.on("didDeactivate", (app) => {
			if (app?.pid === hs.appinfo.pid) {
				this.onFocusChange(false);
			}
		});
	}

	// Gets the content ready, just before the panel opens.
	abstract prepare(): void;

	// Returns what the page needs to draw the current query.
	abstract state(): unknown;

	// Does the slow work once the panel can be seen.
	opened(): void {}

	// Cuts text to limit characters. Also returns whether something was cut off.
	static cut(text: string, limit: number): [string, boolean] {
		let stop = 0;
		for (let count = 0; count < limit && stop < text.length; count++) {
			// Characters such as emoji take two places in a string.
			stop += text.codePointAt(stop)! > 0xffff ? 2 : 1;
		}
		return [text.slice(0, stop), stop < text.length];
	}

	// The app the user works in, which is not the one in front while a panel is open.
	static userApp(): HSApplication | null {
		const latest = Panel.latest;
		if (latest?.visible && hammerspoonIsInFront()) {
			return latest.origin?.app ?? null;
		}
		return hs.application.frontmost();
	}

	// Calls fn once after delay seconds. A running timer with this name is replaced.
	startTimer(name: string, delay: number, fn: () => void): void {
		this.stopTimer(name);
		this.timers.set(
			name,
			hs.timer.doAfter(delay, () => {
				this.timers.delete(name);
				fn();
			}),
		);
	}

	stopTimer(name: string): void {
		this.timers.get(name)?.stop();
		this.timers.delete(name);
	}

	// Calls a function of the page. done gets true when it worked.
	sendToPage(fn: string, payload: unknown, done?: (ok: boolean) => void): void {
		const webview = this.webview;
		if (!webview || !this.ready) {
			return;
		}
		const script = `${this.name}.${fn}(${JSON.stringify(payload)})`;
		webview.evalJSResult(script, (_result, error) => {
			const ok = error === null;
			if (!ok) {
				log.e(`error in the ${this.name} page, in ${fn}: ${error}`);
			}
			if (webview === this.webview) {
				done?.(ok);
			}
		});
	}

	draw(): void {
		if (this.ready) {
			this.sendToPage("update", this.state());
		}
	}

	onMessage(message: PageMessage): void {
		if (message.type === "ready") {
			this.onReady();
			return;
		}
		// The page can still send something that was typed while the panel closed.
		if (!this.visible) {
			return;
		}
		switch (message.type) {
			case "query":
				this.query = { text: String(message.text ?? ""), seq: Number(message.seq) || 0 };
				this.draw();
				return;
			case "painted":
				this.onPainted();
				return;
			case "close":
				this.hide();
				return;
		}
		this.handlers[message.type]?.(message);
	}

	onReady(): void {
		this.ready = true;
		if (this.visible) {
			this.open();
		}
	}

	// focused is about all of Hammerspoon, so only an open panel takes it.
	onFocusChange(focused: boolean): void {
		if (focused) {
			if (this.placed) {
				this.focused = true;
			} else if (this.timers.has("hide")) {
				// The panel was closed before Hammerspoon became active.
				this.returnKeyboard();
			}
			return;
		}
		this.finishHiding();
		// The user went to another app, and that one keeps the keyboard.
		if (this.focused && this.visible) {
			this.close();
			this.putAway();
		}
	}

	createPage(): void {
		this.ready = false;
		const page = hs.ui
			.webview()
			.contentBackground(false)
			.onMessage(MESSAGE_PORT, (body) => {
				this.onMessage(body as PageMessage);
			});
		this.webview = page;
		this.window = hs.ui
			.window({ x: 0, y: 0, w: this.size.w, h: this.size.h })
			.titled(false)
			.backgroundColor("clear")
			.windowTitle(`${this.name} panel`)
			.level("floating")
			.behaviorList(["canJoinAllSpaces", "fullScreenAuxiliary", "transient"])
			.webview(page);
		this.onScreen = false;
		page.loadURL(`file://${encodeURI(`${ROOT}/${this.name}/panel.html`)}`);
	}

	deletePage(): void {
		for (const name of [...this.timers.keys()]) {
			this.stopTimer(name);
		}
		// This also frees the page.
		this.window?.destroy();
		this.window = null;
		this.webview = null;
		this.ready = false;
		this.placed = false;
		this.painted = false;
		this.shown = false;
		this.onScreen = false;
	}

	// Loads the page ahead of the first opening.
	preload(): void {
		this.createPage();
	}

	// Works out where the open panel belongs.
	place(): void {
		const screen = hs.screen.main()?.frame;
		if (!screen) {
			return;
		}
		const width = Math.min(this.size.w, screen.w - 2 * SCREEN_MARGIN);
		const height = Math.min(this.size.h, screen.h - 2 * SCREEN_MARGIN);
		const top = Math.min(screen.h * TOP_SHARE, screen.h - height - SCREEN_MARGIN);
		this.frame = { x: screen.x + (screen.w - width) / 2, y: screen.y + top, w: width, h: height };
	}

	// Moves the window past the right edge of all screens, except for one point. A
	// window cannot be made see-through, and a page whose window is completely off
	// screen is not painted.
	conceal(): void {
		const corner = { x: -Infinity, y: 0 };
		for (const screen of hs.screen.all()) {
			const full = screen.fullFrame;
			const right = full.x + full.w;
			const bottom = full.y + full.h;
			// Of two screens that end at the same edge, the lower one has nothing below its corner.
			if (right > corner.x || (right === corner.x && bottom > corner.y)) {
				corner.x = right;
				corner.y = bottom;
			}
		}
		this.window?.setFrame({ ...this.frame, x: corner.x - 1, y: corner.y - 1 });
	}

	// Moves the window to where the open panel belongs.
	reveal(): void {
		if (this.frame) {
			this.window?.setFrame(this.frame);
		}
	}

	// The window as hs.window sees it, or null while it is put away.
	ownWindow(): HSWindow | null {
		return hs.application.fromPID(hs.appinfo.pid)?.getWindow(`${this.name} panel`) ?? null;
	}

	// Puts the window on screen and gives it the keyboard.
	takeKeyboard(): void {
		closeConsoleBehind();
		this.window?.allowKeyboardFocus(true).show();
		this.onScreen = true;
		this.asked = true;
		if (hammerspoonIsInFront()) {
			this.focused = true;
		}
		const own = this.ownWindow();
		if (own) {
			own.focus();
			return;
		}
		hs.application.fromPID(hs.appinfo.pid)?.setFrontmost();
	}

	// Puts the window on screen and leaves the keyboard where it is.
	showWithoutKeyboard(): void {
		this.window?.allowKeyboardFocus(false).show();
		this.onScreen = true;
	}

	// Puts the panel on screen with the keyboard. A page paints only while its window
	// is on screen, so a panel that is not painted yet stays aside until the page says
	// that the new rows are painted.
	present(): void {
		if (!this.visible || this.placed || !this.window) {
			return;
		}
		this.placed = true;
		// The main screen is the one with the keyboard, so this goes first.
		this.place();
		if (this.painted) {
			this.reveal();
		} else {
			this.conceal();
		}
		this.takeKeyboard();
		this.startTimer("page", PAGE_TIMEOUT, () => this.onPainted());
		this.sendToPage("reportPaint", {});
	}

	onPainted(): void {
		// The answer from an earlier opening can still arrive.
		if (!this.placed) {
			return;
		}
		this.stopTimer("page");
		if (this.shown) {
			return;
		}
		this.shown = true;
		this.reveal();
		this.opened();
	}

	// Clears the search and gives the page the rows for it, and calls done after that.
	// A page whose process is gone is replaced instead, and the new one opens the
	// panel when it is ready.
	resetPage(done?: () => void): void {
		this.query = { text: "", seq: this.query.seq + 1 };
		// The content can hold things that are handed out only once.
		if (!this.ready) {
			return;
		}
		this.sendToPage("open", this.state(), (ok) => {
			// A new page would stop the timers that end the closing, so the next reset does it.
			if (!ok && this.isClosing()) {
				return;
			}
			if (!ok && !this.replaced) {
				this.replaced = true;
				this.focused = false;
				this.deletePage();
				this.createPage();
				return;
			}
			this.replaced = false;
			done?.();
		});
	}

	// Resets the page and shows the panel after that, or right away when the page is
	// painted already.
	open(): void {
		if (this.painted) {
			this.resetPage();
			this.present();
			return;
		}
		this.startTimer("page", PAGE_TIMEOUT, () => this.present());
		this.resetPage(() => this.present());
	}

	toggle(): void {
		if (this.visible) {
			this.hide();
			return;
		}
		const waiting = Panel.waiting;
		const isWaiting = waiting === this && this.timers.has("open");
		waiting?.stopTimer("open");
		Panel.waiting = null;
		if (isWaiting) {
			return;
		}
		this.start();
	}

	// True until the app from before has the keyboard again.
	isClosing(): boolean {
		return this.timers.has("hide");
	}

	// Opens the panel, once the latest one is closed.
	start(): void {
		const latest = Panel.latest;
		if (latest?.isClosing()) {
			Panel.waiting = this;
			this.startTimer("open", OPEN_INTERVAL, () => this.start());
			return;
		}
		// When Hammerspoon is still in front after the wait, the other app did not take
		// the keyboard, and only the latest panel knows that app.
		const isStuck = Panel.waiting === this && hammerspoonIsInFront();
		Panel.waiting = null;
		this.origin = latest && (latest.visible || isStuck) ? latest.origin : Origin.current();
		this.asked = latest?.visible === true && latest.asked;
		if (latest?.visible) {
			latest.close();
			latest.putAway();
		}
		Panel.latest = this;
		this.prepare();
		// Set after the content is ready, so its rows are only drawn by the opening below.
		this.visible = true;
		if (!this.webview) {
			this.createPage();
			return;
		}
		if (this.ready) {
			this.open();
		}
	}

	// Ends the use of the panel. The window and the keyboard stay as they are.
	close(): void {
		this.visible = false;
		this.placed = false;
		this.shown = false;
		this.asked = false;
		this.focused = false;
		this.stopTimer("page");
		this.sendToPage("clear", {});
	}

	// Takes the panel off the screen. The app from before has the keyboard again.
	hide(): void {
		// Hammerspoon can still become active after the panel is closed.
		const isPending = this.asked && !this.focused;
		this.close();
		if (!isPending && (!hammerspoonIsInFront() || this.origin?.isInFront())) {
			this.putAway();
			return;
		}
		// An active app raises its next window when its front one is hidden. So the
		// panel is only moved aside until the other app is active.
		this.conceal();
		this.returnKeyboard();
	}

	// Gives the keyboard to the app from before, and puts the panel away once it has it.
	returnKeyboard(): void {
		this.startTimer("hide", HIDE_TIMEOUT, () => this.putAway());
		this.origin?.focus();
	}

	// Takes the window off the screen, which also takes the keyboard from it.
	putAway(): void {
		this.window?.hide();
		this.onScreen = false;
	}

	// Hides the panel now when it is still waiting for the other app.
	finishHiding(): void {
		if (this.timers.has("hide")) {
			this.stopTimer("hide");
			this.putAway();
		}
	}
}
