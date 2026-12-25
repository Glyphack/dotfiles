import { audio } from "./audio";
import { autostart } from "./autostart";
import { BookmarkChooser } from "./bookmark_chooser";
import { define } from "./define";
import { focus } from "./focus";
import { micMute } from "./mic_mute";
import { mouseScroll } from "./mouse_scroll";
import { window } from "./window";
import { WindowChooser } from "./window_chooser";

interface Hotkey {
	mods: string[];
	// a key name, or a key code when it is a number
	key: string | number;
	// what the shortcut does, printed by showShortcuts
	desc?: string;
	// null turns off the default on the same keys
	fn: (() => void) | null;
}

function defaultHotkeys(clay: Clay): Hotkey[] {
	const hyper = clay.HYPER;
	return [
		{ mods: hyper, key: "a", desc: "snap left", fn: clay.window.left },
		{ mods: hyper, key: "d", desc: "snap right", fn: clay.window.right },
		{ mods: hyper, key: "w", desc: "snap top", fn: clay.window.top },
		{ mods: hyper, key: "s", desc: "snap bottom", fn: clay.window.bottom },
		{ mods: hyper, key: "c", desc: "center window", fn: clay.window.center },
		{ mods: hyper, key: "i", desc: "fill the screen", fn: clay.window.maximize },
		{ mods: hyper, key: "g", desc: "show grid", fn: clay.window.grid },
		{ mods: hyper, key: "]", desc: "move to next screen", fn: clay.window.nextScreen },
		{ mods: hyper, key: "[", desc: "move to previous screen", fn: clay.window.previousScreen },
		{ mods: hyper, key: "m", desc: "choose window", fn: () => clay.windowChooser.toggle() },
		{ mods: hyper, key: "b", desc: "choose bookmark", fn: () => clay.bookmarkChooser.toggle() },
		{
			mods: hyper,
			key: "j",
			desc: "Brave Browser",
			fn: () => {
				clay.focus.launchOrFocusOrRotate({ app: "com.brave.Browser" });
			},
		},
		{
			mods: hyper,
			key: "k",
			desc: "WezTerm",
			fn: () => {
				clay.focus.launchOrFocusOrRotate({ app: "com.github.wez.wezterm" });
			},
		},
		{
			mods: hyper,
			key: "n",
			desc: "Raycast notes",
			fn: () => {
				hs.urlevent.openURL("raycast://extensions/raycast/raycast-notes/raycast-notes");
			},
		},
		{ mods: hyper, key: "t", desc: "toggle mic mute", fn: clay.micMute.toggle },
		{ mods: hyper, key: "\\", desc: "look up or translate", fn: () => clay.define.toggle() },
		{ mods: ["ctrl"], key: 50, desc: "reload config", fn: () => hs.reload() },
	];
}

function keysOf(mods: string[], key: string | number): string {
	const parts = mods.map((mod) => mod.toLowerCase()).sort();
	return [...parts, String(key).toLowerCase()].join("+");
}

function hotkeysOf(clay: Clay): Hotkey[] {
	const hotkeys = defaultHotkeys(clay);
	for (const mapping of clay.mappings) {
		const wanted = keysOf(mapping.mods, mapping.key);
		const index = hotkeys.findIndex((existing) => keysOf(existing.mods, existing.key) === wanted);
		if (!mapping.fn) {
			if (index !== -1) hotkeys.splice(index, 1);
		} else if (index !== -1) {
			hotkeys[index] = mapping;
		} else {
			hotkeys.push(mapping);
		}
	}
	return hotkeys;
}

function enableWhenFree(entry: Hotkey): void {
	const hotkey = hs.hotkey.create(entry.mods, entry.key, entry.fn);
	if (!hotkey) return;

	const wanted = keysOf(hotkey.mods, hotkey.keyCode);
	if (hs.hotkey.getHotkeys().some((taken) => keysOf(taken.mods, taken.keyCode) === wanted)) {
		hotkey.destroy();
		return;
	}
	hotkey.enable();
}

class Clay {
	// the modifier set the shortcuts use
	HYPER = ["cmd", "ctrl", "alt"];

	window = window;
	focus = focus;
	windowChooser = WindowChooser;
	bookmarkChooser = BookmarkChooser;
	micMute = micMute;
	mouseScroll = mouseScroll;
	autostart = autostart;
	audio = audio;
	define = define;

	// the shortcuts added with map, applied over the defaults when Clay starts
	mappings: Hotkey[] = [];

	constructor() {
		this.windowChooser.init(this);
		this.bookmarkChooser.init(this);
	}

	// Adds a shortcut. mods is a list of modifier keys, such as clay.HYPER or
	// ["cmd", "shift"], and key is the key, such as "u". A shortcut on the same keys
	// as an earlier one replaces it, so a default can be given a new action. A null
	// fn removes the shortcut on those keys, so a default can be turned off.
	map(mods: string[], key: string | number, fn: (() => void) | null, desc?: string): this {
		this.mappings.push({ mods, key, desc, fn });
		return this;
	}

	// Prints every shortcut bound when Clay starts to the Hammerspoon console.
	showShortcuts(): this {
		console.log("=== Shortcuts ===");
		for (const entry of hotkeysOf(this)) {
			const keys = [...entry.mods, entry.key].join("+");
			console.log(`  ${keys.padEnd(20)}  ${entry.desc ?? ""}`);
		}
		return this;
	}

	start(): this {
		for (const entry of hotkeysOf(this)) {
			enableWhenFree(entry);
		}
		this.mouseScroll.start();
		this.audio.start();
		return this;
	}
}

const obj = new Clay();

export = obj;
