import { logger } from "./Spoons/Clay/log";

const log = logger("sound");

const LADIOCAST = "com.kawauso.LadioCast";
// time between clicks, so each menu has opened before an item is picked
const STEP_DELAY = 0.2;
const OPEN_TIMEOUT = 10;
const NO_DEVICE = "No Device";
const BUSES = ["main", "aux 1", "aux 2", "aux 3"];
const INPUTS = 4;
// The controls sit two levels below the window. While the screen sleeps the
// window's element tree can loop back on itself, so the search stops here.
const CONTROLS_MAX_DEPTH = 3;

type Controls = Map<string, HSAXElement>;
type Step = (controls: Controls) => void;

// The window's popups and buttons, keyed by their accessibility description,
// such as "input 1 device" or "main output device". null until the window is up.
function findControls(): Controls | null {
	const app = hs.application.matchingBundleID(LADIOCAST);
	if (!app) {
		return null;
	}
	const windows: HSAXElement[] = app.axElement()?.attributeValue("AXWindows") ?? [];
	const window = windows[0];
	if (!window) {
		return null;
	}
	const controls: Controls = new Map();
	function collect(element: HSAXElement, depth: number): void {
		const name: string | null = element.attributeValue("AXDescription");
		if (name) {
			controls.set(name, element);
		}
		if (depth === CONTROLS_MAX_DEPTH) {
			return;
		}
		for (const child of element.children()) {
			collect(child, depth + 1);
		}
	}
	collect(window, 0);
	if (!controls.has("main output device")) {
		return null;
	}
	return controls;
}

// Two steps that pick title in the popup called name: one opens its menu, the
// next presses the item.
function choose(name: string, title: string): Step[] {
	function open(controls: Controls): void {
		const popup = controls.get(name);
		if (!popup) {
			log.w(`LadioCast has no ${name}`);
			return;
		}
		if (popup.attributeValue("AXValue") === title) {
			return;
		}
		popup.performAction("AXPress");
	}
	function pick(controls: Controls): void {
		const popup = controls.get(name);
		if (!popup || popup.attributeValue("AXValue") === title) {
			return;
		}
		const menu = popup.children()[0];
		if (!menu) {
			log.w(`LadioCast did not open the menu of ${name}`);
			return;
		}
		for (const item of menu.children()) {
			if (item.attributeValue("AXTitle") === title) {
				item.performAction("AXPress");
				return;
			}
		}
		menu.performAction("AXCancel");
		log.w(`LadioCast does not list ${title} in ${name}`);
	}
	return [open, pick];
}

function check(name: string, on: boolean): Step {
	return (controls) => {
		const button = controls.get(name);
		if (!button) {
			log.w(`LadioCast has no ${name}`);
			return;
		}
		if ((Number(button.attributeValue("AXValue")) === 1) === on) {
			return;
		}
		button.performAction("AXPress");
	};
}

class LadioCast {
	started = false;
	timer: HSTimer | null = null;

	// Opens LadioCast if needed and sets it to play through on speaker. Input 1
	// takes through and goes only to the Main bus, the other inputs take nothing,
	// and Main plays on speaker. Settings that are already right are left alone.
	connect(through: string, speaker: string): void {
		if (!hs.application.matchingBundleID(LADIOCAST)) {
			hs.application.launchOrFocus(LADIOCAST);
		}
		this.started = true;

		const steps: Step[] = [];
		steps.push(...choose("input 1 device", through));
		for (const bus of BUSES) {
			steps.push(check(`input 1 ${bus} bus`, bus === "main"));
		}
		for (let input = 2; input <= INPUTS; input++) {
			steps.push(...choose(`input ${input} device`, NO_DEVICE));
		}
		steps.push(...choose("main output device", speaker));
		this.run(steps);
	}

	// Runs steps one at a time, STEP_DELAY apart, once the window is up, then
	// hides LadioCast.
	run(steps: Step[]): void {
		this.timer?.stop();
		const deadline = hs.timer.secondsSinceEpoch() + OPEN_TIMEOUT;
		let controls: Controls | null = null;
		let nextStep = 0;
		const timer = hs.timer.doEvery(STEP_DELAY, () => {
			if (!controls) {
				controls = findControls();
				if (!controls && hs.timer.secondsSinceEpoch() > deadline) {
					log.w("LadioCast did not open its window");
					timer.stop();
				}
				return;
			}
			// performAction throws when LadioCast refuses the action.
			try {
				steps[nextStep](controls);
			} catch (error) {
				log.w(`LadioCast step ${nextStep + 1} failed: ${error}`);
			}
			nextStep += 1;
			if (nextStep < steps.length) {
				return;
			}
			timer.stop();
			hs.application.matchingBundleID(LADIOCAST)?.hide();
		});
		this.timer = timer;
	}

	stop(): void {
		this.timer?.stop();
		if (!this.started) {
			return;
		}
		hs.application.matchingBundleID(LADIOCAST)?.kill();
		this.started = false;
	}
}

const SETTLE_DELAY = 1;

function findInputByName(name: string): HSAudioDevice | undefined {
	return hs.audiodevice.allInputDevices().find((device) => device.name === name);
}

function findOutputByName(name: string): HSAudioDevice | undefined {
	return hs.audiodevice.allOutputDevices().find((device) => device.name === name);
}

function firstConnected(
	names: string[],
	find: (name: string) => HSAudioDevice | undefined,
): HSAudioDevice | null {
	for (const name of names) {
		const device = find(name);
		if (device) {
			return device;
		}
	}
	return null;
}

// Each is a list of device names as shown in the Sound settings, best first.
export interface Devices {
	input?: string[];
	output?: string[];
}

// through is a virtual output device that has a volume control, such as
// "BlackHole 2ch".
export interface Route {
	speaker: string;
	through: string;
}

export class Sound {
	inputs: string[];
	outputs: string[];
	routes = new Map<string, Route>();
	mixer = new LadioCast();
	settleTimer: HSTimer | null = null;

	constructor(devices: Devices) {
		this.inputs = devices.input ?? [];
		this.outputs = devices.output ?? [];
	}

	// Gives the volume keys control over a speaker that has no volume control of
	// its own. While the speaker is the output in use, the Mac plays to through
	// and LadioCast, set up by Hammerspoon, passes the sound on to the speaker.
	// LadioCast is quit when another output takes over.
	route(route: Route): void {
		this.routes.set(route.speaker, route);
	}

	start(): this {
		const applySoon = () => this.applySoon();
		hs.audiodevice.on("dev+", applySoon);
		hs.audiodevice.on("dev-", applySoon);
		this.applySoon();
		return this;
	}

	// Waits for devices to settle, since connecting one fires several events.
	applySoon(): void {
		this.settleTimer?.stop();
		this.settleTimer = hs.timer.doAfter(SETTLE_DELAY, () => this.apply());
	}

	apply(): void {
		firstConnected(this.inputs, findInputByName)?.setDefaultInputDevice();
		const output = firstConnected(this.outputs, findOutputByName);
		if (!output) {
			return;
		}
		const route = this.routes.get(output.name);
		const through = route && findOutputByName(route.through);
		if (!route || !through) {
			if (route) {
				log.w(`${route.through} is not installed, playing to ${output.name} directly`);
			}
			this.mixer.stop();
			output.setDefaultOutputDevice();
			return;
		}
		through.setDefaultOutputDevice();
		this.mixer.connect(route.through, output.name);
	}
}
