import { HubApi } from "./api";
import { Connection } from "./connection";
import type { Point, Rect } from "./frame";
import { JsonReader } from "./json";
import { Mouse } from "./mouse";
import { Note } from "./note";
import type { NoteDocument, NoteElement, NoteView } from "./note";
import { Overlay } from "./overlay";
import type { Hit, OverlaySettings } from "./overlay";
import { Pairing } from "./pairing";
import { Renderer } from "./renderer";
import { Switches } from "./switches";
import type { LocalToken } from "./token";
import { Util } from "./util";

const CAPTURE_DELAY = 0.08;
const NO_NOTE = "No note open on the tablet";
// How long an alert stays, in seconds.
const ALERT_SECONDS = 2;
const CLIP_ALERT_SECONDS = 4;
const SCREEN_OFF_ERROR =
	"Screen pictures are off on the Mac. Turn on Ask for screen pictures in the KoboDraw panel there.";
const SCREEN_FAILED_ERROR = "The Mac could not send its screen";

export interface SessionSettings extends OverlaySettings {
	url: string;
	strokeScale: number;
	colorOverride?: HSCanvasColor | string | null;
	onStatus?: ((status: string) => void) | null;
}

export interface SessionStatus {
	running: true;
	connection: string;
	visible: boolean;
	screen: string;
	note: string | null;
	name: string | null;
	elements: number;
	canvasElements: number;
	messages: number;
	view: NoteView;
	frame: { rect: Rect; screen: string; visible: boolean };
	hover: { on: boolean; shown: boolean };
	pairSeconds: number | null;
	allow: { mouse: boolean; screen: boolean };
}

// A message from the hub. t names the handler. Each kind of message fills
// only some of the fields.
interface ReceivedMessage {
	t: string;
	note?: string;
	id: string;
	ids?: string[];
	el?: NoteElement;
	name?: string;
	[field: string]: unknown;
}

interface Drag {
	kind: Hit;
	mouse: Point;
	rect: Rect;
	tap: HSEventTap;
}

// A picture of the screen on its way to a note.
interface ScreenRequest {
	note: string;
	fromTablet: boolean;
}

type Handler = (session: Session, msg: ReceivedMessage) => void;

function alert(text: string, seconds = ALERT_SECONDS): void {
	hs.ui.alert(text).duration(seconds).show();
}

// One running overlay with its note, renderer and connection to the hub.
export class Session {
	settings: SessionSettings;
	messages = 0;
	hoverOn = false;
	capturing = false;
	lastStatus: string | null = null;
	// Runs before and after a capture of the screen.
	onCapture: (capturing: boolean) => void = () => {};
	note: Note;
	mouse: Mouse;
	overlay: Overlay;
	renderer: Renderer;
	api: HubApi;
	connection: Connection;
	pairing: Pairing;
	pressTap: HSEventTap | null = null;
	drag: Drag | null = null;
	private onScreenChange = (): void => this.screensChanged();

	constructor(settings: SessionSettings, token: LocalToken) {
		this.settings = settings;
		this.note = new Note();
		this.mouse = new Mouse();
		this.overlay = new Overlay(settings);
		this.renderer = new Renderer(this.overlay, this.note, settings);
		this.api = new HubApi(Util.httpBase(settings.url), token);
		this.connection = new Connection({
			url: settings.url,
			token,
			onMessage: (text) => this.receive(text),
			onStatus: (status) => this.statusChanged(status),
		});
		this.pairing = new Pairing((msg) => this.connection.send(msg));
	}

	// Starts with the overlay hidden. Show it from the panel.
	start(): void {
		this.setVisible(false);
		hs.screen.on("change", this.onScreenChange);
		this.connection.open();
	}

	stop(): void {
		this.endDrag();
		this.stopPressTap();
		hs.screen.off("change", this.onScreenChange);
		this.pairing.stop();
		this.connection.close();
		this.renderer.stop();
		this.overlay.delete();
	}

	statusChanged(status: string): void {
		if (status === "connected") {
			Util.log("overlay connected to the hub");
			this.connection.send({ t: "hover_on", on: Switches.hover.isOn() });
		} else if (this.lastStatus === "connected") {
			Util.log("overlay lost the hub, reconnecting");
		}
		this.lastStatus = status;
		if (status !== "connected") this.pairing.closed();
		this.overlay.setConnected(status === "connected");
		this.settings.onStatus?.(status);
	}

	// Keeps the overlay on its screen, or moves it to the main screen when
	// that screen is gone.
	screensChanged(): void {
		const id = this.overlay.screen.id;
		const screen = hs.screen.all().find((s) => s.id === id) ?? hs.screen.main();
		if (screen) this.moveToScreen(screen);
	}

	// Moves the overlay to a screen, given as an HSScreen, an index or a name.
	moveToScreen(screen: HSScreen | number | string): void {
		this.endDrag();
		this.overlay.place(screen);
		this.renderer.markView();
	}

	// Moves the overlay and its frame to the next screen. The frame keeps its
	// relative position and size.
	nextScreen(): void {
		this.moveToScreen(this.overlay.screen.next());
	}

	// Empties the overlay. New strokes and the next full note draw again.
	clear(): void {
		this.note.clear();
		this.renderer.markAll();
		this.overlay.setHasInk(false);
	}

	// Asks the hub for the note the tablet shows, which draws its ink again.
	follow(): void {
		this.connection.send({ t: "follow" });
	}

	// Asks the hub to show one note and stay on it.
	open(noteId: string): void {
		this.connection.send({ t: "open", note: noteId });
	}

	status(): SessionStatus {
		const overlay = this.overlay;
		return {
			running: true,
			connection: this.connection.status,
			visible: overlay.visible,
			screen: overlay.screen.name,
			note: this.note.id,
			name: this.note.name,
			elements: this.note.order.length,
			canvasElements: overlay.ink?.elementCount() ?? 0,
			messages: this.messages,
			view: this.note.view,
			frame: { rect: overlay.frame.rect, screen: overlay.screen.name, visible: overlay.frameShown() },
			hover: { on: this.hoverOn, shown: overlay.cursor.visible },
			pairSeconds: this.pairing.secondsLeft(),
			allow: { mouse: Switches.mouse.isOn(), screen: Switches.screen.isOn() },
		};
	}

	// While the overlay is shown, an event tap watches mouse presses. A press
	// on the close button or a frame handle is swallowed together with the
	// moves and the release that follow; every other press passes through. The
	// close button hides the overlay on release, a handle moves or resizes the
	// frame and saves it on release.
	setVisible(visible: boolean): void {
		if (visible) {
			this.overlay.show();
			this.renderer.resume();
			this.startPressTap();
			return;
		}
		this.endDrag();
		this.stopPressTap();
		this.overlay.hide();
	}

	showFrame(visible: boolean): void {
		if (!visible) this.endDrag();
		this.overlay.setFrameVisible(visible);
	}

	startPressTap(): void {
		if (this.pressTap) return;
		this.pressTap = hs.eventtap.addWatcher([hs.eventtap.eventTypes.leftMouseDown], (event) => {
			const { x, y } = event.location;
			const kind = this.overlay.hitAt({ x, y });
			if (!kind) return hs.eventtap.emit;
			this.beginDrag(kind, { x, y });
			return hs.eventtap.consume;
		});
		this.pressTap?.start();
	}

	stopPressTap(): void {
		if (!this.pressTap) return;
		hs.eventtap.removeWatcher(this.pressTap);
		this.pressTap = null;
	}

	resetFrame(): void {
		this.endDrag();
		this.overlay.frame.reset(this.overlay.screen);
		this.overlay.frame.save();
		this.frameChanged();
	}

	frameChanged(): void {
		this.overlay.placeFrame();
		this.renderer.markView();
	}

	// Follows a press on kind from the mouse point where it was pressed until
	// the button is released. Those events are swallowed so the app below sees
	// nothing of them.
	beginDrag(kind: Hit, point: Point): void {
		this.endDrag();
		const { leftMouseDragged, leftMouseUp } = hs.eventtap.eventTypes;
		const tap = hs.eventtap.addWatcher([leftMouseDragged, leftMouseUp], (event) => {
			if (event.code === leftMouseUp) {
				this.release();
			} else {
				const { x, y } = event.location;
				this.dragTo({ x, y });
			}
			return hs.eventtap.consume;
		});
		if (!tap) return;
		this.drag = { kind, mouse: point, rect: { ...this.overlay.frame.rect }, tap };
		tap.start();
	}

	dragTo(point: Point): void {
		const drag = this.drag;
		if (!drag || drag.kind === "close") return;
		const frame = this.overlay.frame;
		const dx = point.x - drag.mouse.x;
		const dy = point.y - drag.mouse.y;
		if (drag.kind === "move") {
			frame.moveFrom(drag.rect, dx, dy);
		} else {
			frame.resizeFrom(drag.rect, dx, dy);
		}
		this.frameChanged();
	}

	// The mouse button went up: a press on the close button hides the overlay.
	release(): void {
		const drag = this.drag;
		this.endDrag();
		if (drag?.kind === "close") this.setVisible(false);
	}

	// Stops following the mouse and saves the frame when it was moved or resized.
	endDrag(): void {
		const drag = this.drag;
		if (!drag) return;
		this.drag = null;
		hs.eventtap.removeWatcher(drag.tap);
		if (drag.kind !== "close") this.overlay.frame.save();
	}

	// Saves the hover cursor choice and asks the hub to pass it on. The choice
	// is sent again every time the overlay connects. Returns false when the hub
	// is not connected.
	setHover(on: boolean): boolean {
		Switches.hover.set(on);
		if (this.connection.send({ t: "hover_on", on: on === true })) return true;
		alert("kobodraw: hub not connected");
		return false;
	}

	// Hides the overlay, captures the whole screen a moment later, shows the
	// overlay again, flashes the screen with an alert and posts the image as the
	// note's background. fromTablet marks a request from the tablet, which gets
	// a background error back when the picture cannot be sent.
	sendScreen(noteId: string | null, fromTablet: boolean): void {
		const note = noteId ?? this.note.id;
		if (note === null) {
			alert(NO_NOTE);
			return;
		}
		if (this.capturing) return;
		this.capturing = true;
		this.onCapture(true);
		const req: ScreenRequest = { note, fromTablet };
		this.overlay.conceal();
		hs.timer.doAfter(CAPTURE_DELAY, async () => {
			const [path, sizeOrError] = this.overlay.ink ? await this.overlay.capture() : [null, "the overlay is gone"];
			this.capturing = false;
			this.onCapture(false);
			// The session may stop while the capture runs.
			if (!this.overlay.ink) {
				if (path !== null) hs.fs.deletePath(path);
				return;
			}
			this.overlay.reveal();
			if (path === null) {
				this.screenFailed(req, String(sizeOrError));
				return;
			}
			this.overlay.flashScreen();
			alert("Sending screen to tablet");
			this.postBackground(req, path);
		});
	}

	// Answers the tablet's screenshot request with a background error.
	refuseScreen(noteId: string, text: string): void {
		this.connection.send({ t: "background", note: noteId, error: text });
	}

	// Logs why the screen for req was not sent and shows an alert. The tablet
	// gets a background error when it asked for the picture.
	screenFailed(req: ScreenRequest, reason: string): void {
		Util.log(`sending the screen failed: ${reason}`);
		alert("kobodraw: sending the screen failed");
		if (req.fromTablet) this.refuseScreen(req.note, SCREEN_FAILED_ERROR);
	}

	// Posts the image file at path as the background of req's note and removes
	// the file.
	postBackground(req: ScreenRequest, path: string): void {
		const file = hs.fs.open(path, "r");
		const data = file?.readBytes();
		file?.close();
		hs.fs.deletePath(path);
		if (!data) {
			this.screenFailed(req, `cannot read ${path}`);
			return;
		}
		this.api.setBackground(req.note, data, (code, body) => {
			if (Util.isSuccess(code)) {
				Util.log(`sent the screen to the tablet (${data.length} bytes)`);
				return;
			}
			this.screenFailed(req, HubApi.failure(code, body));
		});
	}

	clearBackground(): void {
		const noteId = this.note.id;
		if (noteId === null) {
			alert(NO_NOTE);
			return;
		}
		this.api.clearBackground(noteId, (code, body) => {
			if (Util.isSuccess(code)) {
				Util.log("cleared the tablet background");
				return;
			}
			const reason = HubApi.failure(code, body);
			Util.log(`clearing the background failed: ${reason}`);
			alert(`kobodraw: clearing the background failed (${reason})`);
		});
	}

	receive(text: string): void {
		const [value] = JsonReader.decode(text);
		if (!Util.isTable(value)) return;
		const msg = value as ReceivedMessage;
		this.messages += 1;
		if (Object.hasOwn(Session.handlers, msg.t)) Session.handlers[msg.t](this, msg);
		this.overlay.setHasInk(this.note.order.length > 0);
	}

	// Stores the element of a begin or add message and draws it. isLive marks
	// it as a stroke still being drawn.
	addElement(msg: ReceivedMessage, isLive: boolean): void {
		if (!this.note.accepts(msg.note)) return;
		if (!Util.isTable(msg.el)) return;
		const isNew = this.note.put(msg.el);
		if (isLive) {
			this.note.setLive(msg.el.id, true);
			this.overlay.cursor.hide();
		}
		if (isNew) {
			this.renderer.add(msg.el.id);
			return;
		}
		this.renderer.markAll();
	}

	static handlers: Record<string, Handler> = {
		// A full note. A newer copy of the shown note only redraws what differs.
		note(session, msg) {
			const doc: unknown = msg.note;
			if (!Util.isTable(doc)) return;
			const changes = session.note.load(doc as NoteDocument);
			session.renderer.markView();
			if (!changes) {
				session.renderer.markAll();
				return;
			}
			for (const id of changes.changed) session.renderer.markElement(id);
			for (const id of changes.added) session.renderer.add(id);
		},

		begin(session, msg) {
			session.addElement(msg, true);
		},

		add(session, msg) {
			session.addElement(msg, false);
		},

		end(session, msg) {
			if (!session.note.accepts(msg.note)) return;
			if (!session.note.live[msg.id]) return;
			session.note.setLive(msg.id, false);
			session.renderer.markFinished(msg.id);
		},

		update(session, msg) {
			if (!session.note.accepts(msg.note)) return;
			if (!Util.isTable(msg.el)) return;
			if (session.note.put(msg.el)) {
				session.renderer.add(msg.el.id);
				return;
			}
			session.renderer.markElement(msg.el.id);
		},

		pts(session, msg) {
			if (!session.note.accepts(msg.note)) return;
			if (session.note.appendPoints(msg.id, msg.points, msg.pressures)) session.renderer.markPoints(msg.id);
		},

		delete(session, msg) {
			if (!session.note.accepts(msg.note)) return;
			if (session.note.remove(msg.ids)) session.renderer.markAll();
		},

		view(session, msg) {
			if (!session.note.accepts(msg.note)) return;
			session.note.setView(msg.scrollX, msg.scrollY, msg.zoom);
			session.renderer.markView();
		},

		rename(session, msg) {
			if (!session.note.accepts(msg.note)) return;
			session.note.name = msg.name ?? null;
		},

		hover(session, msg) {
			if (msg.off) {
				session.overlay.cursor.hide();
				return;
			}
			if (!session.note.accepts(msg.note)) return;
			const x = Util.toNumber(msg.x);
			const y = Util.toNumber(msg.y);
			if (x === null || y === null) return;
			session.overlay.showCursor(session.note.view, x, y);
		},

		// A pen tap or pen scroll that acts as the Mac's mouse at a scene point.
		// It is ignored while Click and scroll here is off, while the overlay is
		// not on screen, and when the point falls outside the visible frame.
		mouse(session, msg) {
			if (!Switches.mouse.isOn()) return;
			if (!session.note.accepts(msg.note) || !session.overlay.isShown()) return;
			const x = Util.toNumber(msg.x);
			const y = Util.toNumber(msg.y);
			if (x === null || y === null) return;
			const point = session.overlay.mousePoint(session.note.view, x, y);
			if (!point) return;
			if (msg.kind === "click") {
				session.mouse.click(point);
				return;
			}
			if (msg.kind !== "scroll") return;
			const scale = session.overlay.tabletScale();
			session.mouse.scroll(point, (Util.toNumber(msg.dx) ?? 0) * scale, (Util.toNumber(msg.dy) ?? 0) * scale);
		},

		hover_on(session, msg) {
			session.hoverOn = msg.on === true;
		},

		// The tablet's screen size, which changes when it is turned.
		screen(session, msg) {
			if (!session.overlay.frame.setTablet(msg.w, msg.h)) return;
			session.endDrag();
			session.frameChanged();
		},

		// The tablet asks for the screen. While Ask for screen pictures is off it
		// gets a background error instead.
		screenshot(session, msg) {
			if (!session.note.accepts(msg.note)) return;
			const noteId = msg.note ?? session.note.id;
			if (noteId === null) return;
			if (!Switches.screen.isOn()) {
				Util.log("the tablet asked for the screen, but screen pictures are off");
				session.refuseScreen(noteId, SCREEN_OFF_ERROR);
				return;
			}
			session.sendScreen(noteId, true);
		},

		// The hub saved a selection the tablet sent: a short alert names the file.
		clip_saved(_session, msg) {
			if (typeof msg.file !== "string" || msg.file === "") return;
			Util.log(`selection from the tablet saved as ${msg.file} in ${msg.dir}`);
			alert(`Kobo selection saved: ${msg.file.replace(/\.svg$/, "")}`, CLIP_ALERT_SECONDS);
		},

		// A tablet asks to pair.
		pair_request(session, msg) {
			session.pairing.request(msg);
		},

		// A pairing request ended.
		pair_done(session, msg) {
			session.pairing.done(msg);
		},
	};
}
