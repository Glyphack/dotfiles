import { HubApi } from "./api";
import { Hub } from "./hub";
import type { HubOptions } from "./hub";
import { JsonReader } from "./json";
import { Panel } from "./panel";
import { Session } from "./session";
import type { SessionSettings, SessionStatus } from "./session";
import { Util } from "./util";

type OverlayOptions = Partial<SessionSettings>;
type Hotkey = [mods: string[], key: string];

// All optional. hotkey opens and closes the panel. menubar adds a menu bar
// icon that does the same. hub false leaves the hub process alone.
interface RunOptions {
	hotkey?: Hotkey;
	menubar?: boolean;
	hub?: HubOptions | false;
	overlay?: OverlayOptions;
}

interface KoboDraw {
	_debug: { session: Session | null; decode: typeof JsonReader.decode; api: typeof api; panel: Panel };
	run(opts?: RunOptions): Promise<KoboDraw>;
	shutdown(reason: "reload" | "quit"): void;
}

type OverlayDefaults = Omit<SessionSettings, "url"> & { url: string | null };

const OVERLAY_DEFAULTS: OverlayDefaults = {
	url: null,
	screen: null,
	alpha: 1.0,
	mapping: "fit",
	strokeScale: 1.0,
	colorOverride: null,
	background: null,
	level: "screenSaver",
	onStatus: null,
};

const DEFAULT_HOTKEY: Hotkey = [["cmd", "ctrl", "alt"], "p"];

let session: Session | null = null;
let panelHotkey: HSHotkey | null = null;
let menuIcon: HSMenuBarItem | null = null;
// What to do when run could not start the overlay, shown in the panel.
let problem: string | null = null;
// The overlay options of the last api.start.
let overlayOpts: OverlayOptions | undefined;

// How long an alert stays, in seconds. The one that says the hub's info
// cannot be read stays longer.
const ALERT_SECONDS = 2;
const INFO_ALERT_SECONDS = 10;

const UNKNOWN_ADDRESS = "the hub's address is not known; see the alert at the start";

function alert(text: string, seconds = ALERT_SECONDS): void {
	hs.ui.alert(text).duration(seconds).show();
}

// The WebSocket address of the hub, or null when it is not known.
function hubUrl(): string | null {
	return session?.settings.url ?? OVERLAY_DEFAULTS.url;
}

// The address of the hub's live page, without the token, or null when the
// hub's address is not known.
function liveUrl(): string | null {
	const base = Util.liveBase(hubUrl());
	return base === null ? null : `${base}/`;
}

function hubApi(): HubApi {
	return new HubApi(Util.httpBase(hubUrl()), Hub.token);
}

// The actions the panel runs, all on the running overlay session.
const api = {
	// Creates the overlay and connects to the hub. Calling it again restarts
	// with the new options.
	start(opts?: OverlayOptions): void {
		api.stop();
		overlayOpts = opts;
		session = new Session(Util.merged(OVERLAY_DEFAULTS, opts) as SessionSettings, Hub.token);
		session.onCapture = (capturing) => panel.conceal(capturing);
		obj._debug.session = session;
		session.start();
	},

	stop(): void {
		if (!session) return;
		session.stop();
		session = null;
		obj._debug.session = null;
	},

	// Shows or hides the ink on the Mac screen.
	setVisible(visible: boolean): void {
		session?.setVisible(visible);
	},

	// Empties the overlay. New strokes and the next full note draw again.
	clear(): void {
		session?.clear();
	},

	// Moves the overlay and its frame to the next screen. The frame keeps its
	// relative position and size.
	nextScreen(): void {
		session?.nextScreen();
	},

	// Shows or hides the frame outline with its move and resize handles. The
	// tablet maps onto the frame either way.
	showFrame(visible: boolean): void {
		session?.showFrame(visible === true);
	},

	// Puts the frame back to its default, a tablet shaped rectangle centred on
	// the overlay screen, and saves it.
	resetFrame(): void {
		session?.resetFrame();
	},

	// Asks the hub to have the tablet stream pen hover positions, or to stop.
	setHover(on: boolean): boolean {
		return session?.setHover(on) ?? false;
	},

	// Captures the screen area under the frame and sends it to the tablet as
	// the background of the shown note.
	sendScreen(): void {
		session?.sendScreen(null, false);
	},

	clearBackground(): void {
		session?.clearBackground();
	},

	// Asks the hub for the note the tablet shows, which draws its ink again.
	follow(): void {
		session?.follow();
	},

	liveUrl(): string {
		return liveUrl() ?? UNKNOWN_ADDRESS;
	},

	// Opens the live page in the default browser with the local token after
	// the #, which the page saves and removes from the address bar. The part
	// after the # is never sent to the server. Without a readable token the
	// page opens plain and asks for the token itself.
	openLivePage(): void {
		const url = liveUrl();
		if (url === null) {
			alert(`kobodraw: ${UNKNOWN_ADDRESS}`);
			return;
		}
		const [token, err] = Hub.token.read();
		if (token === null) {
			Util.log(`${err}; opening the live page without it`);
			hs.urlevent.openURL(url);
			return;
		}
		hs.urlevent.openURL(`${url}#t=${token}`);
	},

	// Opens the report folder from the resolved hub info in Finder.
	async openReports(): Promise<void> {
		const [ok, err] = await Hub.openReports();
		if (!ok) alert(`kobodraw: ${err}`);
	},

	status(): SessionStatus | { running: false; problem: string | null } {
		if (!session) return { running: false, problem };
		return session.status();
	},

	// Asks the hub for the paired tablets. callback gets the list, each entry
	// { id, name, added, connected } with added in unix seconds, or null and the
	// reason.
	listTablets(callback: Parameters<HubApi["tablets"]>[0]): void {
		hubApi().tablets(callback);
	},

	// Makes the hub forget a tablet and close its connections. callback gets
	// true, or false and the reason.
	forgetTablet(id: string, callback: Parameters<HubApi["forgetTablet"]>[1]): void {
		hubApi().forgetTablet(id, callback);
	},

	// Opens pairing on the hub for a few minutes; status then holds the seconds
	// left as pairSeconds. callback gets the seconds, or null and the reason.
	armPairing(callback: Parameters<HubApi["armPairing"]>[0]): void {
		hubApi().armPairing((seconds, err) => {
			if (session && seconds != null) session.pairing.opened(seconds);
			callback(seconds, err);
		});
	},

	restartHub: Hub.restart,
};

const panel = new Panel(api);

Hub.overlayStatus = () => session?.connection.status ?? "not started";

// Restart hub found new addresses: the overlay connects to the new one,
// unless its url was given in the overlay options.
Hub.infoChanged = (info) => {
	OVERLAY_DEFAULTS.url = info.ws;
	if (session && session.settings.url !== Util.merged(OVERLAY_DEFAULTS, overlayOpts).url) {
		Util.log(`the hub's address changed; the overlay connects to ${info.ws}`);
		api.start(overlayOpts);
	}
};

// Binds the hotkey, replacing the previous binding.
function bindPanel(mods: string[], key: string): void {
	panelHotkey?.destroy();
	panelHotkey = hs.hotkey.bind(mods, key, () => panel.toggle());
}

// The menu bar icon: a tablet with a pen stroke on it.
function iconImage(): HSImage | null {
	const c = hs.canvas.create({ x: 0, y: 0, w: 18, h: 18 });
	const black = { red: 0, green: 0, blue: 0, alpha: 1 };
	c.appendElements([
		{
			type: "rectangle",
			action: "stroke",
			strokeColor: black,
			strokeWidth: 1.5,
			roundedRectRadii: 2.5,
			frame: { x: 3, y: 1.5, w: 12, h: 15 },
		},
		{
			type: "segments",
			action: "stroke",
			strokeColor: black,
			strokeWidth: 1.5,
			coordinates: [{ x: 6, y: 11.5 }, { x: 8, y: 6.5 }, { x: 9.5, y: 11.5 }, { x: 12, y: 6.5 }],
		},
	]);
	const image = c.imageFromCanvas();
	c.destroy();
	// The menu bar gives a template image its own color, light or dark.
	if (image) image.template = true;
	return image;
}

// Adds the menu bar icon, or removes the one an earlier run added.
function showMenuIcon(on: boolean): void {
	if (menuIcon && !on) {
		menuIcon.destroy();
		menuIcon = null;
	}
	if (menuIcon || !on) return;
	menuIcon = hs.menubar.create();
	menuIcon.setIcon(iconImage());
	menuIcon.setTooltip("KoboDraw");
	menuIcon.setClickCallback(() => panel.toggle());
}

const obj: KoboDraw = {
	// For testing from the console: _debug.session is the running session, so
	// session.receive('{"t":"hover","x":100,"y":100}') feeds a message.
	_debug: { session: null, decode: JsonReader.decode, api, panel },

	// Starts the hub, starts the overlay hidden, binds the panel's hotkey and,
	// once the hub answers, prints in the console where everything is. Calling
	// it again restarts the overlay with the new options.
	//
	// When the hub's info cannot be read (the hub binary is missing or too
	// old, or an option is wrong), an alert and the panel say what to do
	// and only the panel works; with hub false the overlay still starts when
	// overlay.url is given.
	async run(opts = {}) {
		const [mods, key] = opts.hotkey ?? DEFAULT_HOTKEY;
		bindPanel(mods, key);
		showMenuIcon(opts.menubar === true);
		const [, err] = await Hub.start(opts.hub);
		const info = Hub.info();
		const url = info?.ws ?? (opts.hub === false ? opts.overlay?.url : null);
		problem = url ? null : (err ?? null);
		if (!url) {
			alert(`kobodraw: ${err}`, INFO_ALERT_SECONDS);
			return obj;
		}
		OVERLAY_DEFAULTS.url = url;
		api.start(opts.overlay);
		if (info) Hub.announce();
		return obj;
	},

	// Saves the frame when it is being dragged and closes the connection.
	shutdown() {
		api.stop();
	},
};

export = obj;
