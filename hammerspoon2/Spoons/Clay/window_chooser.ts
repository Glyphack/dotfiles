import { Favicons } from "./favicons";
import { FuzzyChooser } from "./fuzzy_chooser";
import { logger } from "./log";

const BRAVE_PROFILE_DIR = `${hs.fs.homeDirectory()}/Library/Application Support/BraveSoftware/Brave-Browser/Default`;
const CHROME_PROFILE_DIR = `${hs.fs.homeDirectory()}/Library/Application Support/Google/Chrome/Default`;

const log = logger("clay.windowChooser");

// A row of the chooser. Which fields are set depends on the source it is from.
export interface WindowChooserChoice {
	text: string;
	subText: string;
	image?: HSImage;
	// place of its source in WindowChooser.sources, counted from 0
	sourceIndex?: number;
	isTab?: boolean;
	windowId?: number;
	appPath?: string;
	isCurrent?: boolean;
	url?: string;
	// place of the tab in its window, counted from 1 as AppleScript does
	tabIndex?: number;
	// true when image is the icon of the page and not of the browser
	pageIcon?: boolean;
	title?: string;
	workspace?: string;
	paneId?: number;
}

export interface WindowChoice extends WindowChooserChoice {
	windowId: number;
	isCurrent: boolean;
}

export interface BrowserTabChoice extends WindowChooserChoice {
	url: string;
	windowId: number;
	tabIndex: number;
	isTab: true;
}

export interface WezTermTabChoice extends WindowChooserChoice {
	title: string;
	workspace: string;
	paneId: number;
	isTab: true;
}

export interface Source {
	name: string;
	bundleId?: string;
	load(done: (choices: WindowChooserChoice[]) => void): void;
	focus(choice: WindowChooserChoice): void;
}

// The part of the Clay spoon that focusing a window needs.
interface Clay {
	focus: { focusOrRotate(win: HSWindow): void };
}

// App icons made so far, by bundle id.
const icons = new Map<string, HSImage>();

function bundleIcon(bundleId: string): HSImage | undefined {
	const icon = icons.get(bundleId) ?? HSImage.fromAppBundle(bundleId);
	if (!icon) {
		return undefined;
	}
	icons.set(bundleId, icon);
	return icon;
}

function appIcon(app: HSApplication): HSImage | undefined {
	const bundleId = app.bundleID;
	if (!bundleId) {
		return undefined;
	}
	return bundleIcon(bundleId);
}

function isRunning(bundleId: string): boolean {
	return hs.application.matchingBundleID(bundleId) !== null;
}

function elapsedMs(start: number): number {
	return (hs.timer.secondsSinceEpoch() - start) * 1000;
}

// Runs a program in the background and calls done with its output, or with null when it fails.
function runTask(path: string, args: string[], done: (output: string | null) => void): void {
	let stdOut = "";
	let stdErr = "";
	hs.task
		.create(
			path,
			args,
			(exitCode, exitReason, error) => {
				if (exitReason === "launchFailed") {
					log.e(`could not start ${path}: ${error}`);
					done(null);
					return;
				}
				if (exitCode !== 0) {
					log.e(`${path} ${args.join(" ")} failed: ${stdErr}`);
					done(null);
					return;
				}
				done(stdOut);
			},
			null,
			(stream, data) => {
				if (stream === "stdout") {
					stdOut = stdOut + data;
				} else {
					stdErr = stdErr + data;
				}
			},
		)
		.start();
}

// Runs a script in the background and calls done with what it returns, or with null when it fails.
function runOsascript(
	language: "JavaScript" | "AppleScript",
	script: string,
	done: (output: string | null) => void,
): void {
	const running = language === "JavaScript" ? hs.osascript.javascript(script) : hs.osascript.applescript(script);
	running.then((outcome) => {
		if (!outcome.success) {
			log.e(`${language} script failed: ${outcome.raw}`);
			done(null);
			return;
		}
		done(outcome.result);
	});
}

// A macOS helper that runs the menu bar. Its untitled windows are not app windows.
const MENU_BAR_AGENT_BUNDLE_ID = "com.apple.MenuBarAgent";

// True for a window that a helper program inside an app draws, such as the area
// Microsoft Teams shows its notifications in. Real windows belong to the app.
function isHelperWindow(win: HSWindow, app: HSApplication): boolean {
	return /\.xpc\/?$/.test(app.bundlePath ?? "") && !win.isStandard;
}

class WindowSource implements Source {
	name = "windows";
	// Every window with a standard role, visible or not, of the apps the default filter lists.
	filter = hs.windowfilter.defaultFilter.duplicate();
	windowsById = new Map<number, HSWindow>();
	clay: Clay | null = null;

	constructor() {
		this.filter.setDefaultRule({});
		// Of Hammerspoon's own windows only the Console and Settings are listed.
		this.filter.setAppRule(hs.appinfo.bundleIdentifier, {
			allowTitles: ["Console", /^Settings - /],
			allowRoles: "AXStandardWindow",
		});
	}

	load(done: (choices: WindowChoice[]) => void): void {
		this.windowsById = new Map();
		const choices: WindowChoice[] = [];
		const focusedId = hs.window.focusedWindow()?.id;
		let current: WindowChoice | null = null;
		for (const win of this.filter.windows("focusedLast")) {
			const id = win.id;
			const app = win.application;
			// Menu bar icons, like the audio and video indicator, show up as windows with id 0.
			const isListed = id !== 0 && app !== null && app.bundleID !== MENU_BAR_AGENT_BUNDLE_ID;
			if (isListed && !isHelperWindow(win, app)) {
				const appName = app.name ?? "";
				const title = win.title || appName;
				this.windowsById.set(id, win);
				const choice: WindowChoice = {
					text: title,
					subText: `Window · ${appName}`,
					image: appIcon(app),
					windowId: id,
					appPath: app.bundlePath ?? undefined,
					isCurrent: id === focusedId,
				};
				if (choice.isCurrent) {
					choice.subText = `Current window · ${appName}`;
					current = choice;
				} else {
					choices.push(choice);
				}
			}
		}
		if (current) {
			choices.splice(Math.min(1, choices.length), 0, current);
		}
		done(choices);
	}

	focus(choice: WindowChoice): void {
		const win = this.windowsById.get(choice.windowId);
		if (!win) {
			return;
		}
		this.clay?.focus.focusOrRotate(win);
	}
}

interface BrowserTabs {
	ids: number[];
	titles: string[][];
	urls: string[][];
}

class ChromiumTabSource implements Source {
	constructor(
		public bundleId: string,
		public name: string,
		public favicons: Favicons,
	) {}

	choicesFrom(tabs: BrowserTabs): BrowserTabChoice[] {
		const icon = bundleIcon(this.bundleId);
		const choices: BrowserTabChoice[] = [];
		tabs.ids.forEach((windowId, windowIndex) => {
			let titles = tabs.titles[windowIndex];
			// A window with a single tab is already listed as a window.
			if (titles.length === 1) {
				titles = [];
			}
			titles.forEach((title, index) => {
				const url = tabs.urls[windowIndex][index];
				choices.push({
					text: title,
					subText: `${this.name} tab · ${url}`,
					image: icon,
					url,
					windowId,
					tabIndex: index + 1,
					isTab: true,
				});
			});
		});
		this.favicons.setImages(choices);
		for (const choice of choices) {
			choice.pageIcon = choice.image !== icon;
		}
		return choices;
	}

	load(done: (choices: BrowserTabChoice[]) => void): void {
		if (!isRunning(this.bundleId)) {
			done([]);
			return;
		}
		const script = `var app = Application("${this.bundleId}");
JSON.stringify({ ids: app.windows.id(), titles: app.windows.tabs.title(), urls: app.windows.tabs.url() });`;
		runOsascript("JavaScript", script, (output) => {
			if (output === null) {
				done([]);
				return;
			}
			done(this.choicesFrom(JSON.parse(output)));
		});
	}

	focus(choice: BrowserTabChoice): void {
		const script = `tell application id "${this.bundleId}"
	set active tab index of window id ${choice.windowId} to ${choice.tabIndex}
	set index of window id ${choice.windowId} to 1
	activate
end tell`;
		runOsascript("AppleScript", script, () => {});
	}
}

interface WezTermPane {
	pane_id: number;
	tab_id: number;
	workspace: string;
	title: string;
	tab_title?: string;
	// a file:// address
	cwd: string;
	is_active: boolean;
	tty_name?: string;
}

interface WezTermClient {
	workspace: string;
	focused_pane_id: number;
}

interface WezTermTab {
	id: number;
	workspace: string;
	paneCount: number;
	activePane: WezTermPane;
}

function shortPath(cwdUrl: string): string {
	const path = cwdUrl.replace(/^file:\/\/[^/]*/, "").replace(/(?:%[0-9A-Fa-f]{2})+/g, (hex) => decodeURIComponent(hex));
	const home = hs.fs.homeDirectory();
	if (path.startsWith(home)) {
		return `~${path.slice(home.length)}`;
	}
	return path;
}

// Groups panes into tabs, keeping the order wezterm lists them in.
function tabsOf(panes: WezTermPane[]): WezTermTab[] {
	const tabs: WezTermTab[] = [];
	const byId = new Map<number, WezTermTab>();
	for (const pane of panes) {
		let tab = byId.get(pane.tab_id);
		if (!tab) {
			tab = { id: pane.tab_id, workspace: pane.workspace, paneCount: 0, activePane: pane };
			byId.set(pane.tab_id, tab);
			tabs.push(tab);
		}
		tab.paneCount = tab.paneCount + 1;
		if (pane.is_active) {
			tab.activePane = pane;
		}
	}
	return tabs;
}

class WezTermSource implements Source {
	name = "WezTerm";
	bundleId = "com.github.wez.wezterm";

	// Runs a wezterm cli command in the background and calls done with the rows of
	// its json output, an empty list when it prints nothing, or null when it fails.
	cli<Row>(args: string[], done: (rows: Row[] | null) => void): void {
		const wezterm = `${hs.application.pathForBundleID(this.bundleId)}/Contents/MacOS/wezterm`;
		const command = ["-u", "WEZTERM_UNIX_SOCKET", wezterm, "cli", ...args];
		runTask("/usr/bin/env", command, (output) => {
			if (output === null) {
				done(null);
				return;
			}
			if (!/\S/.test(output)) {
				done([]);
				return;
			}
			done(JSON.parse(output));
		});
	}

	choicesFrom(panes: WezTermPane[]): WezTermTabChoice[] {
		const icon = bundleIcon(this.bundleId);
		const choices: WezTermTabChoice[] = [];
		for (const tab of tabsOf(panes)) {
			let subText = `WezTerm tab · ${shortPath(tab.activePane.cwd)}`;
			if (tab.paneCount > 1) {
				subText = `${subText} · ${tab.paneCount} panes`;
			}
			choices.push({
				text: `${tab.workspace} - ${tab.activePane.title}`,
				title: tab.activePane.tab_title || tab.activePane.title,
				subText,
				image: icon,
				workspace: tab.workspace,
				paneId: tab.activePane.pane_id,
				isTab: true,
			});
		}
		return choices;
	}

	load(done: (choices: WezTermTabChoice[]) => void): void {
		if (!isRunning(this.bundleId)) {
			done([]);
			return;
		}
		this.cli<WezTermPane>(["list", "--format", "json"], (panes) => {
			if (!panes) {
				done([]);
				return;
			}
			done(this.choicesFrom(panes));
		});
	}

	// Asks wezterm to switch workspace by setting a user var on a visible pane,
	// which the user-var-changed handler in the clay WezTerm module acts on.
	requestSwitch(client: WezTermClient, workspace: string, paneId: number): void {
		this.cli<WezTermPane>(["list", "--format", "json"], (panes) => {
			const tty = (panes ?? []).find((pane) => pane.pane_id === client.focused_pane_id)?.tty_name;
			if (!tty) {
				log.e(`no tty for focused wezterm pane ${client.focused_pane_id}`);
				return;
			}
			const value = `${workspace}|${paneId}|${hs.timer.absoluteTime()}`;
			const file = hs.fs.open(tty, "w");
			if (!file) {
				log.e(`could not open ${tty}`);
				return;
			}
			file.write(`\x1b]1337;SetUserVar=switch_to=${hs.hashing.base64Encode(value)}\x07`);
			file.close();
		});
	}

	focus(choice: WezTermTabChoice): void {
		hs.application.launchOrFocus(this.bundleId);
		this.cli<WezTermClient>(["list-clients", "--format", "json"], (clients) => {
			const client = clients?.[0];
			if (!client) {
				return;
			}
			if (client.workspace !== choice.workspace) {
				this.requestSwitch(client, choice.workspace, choice.paneId);
				return;
			}
			this.cli(["activate-pane", "--pane-id", String(choice.paneId)], () => {});
		});
	}
}

// Moves tabs below every other choice, keeping the order within each group.
function tabsLast(choices: WindowChooserChoice[]): WindowChooserChoice[] {
	return [...choices.filter((choice) => !choice.isTab), ...choices.filter((choice) => choice.isTab)];
}

const windows = new WindowSource();

const sources: Source[] = [
	windows,
	new ChromiumTabSource("com.google.Chrome", "Chrome", new Favicons(CHROME_PROFILE_DIR)),
	new ChromiumTabSource("com.brave.Browser", "Brave", new Favicons(BRAVE_PROFILE_DIR)),
	new WezTermSource(),
];

export const WindowChooser = {
	log,
	windows,
	sources,
	// choices of each source from the latest load, by source index
	loaded: [] as (WindowChooserChoice[] | undefined)[],
	// counts loads so results that arrive after a newer load started are dropped
	generation: 0,
	chooser: null as FuzzyChooser<WindowChooserChoice> | null,

	init(clay: Clay): void {
		this.windows.clay = clay;
	},

	combined(): WindowChooserChoice[] {
		const choices: WindowChooserChoice[] = [];
		for (let sourceIndex = 0; sourceIndex < this.sources.length; sourceIndex++) {
			for (const choice of this.loaded[sourceIndex] ?? []) {
				choice.sourceIndex = sourceIndex;
				choices.push(choice);
			}
		}
		return tabsLast(choices);
	},

	// Returns the choices that are ready right away. Choices from sources that
	// answer later are added to the open chooser when they arrive.
	load(): WindowChooserChoice[] {
		this.generation = this.generation + 1;
		const generation = this.generation;
		const start = hs.timer.secondsSinceEpoch();
		let starting = true;
		this.loaded = [];
		this.sources.forEach((source, sourceIndex) => {
			source.load((choices) => {
				if (generation !== this.generation) {
					return;
				}
				log.d(`${source.name} loaded ${choices.length} choices in ${elapsedMs(start).toFixed(0)} ms`);
				this.loaded[sourceIndex] = choices;
				if (!starting) {
					this.chooser?.setChoices(this.combined());
				}
			});
		});
		starting = false;
		log.d(`chooser ready in ${elapsedMs(start).toFixed(0)} ms`);
		return this.combined();
	},

	focus(choice: WindowChooserChoice): void {
		if (choice.sourceIndex === undefined) {
			return;
		}
		this.sources[choice.sourceIndex].focus(choice);
	},

	show(): void {
		this.chooser?.show();
	},

	toggle(): void {
		this.chooser?.toggle();
	},
};

// Lists windows above tabs that match the query just as exactly.
function windowsFirst(choice: WindowChooserChoice): number {
	return choice.isTab ? 1 : 0;
}

WindowChooser.chooser = new FuzzyChooser<WindowChooserChoice>(
	"Window or tab",
	() => WindowChooser.load(),
	(choice) => WindowChooser.focus(choice),
	windowsFirst,
);
