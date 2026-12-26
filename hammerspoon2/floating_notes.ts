import { logger } from "./Spoons/Clay/log";
import { Tasks } from "./tasks";

const log = logger("floatingNotes");

const APP_NAME = "Notes Obsidian";
const APP_PATH = `${hs.fs.homeDirectory()}/Applications/${APP_NAME}.app`;
const BUNDLE_ID = "com.glyphack.notes.obsidian";
// Started without its data folder, the app replaces its own process to add it.
// Hammerspoon then cannot see its windows.
const APP_ARGS = [
	`--user-data-dir=${hs.fs.homeDirectory()}/Library/Application Support/notes-obsidian`,
	"--use-mock-keychain",
];
const SIZE = { w: 480, h: 560 };
const MARGIN = { right: 40, top: 100 };
const WINDOW_POLL_SECONDS = 0.05;
const WINDOW_TIMEOUT_SECONDS = 15;
const ALERT_SECONDS = 2;

// Shows and hides the small floating notes app made by floating-notes/build.sh.
export const NotesApp = {
	// timer that runs until the started app has a window
	waiting: null as HSTimer | null,

	window(): HSWindow | null {
		const app = hs.application.matchingBundleID(BUNDLE_ID);
		if (!app) {
			return null;
		}
		return app.mainWindow ?? app.allWindows[0] ?? null;
	},

	settingsKey(screen: HSScreen): string {
		return `floatingNotes.${BUNDLE_ID}.${screen.uuid}`;
	},

	rememberFrame(win: HSWindow): void {
		const screen = win.screen;
		const frame = win.frame;
		// A window that is outside every screen has none.
		if (!screen || !frame) {
			return;
		}
		hs.userdefaults.set(this.settingsKey(screen), frame.toJSON());
	},

	frameOn(screen: HSScreen): HSRect {
		const area = screen.frame;
		const saved: { x: number; y: number; w: number; h: number } | null = hs.userdefaults.get(
			this.settingsKey(screen),
		);
		if (saved) {
			// The screen can be smaller than when the window was last on it.
			return new HSRect(saved.x, saved.y, saved.w, saved.h).fit(area);
		}
		return new HSRect(area.x + area.w - SIZE.w - MARGIN.right, area.y + MARGIN.top, SIZE.w, SIZE.h);
	},

	// macOS ignores hide() and unhide() for an app without a Dock icon, but it
	// follows isHidden. focus() is not used because it acts on the window again
	// after 0.3 seconds, which shows an app that was hidden in the meantime.
	show(win: HSWindow, screen: HSScreen): void {
		const app = win.application;
		if (!app) {
			return;
		}
		app.isHidden = false;
		win.moveAndResize(this.frameOn(screen), 0);
		win.becomeMain();
		app.setFrontmost();
	},

	launch(screen: HSScreen): void {
		const args = ["-a", APP_PATH, "--args", ...APP_ARGS];
		Tasks.run({ path: "/usr/bin/open", args }, (result) => {
			if (!result.ok) {
				hs.ui
					.alert(`Could not open ${APP_NAME}. If it is missing, run scripts/setup.sh`)
					.duration(ALERT_SECONDS)
					.show();
			}
		});

		const deadline = hs.timer.secondsSinceEpoch() + WINDOW_TIMEOUT_SECONDS;
		this.waiting = hs.timer.waitUntil(
			() => this.window() !== null || hs.timer.secondsSinceEpoch() > deadline,
			() => {
				this.waiting = null;
				const win = this.window();
				if (!win) {
					log.e(`${APP_NAME} opened no window`);
					return;
				}
				this.show(win, screen);
			},
			WINDOW_POLL_SECONDS,
		);
	},

	// Hides the window when it has the focus, otherwise brings it to the screen
	// that is in use.
	toggle(): void {
		if (this.waiting) {
			return;
		}

		const screen = hs.screen.main();
		if (!screen) {
			return;
		}
		const win = this.window();
		const app = win?.application;
		if (!win || !app) {
			this.launch(screen);
			return;
		}

		this.rememberFrame(win);
		if (win.isFocused) {
			app.isHidden = true;
			return;
		}
		this.show(win, screen);
	},
};
