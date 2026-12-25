import type { Tablet } from "./api";
import type { Point, Rect } from "./frame";
import type { SessionStatus } from "./session";
import { Switches } from "./switches";
import { Util } from "./util";

const PAGE_FILE = `${__dirname}/panel.html`;
const PORT = "kobodraw"; // webkit.messageHandlers.kobodraw in the page
const POSITION_KEY = "kobodraw.panel";
const WIDTH = 300;
// Only the first guess; the page asks for what it needs.
const HEIGHT = 290;
const MARGIN = 16;
const REFRESH_SECONDS = 1;
const NAME_LIMIT = 64;
const ALERT_SECONDS = 2;

// The actions the panel runs.
export interface PanelApi {
	status(): SessionStatus | { running: false; problem: string | null };
	listTablets(callback: (list: Tablet[] | null, error?: string) => void): void;
	forgetTablet(id: string, callback: (forgotten: boolean, error?: string) => void): void;
	armPairing(callback: (seconds: number | null, error?: string) => void): void;
	setVisible(on: boolean): void;
	showFrame(on: boolean): void;
	setHover(on: boolean): void;
	clear(): void;
	follow(): void;
	resetFrame(): void;
	nextScreen(): void;
	sendScreen(): void;
	clearBackground(): void;
	openLivePage(): void;
	openReports(): void;
	restartHub(): void;
}

interface TabletRow {
	id: string;
	name: string;
	added: string | null;
	connected: boolean;
}

// Everything the page shows.
interface PanelState {
	running: boolean;
	problem: string | null;
	connection: string | null;
	note: string | null;
	overlay: boolean;
	frame: boolean;
	hover: boolean;
	mouse: boolean;
	screen: boolean;
	screens: number;
	tablets: TabletRow[] | null;
	pairSeconds: number | null;
	pairProblem: string | null;
}

// The usable area of the screen a panel at x, y is on, or null when it is on
// none.
function areaAround(x: number, y: number): Rect | null {
	for (const screen of hs.screen.all()) {
		const f = screen.frame;
		if (x >= f.x && x <= f.x + f.w - WIDTH && y >= f.y && y < f.y + f.h - MARGIN) return f;
	}
	return null;
}

// Where the panel opens: where it was left when that is still on a screen,
// else the top right corner of the main screen.
function startPosition(): Point {
	const saved: unknown = hs.userdefaults.get(POSITION_KEY);
	if (Util.isTable(saved) && typeof saved.x === "number" && typeof saved.y === "number" && areaAround(saved.x, saved.y)) {
		return { x: saved.x, y: saved.y };
	}
	const f = hs.screen.main()?.frame;
	if (!f) throw new Error("kobodraw: there is no screen");
	return { x: f.x + f.w - WIDTH - MARGIN, y: f.y + MARGIN };
}

// The small floating window with a switch or a button for every action. The
// page gets one state object and sends back messages { action, value } that
// name a function in Panel.actions. While the panel is open it follows the
// state once a second.
export class Panel {
	api: PanelApi;
	// Made on the first show.
	window: HSUIWindow | null = null;
	webview: UIWebView | null = null;
	timer: HSTimer | null = null;
	// The last list of paired tablets from the hub, null before the first
	// answer or after a failed one.
	tablets: Tablet[] | null = null;
	pairProblem: string | null = null;
	// The last state the page got.
	sent: string | null = null;
	private visible = false;
	private concealed = false;
	private position: Point = { x: 0, y: 0 };
	// The last app in front other than Hammerspoon.
	private lastApp: HSApplication | null = null;

	constructor(api: PanelApi) {
		this.api = api;
	}

	createView(): void {
		const html = hs.fs.read(PAGE_FILE);
		if (html === null) throw new Error(`kobodraw: cannot read ${PAGE_FILE}`);
		this.position = startPosition();
		this.webview = hs.ui.webview();
		this.webview.onMessage(PORT, (body: unknown) => this.receive(body));
		this.window = hs.ui
			.window({ ...this.position, w: WIDTH, h: HEIGHT })
			.windowTitle("KoboDraw")
			.miniaturizable(false)
			.allowResize(false)
			.level("floating")
			.behaviorList(["canJoinAllSpaces", "fullScreenAuxiliary"])
			.acceptFirstClick(true)
			.webview(this.webview)
			// Also runs when the close button is pressed.
			.onHide(() => {
				if (!this.concealed) this.hide();
			});
		this.webview.loadHTML(html);
		hs.application.on("didActivate", (app) => this.rememberApp(app));
	}

	private rememberApp(app: HSApplication | null): void {
		if (app && app.pid !== hs.appinfo.pid) this.lastApp = app;
	}

	isVisible(): boolean {
		return this.visible;
	}

	show(): void {
		if (!this.window) this.createView();
		const wasVisible = this.visible;
		this.visible = true;
		if (!wasVisible) this.rememberApp(hs.application.frontmost());
		if (!this.concealed) this.window?.show();
		// Escape reaches the page only while Hammerspoon is in front. The panel
		// is on screen by now, so it is the window that comes forward.
		if (!wasVisible) hs.application.fromPID(hs.appinfo.pid)?.setFrontmost();
		this.pairProblem = null;
		this.refresh();
		this.stopTimer();
		this.timer = hs.timer.doEvery(REFRESH_SECONDS, () => this.refresh());
	}

	hide(): void {
		if (!this.visible) return;
		this.visible = false;
		this.window?.hide();
		this.savePosition();
		this.stopTimer();
		if (hs.application.frontmost()?.pid === hs.appinfo.pid) this.lastApp?.activate();
	}

	toggle(): void {
		if (this.isVisible()) {
			this.hide();
			return;
		}
		this.show();
	}

	stopTimer(): void {
		this.timer?.stop();
		this.timer = null;
	}

	// Takes the panel off the screen while it is captured. It still counts as
	// open, and showing it again brings no other app's focus here.
	conceal(concealed: boolean): void {
		this.concealed = concealed;
		if (!this.visible) return;
		if (concealed) this.window?.hide();
		else this.window?.show();
	}

	// A window does not tell when it is moved, so this runs once a second while
	// the panel is open and when it closes.
	private savePosition(): void {
		if (!this.window) return;
		const { x, y } = this.window.getFrame();
		if (x === this.position.x && y === this.position.y) return;
		this.position = { x, y };
		hs.userdefaults.set(POSITION_KEY, this.position);
	}

	// Gives the window the height the page needs, and moves it up when it would
	// reach below its screen. short is how many points the page is short of,
	// negative when it has room to spare.
	grow(short: number): void {
		if (!this.window) return;
		const at = this.window.getFrame();
		const h = at.h + short;
		const area = areaAround(at.x, at.y);
		const y = area ? Math.max(area.y, Math.min(at.y, area.y + area.h - h)) : at.y;
		this.window.setFrame({ x: at.x, y, w: at.w, h });
	}

	// The tablets as the page shows them, or null when the list is not known.
	tabletRows(): TabletRow[] | null {
		if (!this.tablets) return null;
		return this.tablets
			.filter((tablet) => Util.isTable(tablet) && tablet.id != null)
			.map((tablet) => ({
				id: String(tablet.id),
				name: Util.cleanText(tablet.name, NAME_LIMIT) ?? "unnamed tablet",
				// Swedish dates are written as year-month-day.
				added: typeof tablet.added === "number" ? new Date(tablet.added * 1000).toLocaleDateString("sv-SE") : null,
				connected: tablet.connected === true,
			}));
	}

	state(): PanelState {
		const st = this.api.status();
		return {
			running: st.running,
			problem: st.running ? null : st.problem,
			connection: st.running ? st.connection : null,
			note: st.running ? (st.name ?? st.note) : null,
			overlay: st.running && st.visible,
			frame: st.running && st.frame.visible,
			hover: Switches.hover.isOn(),
			mouse: Switches.mouse.isOn(),
			screen: Switches.screen.isOn(),
			screens: hs.screen.all().length,
			tablets: this.tabletRows(),
			pairSeconds: st.running ? st.pairSeconds : null,
			pairProblem: this.pairProblem,
		};
	}

	// Sends the state to the page when it differs from what the page has.
	push(): void {
		if (!this.webview) return;
		const state = JSON.stringify(this.state());
		if (state === this.sent) return;
		this.sent = state;
		// There is no render before the page has loaded. The page then asks for
		// the state with its ready message.
		this.webview.execJS(`window.render?.(${state})`);
	}

	// Sends the state now and again once the hub answered with the paired
	// tablets. Stops the timer when the panel was closed.
	refresh(): void {
		if (!this.isVisible()) {
			this.stopTimer();
			return;
		}
		this.savePosition();
		this.push();
		if (!this.api.status().running) return;
		this.api.listTablets((list) => {
			this.tablets = list;
			this.push();
		});
	}

	// What each message does. value is the wanted state for a switch and the
	// tablet's id for forget.
	static actions: Record<string, (panel: Panel, value: unknown) => void> = {
		// The page has loaded and knows nothing yet.
		ready: (panel) => {
			panel.sent = null;
		},
		close: (panel) => panel.hide(),
		grow: (panel, value) => panel.grow(Number(value)),
		overlay: (panel, on) => panel.api.setVisible(on === true),
		frame: (panel, on) => panel.api.showFrame(on === true),
		hover: (panel, on) => panel.api.setHover(on === true),
		mouse: (_, on) => Switches.mouse.set(on),
		screen: (_, on) => Switches.screen.set(on),
		clear: (panel) => panel.api.clear(),
		redraw: (panel) => panel.api.follow(),
		resetFrame: (panel) => panel.api.resetFrame(),
		nextScreen: (panel) => panel.api.nextScreen(),
		sendScreen: (panel) => panel.api.sendScreen(),
		clearBackground: (panel) => panel.api.clearBackground(),
		openLive: (panel) => panel.api.openLivePage(),
		openReports: (panel) => panel.api.openReports(),
		restartHub: (panel) => panel.api.restartHub(),
		pair: (panel) => {
			panel.api.armPairing((_, err) => {
				panel.pairProblem = err ?? null;
				panel.push();
			});
		},
		forget: (panel, id) => {
			panel.api.forgetTablet(String(id), (ok, err) => {
				if (!ok) hs.ui.alert(`kobodraw: forgetting the tablet failed: ${err}`).duration(ALERT_SECONDS).show();
				panel.refresh();
			});
		},
	};

	receive(message: unknown): void {
		if (!Util.isTable(message) || typeof message.action !== "string") return;
		if (!Object.hasOwn(Panel.actions, message.action)) return;
		Panel.actions[message.action](this, message.value);
		this.push();
	}
}
