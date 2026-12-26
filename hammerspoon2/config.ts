import { Clipboard } from "./clipboard";
import { startCobble } from "./cobble";
import { NotesApp } from "./floating_notes";
import { FocusTimer } from "./focus_timer";
import { Launcher } from "./launcher";
import { Screenshot } from "./screenshot";
import { Sound } from "./sound";
import { DelayedTimer } from "./Spoons/Clay/delayed";
import { logger } from "./Spoons/Clay/log";
import { Tasks } from "./tasks";

export type Clay = typeof import("./Spoons/Clay/init");
type KoboDraw = typeof import("./Spoons/KoboDraw/init");

const log = logger("hammerspoon");

const MODEL_KEY = "mac.modelName";

// Returns the name of this kind of Mac, such as "Mac mini". It is saved, because
// asking macOS for it is slow.
async function modelName(): Promise<string | null> {
	const saved: string | null = hs.userdefaults.get(MODEL_KEY);
	if (saved) {
		return saved;
	}
	let hardware: { stdout: string };
	try {
		hardware = await hs.task.runAsync("/usr/sbin/system_profiler", ["SPHardwareDataType"]);
	} catch {
		return null;
	}
	const name = hardware.stdout.match(/Model Name: ([^\n]+)/)?.[1] ?? null;
	if (name) {
		hs.userdefaults.set(MODEL_KEY, name);
	}
	return name;
}

// The Mac mini stays at home, so it is the one that controls the lights.
async function isMacMini(): Promise<boolean> {
	return (await modelName()) === "Mac mini";
}

const HYPER_SHIFT = ["cmd", "ctrl", "alt", "shift"];

const SCRIPTS_DIR = `${hs.fs.homeDirectory()}/Programming/dotfiles/bin`;
const ADD_HIGHLIGHT = `${SCRIPTS_DIR}/add-highlight.sh`;
const WORDS_TAG = "w";

const MACBOOK_MONITOR = "Built-in Retina Display";

// Makes the external monitor the primary screen when one is connected.
function useExternalMonitor(): void {
	const external = hs.screen.all().find((screen) => screen.name !== MACBOOK_MONITOR);
	if (!external || external.id === hs.screen.primary()?.id) {
		return;
	}
	log.i(`Setting ${external.name} as primary`);
	external.setPrimary();
}

// The console hides messages below this level: 10 is debug, 20 info, 30 warning, 40 error.
const CONSOLE_LOG_LEVEL = 20;

const HOME_WIFI = "tardis";
const HUE_LIGHTS_ON_START_HOUR = 18;
const HUE_LIGHTS_ON_END_HOUR = 23;
const HUE_EVENING_BRIGHTNESS = 127;
const FISH_SHELL = "/opt/homebrew/bin/fish";

function fishRunCommand(command: string): void {
	Tasks.run({ path: FISH_SHELL, args: ["-lc", command] }, (result) => {
		if (!result.ok) {
			log.w(`${command} failed: ${result.message}`);
		}
	});
}

async function bluetoothOn(): Promise<boolean> {
	try {
		const bluetooth = await hs.task.runAsync("/usr/sbin/system_profiler", ["SPBluetoothDataType"]);
		return bluetooth.stdout.includes("State: On");
	} catch {
		return false;
	}
}

async function hueEnableAlarms(): Promise<void> {
	if (await bluetoothOn()) {
		fishRunCommand("hue_auto_alarm.py");
	}
}

async function hueTurnOn(): Promise<void> {
	const hour = new Date().getHours();
	if (hour < HUE_LIGHTS_ON_START_HOUR || hour >= HUE_LIGHTS_ON_END_HOUR || !(await bluetoothOn())) {
		return;
	}
	fishRunCommand(`huec power on && huec brightness set ${HUE_EVENING_BRIGHTNESS}`);
}

const WIFI_CONNECT_DELAY_SECONDS = 3;

async function checkHomeWifi(): Promise<void> {
	if (hs.wifi.currentNetwork() !== HOME_WIFI) {
		const output = hs.audiodevice.defaultOutputDevice();
		if (output) {
			output.muted = true;
		}
		return;
	}

	if (await isMacMini()) {
		await hueEnableAlarms();
	}
}

const wifiCheckTimer = new DelayedTimer(WIFI_CONNECT_DELAY_SECONDS, checkHomeWifi);

async function onWake(event: HSPowerEvent): Promise<void> {
	log.i(`event: ${event}`);
	wifiCheckTimer.start();
	if (await isMacMini()) {
		await hueTurnOn();
	}
}

export function configure(clay: Clay): void {
	// Hammerspoon has no function to change this setting.
	Tasks.run({
		path: "/usr/bin/defaults",
		args: ["write", hs.appinfo.bundleIdentifier, "minimumLogLevel", "-int", `${CONSOLE_LOG_LEVEL}`],
	}, (result) => {
		if (!result.ok) {
			log.w(`setting the console log level failed: ${result.message}`);
		}
	});

	clay.map(clay.HYPER, "u", () => {
		clay.focus.launchOrFocusOrRotate({ app: "org.qutebrowser.qutebrowser" });
	}, "qutebrowser");
	clay.map(clay.HYPER, "o", () => {
		clay.focus.launchOrFocusOrRotate({ app: "md.obsidian" });
	}, "Obsidian");
	clay.map(clay.HYPER, "y", () => {
		clay.focus.launchOrFocusOrRotate({ app: "com.hnc.Discord" });
	}, "Discord");
	clay.map(clay.HYPER, "0", () => {
		clay.focus.launchOrFocusOrRotate({
			app: "com.brave.Browser",
			url: "https://web.telegram.org/a/",
		});
	}, "Telegram");

	clay.map(clay.HYPER, "h", () => {
		clay.windowChooser.toggle();
	}, "Window Switcher");
	clay.map(clay.HYPER, "m", null, "");

	clay.map(clay.HYPER, "n", () => {
		NotesApp.toggle();
	}, "floating notes");

	// Screenshots
	const screenshot = new Screenshot();
	clay.map(clay.HYPER, "3", () => {
		screenshot.region();
	}, "screenshot region");
	clay.map(HYPER_SHIFT, "3", () => {
		screenshot.fullScreen();
	}, "screenshot full screen");
	clay.map(clay.HYPER, "4", () => {
		screenshot.window();
	}, "screenshot window");
	clay.map(clay.HYPER, "5", () => {
		screenshot.annotateLast();
	}, "annotate last screenshot");

	// Word lookup
	clay.define.addLanguage({ code: "nl", name: "Dutch", dictionary: "Nederlands|Prisma", translate: true });
	clay.define.addLanguage({ code: "fa", name: "Persian", translate: true });
	clay.define.addAction({
		label: "Add to words",
		fn: (word, done) => {
			Tasks.run({ path: ADD_HIGHLIGHT, args: [word, WORDS_TAG] }, (result) => {
				if (!result.ok) {
					log.w(`adding ${word} to words failed: ${result.message}`);
				}
				done(result.ok, result.ok ? "Added" : "Failed");
			});
		},
	});

	// One search box for windows, tabs, apps, scripts and bookmarks
	const launcher = new Launcher({ clay, scripts: SCRIPTS_DIR });

	// Everything copied in the last two days
	const clipboard = new Clipboard({ ocrScript: `${SCRIPTS_DIR}/ocr.swift` });
	clay.map(clay.HYPER, "l", () => {
		clipboard.toggle();
	}, "clipboard history");

	// local.ts only exists on some Macs.
	if (hs.fs.exists(`${__dirname}/local.js`)) {
		try {
			require("./local").configure(clay);
		} catch (error) {
			log.e(`local config failed: ${error}`);
		}
	}

	// Set after the local config, so it wins over a shortcut on the same keys there.
	clay.map(clay.HYPER, "space", () => {
		launcher.toggle();
	}, "switch or open");

	clay.showShortcuts();

	clay.autostart.launch([
		"com.todoist.mac.Todoist",
		"com.glyphack.whispertron",
		"app.monitorcontrol.MonitorControl",
	]);

	// Sound
	const sound = new Sound({
		output: [
			"Zgmicro AUDIO",
			"WH-1000XM5",
			"Farbod's JBL Flip 6",
			"External Headphones",
			"MacBook Pro Speakers",
			"Mac mini Speakers",
		],
		input: [
			"Yeti Stereo Microphone",
			"Anker PowerConf C200",
			"MacBook Pro Microphone",
		],
	});

	// These speakers have no volume control, so they are played to through
	// BlackHole, which has one, and LadioCast passes the sound on.
	sound.route({
		speaker: "Farbod's JBL Flip 6",
		through: "BlackHole 2ch",
	});
	sound.route({
		speaker: "Zgmicro AUDIO",
		through: "BlackHole 2ch",
	});
	sound.start();

	new FocusTimer().start();

	// Connecting a monitor fires several events, so this waits for the last one.
	const screenTimer = new DelayedTimer(0.6, useExternalMonitor);
	hs.screen.on("change", () => {
		screenTimer.start();
	});
	useExternalMonitor();

	// macOS only tells the name of the Wi-Fi network to apps with this permission.
	hs.permissions.requestLocation();
	hs.power.on("screensDidUnlock", () => onWake("screensDidUnlock"));
	hs.power.on("systemDidWake", () => onWake("systemDidWake"));

	// fish takes most of a second to start, so it runs in the background.
	Tasks.run({ path: FISH_SHELL, args: ["-lc", "echo $vault"] }, (result) => {
		const vault = result.output.trimEnd();
		if (!result.ok || vault === "") {
			log.w(`$vault is empty or not set in fish ${result.message}`);
			return;
		}
		startCobble(vault);
		// The local config can start KoboDraw with its own options.
		if ("KoboDraw" in hs.spoons) {
			return;
		}
		const koboDraw = hs.spoons.load("KoboDraw") as unknown as KoboDraw;
		koboDraw.run({
			hotkey: [clay.HYPER, "8"],
			hub: { export: `${vault}/excalidraw` },
		});
	});
}
