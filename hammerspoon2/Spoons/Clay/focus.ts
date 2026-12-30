import { logger } from "./log";

const log = logger("clay.focus");

export interface FocusTarget {
	// bundle id of the app, such as "com.brave.Browser"
	app: string;
	// title or address fragment of the tab to focus, the url is used when it is missing
	tab?: string;
	// opened in a new tab when no tab matches
	url?: string;
}

const focusHistory = {
	currentId: null as number | null,
	previousId: null as number | null,

	record(win: HSWindow | null): void {
		if (!win) return;
		const id = win.id;
		if (id === focusHistory.currentId) return;
		focusHistory.previousId = focusHistory.currentId;
		focusHistory.currentId = id;
	},

	previousWindow(): HSWindow | null {
		if (focusHistory.previousId === null) return null;
		const win = hs.window.forID(focusHistory.previousId);
		return win?.isVisible ? win : null;
	},
};

const watcher = hs.windowfilter.create();
watcher?.on("windowFocused", focusHistory.record);

function mouseToCenter(win: HSWindow): void {
	const frame = win.frame;
	if (!frame) return;
	hs.mouse.setAbsolutePosition(frame.x + frame.w / 2, frame.y + frame.h / 2);
}

function focusWindow(win: HSWindow): void {
	if (win.isMinimized) win.unminimize();
	win.focus();
	mouseToCenter(win);
}

function escapeForAppleScript(text: string): string {
	return text.replace(/\\/g, "\\\\").replace(/"/g, '\\"');
}

function matchText(target: FocusTarget): string | undefined {
	return target.tab ?? target.url;
}

// Resolves to what the script returns, or to null when it fails.
async function runInBrowser(bundleID: string, body: string): Promise<unknown> {
	const script = `tell application id "${escapeForAppleScript(bundleID)}"\n${body}\nend tell`;
	const outcome = await hs.osascript.applescript(script);
	if (!outcome.success) {
		log.e(`browser script failed for ${bundleID}: ${outcome.raw}`);
		return null;
	}
	return outcome.result;
}

interface BrowserTabs {
	focus(app: string, text: string): Promise<boolean>;
	isFocusedOn(app: string, text: string): Promise<boolean>;
	openURL(app: string, address: string): Promise<void>;
}

const chromiumTabs: BrowserTabs = {
	async focus(app, text) {
		const pattern = escapeForAppleScript(text);
		const found = await runInBrowser(
			app,
			`
	set windowIds to id of windows
	set tabTitles to title of tabs of windows
	set tabURLs to URL of tabs of windows
	repeat with windowIndex from 1 to length of windowIds
		set windowTitles to item windowIndex of tabTitles
		set windowURLs to item windowIndex of tabURLs
		repeat with tabIndex from 1 to length of windowTitles
			if (item tabIndex of windowTitles contains "${pattern}") or (item tabIndex of windowURLs contains "${pattern}") then
				set windowId to item windowIndex of windowIds
				set active tab index of window id windowId to tabIndex
				set index of window id windowId to 1
				return true
			end if
		end repeat
	end repeat
	return false`,
		);
		return found === true;
	},

	async isFocusedOn(app, text) {
		const pattern = escapeForAppleScript(text);
		const found = await runInBrowser(
			app,
			`
	if (count of windows) is 0 then
		return false
	end if
	if (title of active tab of front window contains "${pattern}") or (URL of active tab of front window contains "${pattern}") then
		return true
	end if
	return false`,
		);
		return found === true;
	},

	async openURL(app, address) {
		const url = escapeForAppleScript(address);
		await runInBrowser(
			app,
			`
	if (count of windows) is 0 then
		make new window
		set URL of active tab of front window to "${url}"
	else
		ignoring application responses
			tell front window to make new tab with properties {URL:"${url}"}
		end ignoring
		set index of front window to 1
	end if`,
		);
	},
};

const safariTabs: BrowserTabs = {
	async focus(app, text) {
		const pattern = escapeForAppleScript(text);
		const found = await runInBrowser(
			app,
			`
	set windowIds to id of windows
	set tabTitles to name of tabs of windows
	set tabURLs to URL of tabs of windows
	repeat with windowIndex from 1 to length of windowIds
		set windowTitles to item windowIndex of tabTitles
		set windowURLs to item windowIndex of tabURLs
		repeat with tabIndex from 1 to length of windowTitles
			if (item tabIndex of windowTitles contains "${pattern}") or (item tabIndex of windowURLs contains "${pattern}") then
				set windowId to item windowIndex of windowIds
				set current tab of window id windowId to tab tabIndex of window id windowId
				set index of window id windowId to 1
				return true
			end if
		end repeat
	end repeat
	return false`,
		);
		return found === true;
	},

	async isFocusedOn(app, text) {
		const pattern = escapeForAppleScript(text);
		const found = await runInBrowser(
			app,
			`
	if (count of windows) is 0 then
		return false
	end if
	if (name of current tab of front window contains "${pattern}") or (URL of current tab of front window contains "${pattern}") then
		return true
	end if
	return false`,
		);
		return found === true;
	},

	async openURL(app, address) {
		const url = escapeForAppleScript(address);
		await runInBrowser(
			app,
			`
	if (count of windows) is 0 then
		make new document with properties {URL:"${url}"}
	else
		tell front window to set current tab to (make new tab with properties {URL:"${url}"})
		set index of front window to 1
	end if`,
		);
	},
};

async function selectTabOrOpenURL(browser: BrowserTabs, target: FocusTarget, text: string): Promise<void> {
	if (await browser.focus(target.app, text)) return;
	if (target.url === undefined) {
		log.e(`no url to open for ${target.app} tab ${target.tab}`);
		return;
	}
	await browser.openURL(target.app, target.url);
}

function focusPreviousOrHide(app: HSApplication): void {
	const previous = focusHistory.previousWindow();
	if (previous) {
		focusWindow(previous);
		return;
	}
	app.hide();
}

function rotateWindows(app: HSApplication): void {
	// Listed front to back, so the last one was used the longest ago.
	const appWindows = app.allWindows.filter((win) => win.role === "AXWindow");
	if (appWindows.length <= 1) {
		focusPreviousOrHide(app);
		return;
	}
	focusWindow(appWindows[appWindows.length - 1]);
}

async function openTarget(browser: BrowserTabs, target: FocusTarget): Promise<void> {
	if (!(await hs.application.launchOrFocus(target.app))) {
		log.e(`Failed to launch or focus: ${target.app}`);
		return;
	}
	const text = matchText(target);
	if (text !== undefined) await selectTabOrOpenURL(browser, target, text);
	hs.timer.doAfter(0.1, () => {
		const win = hs.window.focusedWindow();
		if (win) mouseToCenter(win);
	});
}

export const focus = {
	watcher,

	// Opens the app or focuses its window. If its window is already focused it cycles
	// between the other windows of the app, and when there are none it moves the focus
	// to the previous window.
	// With a tab or a url, the app must be Safari or a Chromium browser such as Brave
	// or Chrome. It focuses that tab, or opens the url when no tab matches.
	async launchOrFocusOrRotate(target: FocusTarget): Promise<void> {
		const browser = target.app === "com.apple.Safari" ? safariTabs : chromiumTabs;

		const app = hs.window.focusedWindow()?.application;
		if (!app || app.bundleID !== target.app) {
			await openTarget(browser, target);
			return;
		}

		const text = matchText(target);
		if (text === undefined) {
			rotateWindows(app);
			return;
		}

		if (await browser.isFocusedOn(target.app, text)) {
			focusPreviousOrHide(app);
			return;
		}
		await selectTabOrOpenURL(browser, target, text);
	},

	// Focuses win and moves the mouse into it. If win is already focused it cycles
	// between the other windows of its app, and when there are none it moves the
	// focus to the previous window.
	focusOrRotate(win: HSWindow): void {
		const app = win.application;
		if (app && hs.window.focusedWindow()?.id === win.id) {
			rotateWindows(app);
			return;
		}
		focusWindow(win);
	},
};
