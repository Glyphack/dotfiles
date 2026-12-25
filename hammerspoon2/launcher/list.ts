import { rank } from "./rank";
import { AppSource } from "./sources/apps";
import { type BookmarkChoice, type BookmarkChooser, BookmarkSource } from "./sources/bookmarks";
import { ClaySource, type WindowChooser } from "./sources/clay";
import { type Argument, ScriptSource } from "./sources/scripts";

export type Kind = "window" | "tab" | "app" | "script" | "bookmark";

// One thing in the list. A source adds what it needs to open its own choices.
export interface Choice {
	id: string;
	kind: Kind;
	// what the choice is, such as "App"
	label: string;
	text: string;
	// what tells the choice apart from others with the same text
	detail: string;
	// the choice is also found by this and by its keywords
	matchDetail: string;
	keywords?: string[];
	image?: HSImage | null;
	emoji?: string;
	// true when the image is the icon of a web page
	pageIcon?: boolean;
	arguments?: Argument[];
	appPath?: string;
	url?: string;
	windowId?: number;
	isCurrent?: boolean;
}

// All choices in browsing order, and the same choices by id.
interface Combined {
	choices: Choice[];
	byId: Map<string, Entry>;
}

export interface Source {
	load(done: (choices: Choice[]) => void): void;
	// values are what was filled in for the arguments of the choice, in order.
	pick(choice: Choice, values: string[]): void;
}

export interface Entry {
	choice: Choice;
	source: Source;
}

// What the list uses of the Clay spoon.
export interface ClayApi {
	windowChooser: WindowChooser;
	bookmarkChooser: BookmarkChooser;
}

// scripts is a folder, and the files in it that have a Raycast header are listed.
export interface Options {
	clay: ClayApi;
	scripts: string;
}

// Order of the kinds among equally good matches. The window the user is in goes
// after them, because opening it changes nothing. There can be hundreds of
// bookmarks, so they go last.
const MATCH_ORDER: Record<Kind, number> = { window: 1, app: 2, tab: 3, script: 4, bookmark: 6 };
const CURRENT_WINDOW_ORDER = 5;

function orderOf(choice: Choice): number {
	return choice.isCurrent ? CURRENT_WINDOW_ORDER : MATCH_ORDER[choice.kind];
}

function pageOf(address: string): string {
	return address.replace(/#.*$/s, "").replace(/\/$/, "");
}

// Returns choice. A tab with a bookmarked page is returned as a copy that is also
// found by what the bookmark is found by. An open tab is then never a worse match
// than its bookmark.
function withBookmark(choice: Choice, byPage: Map<string, BookmarkChoice>): Choice {
	const bookmark = choice.kind === "tab" && choice.url !== undefined ? byPage.get(pageOf(choice.url)) : undefined;
	if (!bookmark) {
		return choice;
	}
	return { ...choice, keywords: [bookmark.text], matchDetail: `${choice.matchDetail} ${bookmark.matchDetail}` };
}

// The one list of windows, tabs, apps, scripts and bookmarks. It asks its sources
// for their choices, ranks them for a query and opens the picked one.
export class List {
	windows: ClaySource;
	bookmarks: BookmarkSource;
	// in the order they are listed before anything is typed, bookmarks last
	sources: Source[] = [];
	// latest choices of each source
	loaded = new Map<Source, Choice[]>();
	// the load of each source that answers are accepted from
	latest = new Map<Source, object>();
	// made from the loaded choices, null until it is asked for
	combinedList: Combined | null = null;
	// called after every change of the list
	changed: () => void = () => {};

	constructor(options: Options) {
		const clay = options.clay;
		this.windows = new ClaySource(clay.windowChooser.windows);
		this.bookmarks = new BookmarkSource(clay.bookmarkChooser);
		for (const source of clay.windowChooser.sources) {
			this.sources.push(source === clay.windowChooser.windows ? this.windows : new ClaySource(source));
		}
		this.sources.push(new AppSource());
		this.sources.push(new ScriptSource(options.scripts));
		this.sources.push(this.bookmarks);
	}

	// Leaves a window that shows this list out of it.
	ignoreWindow(win: HSWindow): void {
		this.windows.ignoredIds.add(win.id);
	}

	// Paths of the apps that have a window in the list.
	appsWithWindow(): Set<string> {
		const paths = new Set<string>();
		for (const window of this.loaded.get(this.windows) ?? []) {
			if (window.appPath) {
				paths.add(window.appPath);
			}
		}
		return paths;
	}

	bookmarksByPage(): Map<string, BookmarkChoice> {
		const byPage = new Map<string, BookmarkChoice>();
		for (const bookmark of (this.loaded.get(this.bookmarks) ?? []) as BookmarkChoice[]) {
			byPage.set(pageOf(bookmark.url), bookmark);
		}
		return byPage;
	}

	// Returns the whole list in browsing order, with { choice, source } by id. An
	// app that has a window is left out, its windows stand for it.
	combined(): Combined {
		if (this.combinedList) {
			return this.combinedList;
		}
		const choices: Choice[] = [];
		const byId = new Map<string, Entry>();
		const withWindow = this.appsWithWindow();
		const byPage = this.bookmarksByPage();
		for (const source of this.sources) {
			for (const loaded of this.loaded.get(source) ?? []) {
				if (loaded.kind === "app" && loaded.appPath && withWindow.has(loaded.appPath)) {
					continue;
				}
				const choice = withBookmark(loaded, byPage);
				byId.set(choice.id, { choice, source });
				choices.push(choice);
			}
		}
		this.combinedList = { choices, byId };
		return this.combinedList;
	}

	// Asks a source for its choices. The old ones stay until the new ones arrive,
	// and answers to earlier calls are dropped.
	refreshSource(source: Source): void {
		const load = {};
		this.latest.set(source, load);
		source.load((choices) => {
			if (load !== this.latest.get(source)) {
				return;
			}
			this.loaded.set(source, choices);
			this.combinedList = null;
			this.changed();
		});
	}

	// Fast enough to do before the panel opens.
	refreshWindows(): void {
		this.refreshSource(this.windows);
	}

	// Refreshes everything but the windows. This reads files and starts programs.
	refreshOthers(): void {
		for (const source of this.sources) {
			if (source !== this.windows) {
				this.refreshSource(source);
			}
		}
	}

	// Returns the choices for query, best first.
	results(query: string): Choice[] {
		return rank(this.combined().choices, query, orderOf);
	}

	// Returns the listed choice with this id and its source, or undefined when it
	// is not in the list.
	find(id: string): Entry | undefined {
		return this.combined().byId.get(id);
	}
}
