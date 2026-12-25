import type { Clay } from "./config";

const RELOAD_DELAY_SECONDS = 0.3;
const WATCHED_EXTENSIONS = [".js", ".html", ".css"];
// Seconds to wait for an app that does not answer questions about its windows.
// Everything in Hammerspoon stands still during that time.
const WINDOW_TIMEOUT_SECONDS = 1;
const ERROR_ALERT_SECONDS = 8;

hs.accessibilityTimeout = WINDOW_TIMEOUT_SECONDS;

let reloadTimer: HSTimer | null = null;

hs.permissions.requestAccessibility()
hs.permissions.requestEventPosting()
hs.permissions.requestScreenRecording()
hs.permissions.requestLocation()
hs.permissions.requestNotifications()

function reloadOnChange(paths: string[]): void {
	if (!paths.some((path) => WATCHED_EXTENSIONS.some((extension) => path.endsWith(extension)))) {
		return;
	}
	reloadTimer?.stop();
	reloadTimer = hs.timer.doAfter(RELOAD_DELAY_SECONDS, () => hs.reload());
}

const configDir = hs.fs.pathToAbsolute(hs.appinfo.configDir) ?? hs.appinfo.configDir;
hs.fs.createPathWatcher(configDir).setCallback(reloadOnChange).start();

require("./toast");

// Clay load DO NOT EDIT
hs.ipc.start();
let clay: Clay | null = null;
if (hs.spoons.installed().some((spoon) => spoon.name === "Clay")) {
	clay = hs.spoons.load("Clay") as unknown as Clay;
} else {
	console.log("clay is not installed on this machine, its Hammerspoon shortcuts stay off");
}
// Clay load DO NOT EDIT

try {
	const config: typeof import("./config") = require("./config");
	if (clay) {
		config.configure(clay);
	}
} catch (error) {
	console.error(`${error}\n${error instanceof Error ? error.stack : ""}`);
	hs.ui
		.alert(`Hammerspoon config error, fix it and save again:\n${error}`)
		.duration(ERROR_ALERT_SECONDS)
		.show();
}

// Clay apply DO NOT EDIT
if (clay) {
	clay.start();
}
// Clay apply DO NOT EDIT
