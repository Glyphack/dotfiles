import type {
	BrowserTabChoice,
	Source,
	WezTermTabChoice,
	WindowChoice,
	WindowChooserChoice,
} from "../../Spoons/Clay/window_chooser";
import type { Choice } from "../list";

// What is used of Clay's window chooser.
export interface WindowChooser {
	sources: Source[];
	windows: Source;
}

export interface ClayChoice extends Choice {
	target: WindowChooserChoice;
}

type Described = Omit<ClayChoice, "label" | "image" | "target">;

// Returns the site and path of an address, without what follows them.
function siteAndPath(address: string): string {
	return address
		.replace(/^[A-Za-z]+:\/\//, "")
		.replace(/^www\./, "")
		.replace(/[?#].*$/s, "");
}

function windowChoice(window: WindowChoice, appName: string): Described {
	return {
		id: `window:${window.windowId}`,
		kind: "window",
		text: window.text,
		detail: appName,
		matchDetail: "",
		keywords: [appName],
		appPath: window.appPath,
		windowId: window.windowId,
		isCurrent: window.isCurrent,
	};
}

function browserTabChoice(tab: BrowserTabChoice, bundleId: string | undefined): Described {
	return {
		id: `tab:${bundleId}:${tab.windowId}:${tab.tabIndex}`,
		kind: "tab",
		text: tab.text !== "" ? tab.text : tab.url,
		detail: tab.url
			.replace(/^https?:\/\//, "")
			.replace(/^www\./, "")
			.replace(/\/$/, ""),
		matchDetail: siteAndPath(tab.url),
		pageIcon: tab.pageIcon,
		url: tab.url,
	};
}

function wezTermTabChoice(tab: WezTermTabChoice, detail: string): Described {
	return {
		id: `wezterm:${tab.paneId}`,
		kind: "tab",
		text: `${tab.workspace} - ${tab.title}`,
		detail,
		matchDetail: detail.replace(/ · \d+ panes$/, ""),
		keywords: [tab.title],
	};
}

// Returns the index of the window the user was in, or -1 when there is none.
// When the focused window is not listed, it is the last focused one that is.
function currentIndex(windows: ClayChoice[]): number {
	const index = windows.findIndex((window) => window.isCurrent);
	if (index !== -1) {
		return index;
	}
	return hs.window.focusedWindow() ? 0 : -1;
}

// The current window goes second, so the first choice is the window used before it.
function moveCurrentSecond(windows: ClayChoice[]): void {
	const index = currentIndex(windows);
	if (index === -1) {
		return;
	}
	const [current] = windows.splice(index, 1);
	current.isCurrent = true;
	current.label = "Current window";
	windows.splice(Math.min(1, windows.length), 0, current);
}

// Lists the windows, browser tabs and WezTerm tabs that Clay finds.
export class ClaySource {
	// ids of windows that are left out
	ignoredIds = new Set<number>();

	// one of the sources of Clay's window chooser
	constructor(public source: Source) {}

	choiceFrom(found: WindowChooserChoice): ClayChoice {
		// The line under a title is what the choice is, and then what tells it apart.
		const [, label, detail] = /^(.*?) · (.*)$/s.exec(found.subText) ?? [];
		let choice: Described;
		if (found.paneId !== undefined) {
			choice = wezTermTabChoice(found as WezTermTabChoice, detail);
		} else if (found.isTab) {
			choice = browserTabChoice(found as BrowserTabChoice, this.source.bundleId);
		} else {
			choice = windowChoice(found as WindowChoice, detail);
		}
		return { ...choice, label, image: found.image, target: found };
	}

	load(done: (choices: ClayChoice[]) => void): void {
		this.source.load((found) => {
			const choices: ClayChoice[] = [];
			for (const item of found) {
				const choice = this.choiceFrom(item);
				if (choice.windowId === undefined || !this.ignoredIds.has(choice.windowId)) {
					choices.push(choice);
				}
			}
			if (choices.length > 0 && choices[0].kind === "window") {
				moveCurrentSecond(choices);
			}
			done(choices);
		});
	}

	pick(choice: ClayChoice): void {
		this.source.focus(choice.target);
	}
}
