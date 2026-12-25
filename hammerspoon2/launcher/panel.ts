import { Panel as Base, type PageMessage } from "../ui";
import type { Choice, List } from "./list";
import type { Argument } from "./sources/scripts";

const MAX_MATCHES = 80;
// Most bookmarks drawn before something is typed, so opening stays fast.
const MAX_BROWSED_BOOKMARKS = 50;
const MAX_TITLE = 300;

// Icons are shown at half this size, which is sharp on a Retina screen.
const ICON_SIZE = { w: 64, h: 64 };
// Icons sent together with the rows. The others follow one by one.
const ICONS_WITH_ROWS = 10;
const ICON_INTERVAL = 0.01;
// Seconds after a change of the screens until macOS has moved the windows.
const SCREEN_CHANGE_DELAY = 1;
// Seconds between two looks at whether the other app is in front, and for how long.
const PICK_INTERVAL = 0.02;
const PICK_TIMEOUT = 1;

// One line of the list as the page draws it.
interface Row {
	id: string;
	kind: string;
	label: string;
	title: string;
	detail: string;
	// key of the icon
	icon?: string;
	emoji?: string;
	pageIcon: boolean;
	fields?: Argument[];
}

// Gives images a key and remembers which ones the page has.
class Icons {
	// key by image, forgotten when the image is no longer in the list
	keys = new WeakMap<HSImage, string>();
	count = 0;
	// images the page does not have yet, first needed first
	queue: { key: string; image: HSImage }[] = [];

	// Returns the key of image and queues the image when it is new.
	keyOf(image: HSImage | null | undefined): string | undefined {
		if (!image) {
			return undefined;
		}
		let key = this.keys.get(image);
		if (key === undefined) {
			this.count = this.count + 1;
			key = `i${this.count}`;
			this.keys.set(image, key);
			this.queue.push({ key, image });
		}
		return key;
	}

	// Takes up to limit images from the queue. Returns data URLs by key, or null
	// when the queue is empty.
	take(limit: number): Record<string, string> | null {
		if (this.queue.length === 0) {
			return null;
		}
		const urls: Record<string, string> = {};
		for (const { key, image } of this.queue.splice(0, limit)) {
			const icon = image.duplicate();
			if (!icon) {
				continue;
			}
			icon.size = new HSSize(ICON_SIZE.w, ICON_SIZE.h);
			const url = icon.toDataURL("png");
			if (url) {
				urls[key] = url;
			}
		}
		return urls;
	}
}

// Cuts text to limit characters. A missing text is an empty one.
function tidy(text: string | undefined, limit: number): string {
	return Base.cut(text ?? "", limit)[0];
}

// Panel that draws the launcher's list as a web page.
//
// The page only draws. It sends what was typed, and gets back the rows for it.
// A row with arguments has fields, and their values come with the pick.
// Every icon is sent to the page once and kept there.
export class Panel extends Base {
	readonly name = "launcher";
	readonly size = { w: 760, h: 484 };
	readonly handlers = {
		pick: (message: PageMessage) => this.pick(message.id as string, message.values as string[]),
	};
	icons = new Icons();
	list: List;

	constructor(list: List) {
		super();
		this.list = list;
		// Sources often answer together, and are then drawn once.
		list.changed = () => {
			if (!this.visible) {
				return;
			}
			this.startTimer("draw", 0, () => {
				if (this.visible) {
					this.draw();
				}
			});
		};
		hs.screen.on("change", () => {
			this.moveAside();
			this.startTimer("aside", SCREEN_CHANGE_DELAY, () => this.moveAside());
		});
	}

	rowOf(choice: Choice): Row {
		return {
			id: choice.id,
			kind: choice.kind,
			label: tidy(choice.label, MAX_TITLE),
			title: tidy(choice.text, MAX_TITLE),
			detail: tidy(choice.detail, MAX_TITLE),
			icon: this.icons.keyOf(choice.image),
			emoji: choice.emoji,
			pageIcon: choice.pageIcon === true,
			fields: choice.arguments,
		};
	}

	// Returns the choices to draw for the current query, best first.
	drawnChoices(): Choice[] {
		const results = this.list.results(this.query.text);
		if (this.query.text !== "") {
			return results.slice(0, MAX_MATCHES);
		}
		let bookmarks = 0;
		return results.filter((choice) => {
			if (choice.kind !== "bookmark") {
				return true;
			}
			bookmarks = bookmarks + 1;
			return bookmarks <= MAX_BROWSED_BOOKMARKS;
		});
	}

	// Returns what the page needs to draw the current query. The icons that are not
	// in it follow later.
	state(): { rows: Row[]; icons: Record<string, string> | null; seq: number } {
		const rows = this.drawnChoices().map((choice) => this.rowOf(choice));
		const icons = this.icons.take(ICONS_WITH_ROWS);
		this.sendIconsLater();
		return { rows, icons, seq: this.query.seq };
	}

	// Sends the queued icons one at a time, so typing stays smooth.
	sendIconsLater(): void {
		if (this.timers.has("icons") || this.icons.queue.length === 0) {
			return;
		}
		this.startTimer("icons", ICON_INTERVAL, () => {
			const urls = this.icons.take(1);
			if (urls) {
				this.sendToPage("addIcons", urls);
				this.sendIconsLater();
			}
		});
	}

	createPage(): void {
		this.icons = new Icons();
		super.createPage();
	}

	// Loads the page and the list ahead of the first opening.
	preload(): void {
		this.createPage();
		this.list.refreshWindows();
		this.list.refreshOthers();
	}

	onReady(): void {
		super.onReady();
		if (!this.visible) {
			this.park();
		}
	}

	onMessage(message: PageMessage): void {
		if (message.type === "painted") {
			this.painted = true;
		}
		super.onMessage(message);
	}

	// Moves the closed panel past the right edge of all screens, except for one
	// point. A see-through window still catches clicks, so it must not cover
	// anything, and a page whose window is completely off screen is not painted.
	moveAside(): void {
		if (this.visible || !this.window) {
			return;
		}
		this.conceal();
	}

	// Keeps the closed panel painted with an empty search, so that opening it only
	// has to move it. It does not take the keyboard.
	park(): void {
		this.painted = false;
		this.moveAside();
		this.showWithoutKeyboard();
		const own = this.ownWindow();
		if (own) {
			this.list.ignoreWindow(own);
		}
		this.resetPage();
		this.sendToPage("reportPaint", {});
	}

	putAway(): void {
		super.putAway();
		this.park();
	}

	prepare(): void {
		this.list.refreshWindows();
	}

	opened(): void {
		this.list.refreshOthers();
	}

	isClosing(): boolean {
		return super.isClosing() || this.timers.has("pick");
	}

	// values are what was filled in for the arguments of the choice, in order.
	pick(id: string, values: string[]): void {
		const entry = this.list.find(id);
		// The list changed a moment ago. The page draws the new one by itself.
		if (!entry) {
			return;
		}
		this.hide();
		// The window the user came from is in front already.
		const windowId = entry.choice.windowId;
		if (windowId !== undefined && this.origin?.window?.id === windowId) {
			return;
		}
		const run = () => entry.source.pick(entry.choice, values);
		// Scripts can act on the app in front, and a bookmark opens in another way when
		// its browser is in front. The others go to their own app.
		const needsOrigin = entry.choice.kind === "script" || entry.choice.kind === "bookmark";
		if (!needsOrigin || this.origin?.isInFront()) {
			run();
			return;
		}
		let tries = Math.floor(PICK_TIMEOUT / PICK_INTERVAL);
		this.timers.set(
			"pick",
			hs.timer.doEvery(PICK_INTERVAL, () => {
				tries -= 1;
				if (this.origin?.isInFront() || tries <= 0) {
					this.stopTimer("pick");
					run();
				}
			}),
		);
	}
}
