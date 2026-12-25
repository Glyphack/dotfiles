import { logger } from "./log";

const log = logger("clay.autostart");

const HIDE_DELAY = 2;
const PROCESS_KEY = "clay.autostart.process";

function isMenuBarApp(appPath: string): boolean {
	const flag = hs.plist.fromFile(`${appPath}/Contents/Info.plist`)?.LSUIElement;
	return flag === true || flag === 1 || flag === "1";
}

function open(bundleID: string, hidden: boolean): void {
	const args = hidden ? ["-g", "-j", "-b", bundleID] : ["-g", "-b", bundleID];
	hs.task.runAsync("/usr/bin/open", args).catch((error) => {
		log.e(`could not start ${bundleID}: ${error.stderr || error.message}`);
	});
}

function running(bundleID: string): HSApplication | null {
	return hs.application.matchingBundleID(bundleID);
}

// True when this is a config reload. The process stays the same then.
function isReload(): boolean {
	const process = hs.appinfo.pid;
	const before = hs.userdefaults.get(PROCESS_KEY);
	hs.userdefaults.set(PROCESS_KEY, process);
	return before === process;
}

const reloaded = isReload();

export const autostart = {
	// Starts each app in bundleIDs that is not running yet and hides it a moment
	// later. Menu bar apps are started but never hidden. Apps that are not installed
	// are skipped with a warning. Does nothing on a config reload, so an app that
	// was quit since then stays closed.
	launch(bundleIDs: string[]): void {
		if (reloaded) return;
		const toHide: string[] = [];
		for (const bundleID of bundleIDs) {
			const path = hs.application.pathForBundleID(bundleID);
			if (!path) {
				log.w(`${bundleID} is not installed, not starting it`);
			} else if (!running(bundleID)) {
				const hidden = !isMenuBarApp(path);
				open(bundleID, hidden);
				if (hidden) toHide.push(bundleID);
			}
		}
		hs.timer.doAfter(HIDE_DELAY, () => {
			for (const bundleID of toHide) {
				running(bundleID)?.hide();
			}
		});
	},
};
