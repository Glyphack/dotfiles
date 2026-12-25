import { Frame, type Mapping, type Point, type Rect, type Size, type View } from "./frame";
import { DelayedTimer, Util } from "./util";

const DOT_SIZE = 8;
const DOT_INSET = 6;
const HANDLE_SIZE = 26;
const CLOSE_BUTTON_SIZE = 22;
const CLOSE_BUTTON_INSET = 4;
const CURSOR_SIZE = 44;
const CURSOR_HIDE_SECONDS = 0.4;
const SCREENCAPTURE = "/usr/sbin/screencapture";
const CAPTURE_FILE = "kobodraw-screen.png";
const FLASH_SECONDS = 0.2;
const FLASH_FADE_SECONDS = 0.35;
const FLASH_EDGE = { red: 0.1, green: 0.45, blue: 0.9, alpha: 0.95 };
const FLASH_EDGE_WIDTH = 4;
const WINDOW_BEHAVIOR = ["canJoinAllSpaces", "stationary"];

export type { Mapping, Point, Rect, Size, View };
export type Color = HSCanvasColor;
export type ScreenChoice = HSScreen | number | string;
export type Hit = "close" | "move" | "resize";

export interface OverlaySettings {
	screen?: ScreenChoice | null;
	alpha?: number;
	mapping: string;
	background?: Color | string | null;
	level: string | number;
}

function grey(white: number, alpha: number): Color {
	return { red: white, green: white, blue: white, alpha };
}

const FLASH_FILL = grey(1, 0.45);

// A click-through canvas window that shows on every Space.
function newWindow(frame: Rect, level: string | number, alpha?: number): HSCanvas {
	const c = hs.canvas.create(frame);
	if (typeof level === "number") c.levelValue(level);
	else c.level(level);
	c.behaviorList(WINDOW_BEHAVIOR);
	c.clickActivating(false);
	c.ignoreMouseEvents(true);
	if (alpha !== undefined) c.setAlpha(alpha);
	return c;
}

const HANDLE_FILL = grey(0.12, 0.7);
const HANDLE_TEXT = grey(1, 0.95);

// A small square window with a glyph on a dark rounded square. It is
// click-through like every other window; contains tells whether a mouse
// point is on it.
class Handle {
	rect: Rect;
	window: HSCanvas;

	constructor(size: number, glyph: string, glyphSize: number, level: string | number) {
		this.rect = { x: 0, y: 0, w: size, h: size };
		this.window = newWindow(this.rect, level);
		this.window.appendElements([
			{ type: "rectangle", action: "fill", fillColor: HANDLE_FILL, roundedRectRadii: 8 },
			{
				type: "text",
				text: glyph,
				textSize: glyphSize,
				textColor: HANDLE_TEXT,
				textAlignment: "center",
				frame: { x: 0, y: (size - glyphSize * 1.25) / 2, w: size, h: glyphSize * 1.3 },
			},
		]);
	}

	// Moves the top left corner to an absolute screen point, rounded to whole
	// points, which is where the window server puts a window anyway.
	place(x: number, y: number): void {
		this.rect.x = Math.floor(x + 0.5);
		this.rect.y = Math.floor(y + 0.5);
		this.window.setTopLeft(this.rect);
	}

	// True when an absolute screen point is on the handle.
	contains(point: Point): boolean {
		const r = this.rect;
		return point.x >= r.x && point.x < r.x + r.w && point.y >= r.y && point.y < r.y + r.h;
	}

	show(): void {
		this.window.show();
	}

	hide(): void {
		this.window.hide();
	}

	delete(): void {
		this.window.destroy();
	}
}

// The frame drawn on screen. An outline window with a small label, a move
// handle on the top edge and a resize handle in the bottom right corner.
class FrameView {
	outline: HSCanvas;
	move: Handle;
	resize: Handle;
	shown = false;
	fixed = false;

	constructor(level: number) {
		this.outline = newWindow({ x: 0, y: 0, w: 10, h: 10 }, level);
		this.outline.appendElements([
			{
				type: "rectangle",
				action: "stroke",
				strokeWidth: 1,
				strokeColor: grey(0.5, 0.6),
				roundedRectRadii: 6,
				frame: { x: 0.5, y: 0.5, w: 9, h: 9 },
			},
			{ type: "text", text: "Kobo", textSize: 11, textColor: grey(0.45, 0.8), frame: { x: 8, y: 5, w: 60, h: 16 } },
		]);
		this.move = new Handle(HANDLE_SIZE, "✥", 16, level);
		this.resize = new Handle(HANDLE_SIZE, "⤡", 16, level);
	}

	// The handle under an absolute screen point: "move", "resize" or null.
	handleAt(point: Point): Hit | null {
		if (this.move.contains(point)) return "move";
		if (this.resize.contains(point)) return "resize";
		return null;
	}

	// Places the outline on rect and the handles on its top edge and bottom
	// right corner, keeping the move handle inside screenFrame. A fixed frame
	// shows no handles.
	place(rect: Rect, screenFrame: Rect, fixed: boolean): void {
		this.outline.setFrame(rect);
		this.outline.setElementAttribute(0, "frame", { x: 0.5, y: 0.5, w: rect.w - 1, h: rect.h - 1 });
		const half = HANDLE_SIZE / 2;
		this.move.place(rect.x + rect.w / 2 - half, Math.max(screenFrame.y, rect.y - half));
		this.resize.place(rect.x + rect.w - HANDLE_SIZE - 2, rect.y + rect.h - HANDLE_SIZE - 2);
		this.fixed = fixed;
		this.showHandles();
	}

	// Shows the handles while the frame is shown and not fixed.
	showHandles(): void {
		if (this.shown && !this.fixed) {
			this.move.show();
			this.resize.show();
			return;
		}
		this.move.hide();
		this.resize.hide();
	}

	show(): void {
		this.shown = true;
		this.outline.show();
		this.showHandles();
	}

	hide(): void {
		this.shown = false;
		this.outline.hide();
		this.showHandles();
	}

	delete(): void {
		this.outline.destroy();
		this.move.delete();
		this.resize.delete();
	}
}

// A ring with four ticks in the given color and line width.
function crosshairElements(color: Color, width: number): HSCanvasElement[] {
	const c = CURSOR_SIZE / 2;
	const inner = 13;
	const outer = 19;
	// A canvas line always has square ends, so a tick is a filled rectangle
	// with fully rounded corners, which looks like a line with round ends.
	const tick = (x1: number, y1: number, x2: number, y2: number): HSCanvasElement => ({
		type: "rectangle",
		action: "fill",
		fillColor: color,
		roundedRectRadii: width / 2,
		frame: {
			x: Math.min(x1, x2) - width / 2,
			y: Math.min(y1, y2) - width / 2,
			w: Math.abs(x2 - x1) + width,
			h: Math.abs(y2 - y1) + width,
		},
	});
	return [
		{ type: "circle", action: "stroke", center: { x: c, y: c }, radius: 10, strokeColor: color, strokeWidth: width },
		tick(c, c - inner, c, c - outer),
		tick(c, c + inner, c, c + outer),
		tick(c - inner, c, c - outer, c),
		tick(c + inner, c, c + outer, c),
	];
}

// The crosshair as an image: dark grey with a white edge, so it shows on
// light and dark content.
function crosshairImage(): HSImage | null {
	const c = hs.canvas.create({ x: 0, y: 0, w: CURSOR_SIZE, h: CURSOR_SIZE });
	c.appendElements(crosshairElements(grey(1, 0.9), 3.5));
	c.appendElements(crosshairElements(grey(0.2, 0.95), 1.5));
	const image = c.imageFromCanvas();
	c.destroy();
	return image;
}

// A crosshair showing where the pen hovers. The window covers the screen and
// never moves; the crosshair is one image inside it that is shifted with the
// canvas transformation, so it keeps its size at any zoom. It hides itself
// when no hover position arrives for a short while.
class Cursor {
	visible = false;
	window: HSCanvas;
	hideTimer: DelayedTimer;

	constructor(frame: Rect, level: number) {
		this.window = newWindow(frame, level);
		const image = crosshairImage();
		if (image) {
			this.window.appendElements([{ type: "image", image, frame: { x: 0, y: 0, w: CURSOR_SIZE, h: CURSOR_SIZE } }]);
		}
		this.hideTimer = new DelayedTimer(CURSOR_HIDE_SECONDS, () => this.hide());
	}

	// Moves the window to cover frame.
	place(frame: Rect): void {
		this.window.setFrame(frame);
	}

	// Centres the crosshair on a point, given in points from the window's top
	// left, and shows it.
	showAt(x: number, y: number): void {
		const half = CURSOR_SIZE / 2;
		this.window.setTransformation({
			m11: 1,
			m12: 0,
			m21: 0,
			m22: 1,
			tX: Math.floor(x - half + 0.5),
			tY: Math.floor(y - half + 0.5),
		});
		if (!this.visible) this.window.show();
		this.visible = true;
		this.hideTimer.start();
	}

	hide(): void {
		this.hideTimer.stop();
		if (!this.visible) return;
		this.visible = false;
		this.window.hide();
	}

	delete(): void {
		this.hideTimer.stop();
		this.window.destroy();
	}
}

const DOT_GREEN = { red: 0.18, green: 0.62, blue: 0.27, alpha: 0.9 };
const DOT_GREY = grey(0.5, 0.8);

function mainScreen(): HSScreen {
	const screen = hs.screen.main();
	if (!screen) throw new Error("kobodraw: there is no screen");
	return screen;
}

// A screen from an HSScreen, a place in hs.screen.all() counted from 1, a UUID
// or a part of a screen's name.
function resolveScreen(screenOrIndex: ScreenChoice | null | undefined): HSScreen {
	if (screenOrIndex === null || screenOrIndex === undefined) return mainScreen();
	if (typeof screenOrIndex === "number") return hs.screen.all()[screenOrIndex - 1] ?? mainScreen();
	if (typeof screenOrIndex === "string") {
		const name = screenOrIndex.toLowerCase();
		return hs.screen.all().find((s) => s.uuid === screenOrIndex || s.name.toLowerCase().includes(name)) ?? mainScreen();
	}
	return screenOrIndex;
}

// A window level as a number, from a number or an hs.canvas.windowLevels name.
function levelNumber(level: string | number): number {
	if (typeof level === "number") return level;
	return hs.canvas.windowLevels[level] ?? hs.canvas.windowLevels.screenSaver;
}

// The screen to start on: the option when given, else the screen of the
// saved frame when it still exists, else the main screen.
function startScreen(settings: OverlaySettings): HSScreen {
	if (settings.screen !== null && settings.screen !== undefined) return resolveScreen(settings.screen);
	return Frame.savedScreen() ?? mainScreen();
}

// Every window of one running overlay, all on one screen. An optional
// background canvas, the ink, recent and live canvases (see Renderer), a tiny
// status dot, a close button in the top right corner of the frame, the hover
// cursor and the frame view. The close button shows only while there is
// something to close: ink on the overlay or the frame outline. The close
// button and the frame handles get their clicks from the session's event tap,
// which asks hitAt what is under the mouse.
export class Overlay {
	settings: OverlaySettings;
	visible = true;
	concealed = false;
	hasInk = false;
	screen: HSScreen;
	frame: Frame;
	topLevel: number;
	background: HSCanvas | null = null;
	ink: HSCanvas | null;
	recent: HSCanvas | null;
	live: HSCanvas | null;
	layers: HSCanvas[];
	dot: HSCanvas | null;
	closeButton: Handle | null;
	cursor: Cursor;
	// the windows that show and hide with the overlay; the close button
	// follows them only while closeWanted says so
	windows: HSCanvas[];
	frameView: FrameView | null = null;

	constructor(settings: OverlaySettings) {
		this.settings = settings;
		this.screen = startScreen(settings);
		this.frame = Frame.restore(this.screen);
		this.topLevel = levelNumber(settings.level) + 1;
		const full = this.screen.fullFrame;
		const layer = () => newWindow(full, settings.level, settings.alpha);
		if (settings.background) {
			this.background = layer();
			this.background.appendElements([
				{ type: "rectangle", action: "fill", fillColor: Util.toColor(settings.background) },
			]);
		}
		const ink = layer();
		const recent = layer();
		const live = layer();
		const dot = newWindow(this.dotFrame(), settings.level, settings.alpha);
		dot.appendElements([{ type: "circle", action: "fill", fillColor: DOT_GREY }]);
		this.ink = ink;
		this.recent = recent;
		this.live = live;
		this.dot = dot;
		this.layers = [ink, recent, live];
		this.closeButton = new Handle(CLOSE_BUTTON_SIZE, "✕", 12, this.topLevel);
		this.cursor = new Cursor(full, this.topLevel);
		this.windows = [ink, recent, live, dot];
		if (this.background) this.windows.unshift(this.background);
		this.placeFrame();
	}

	dotFrame(): Rect {
		const f = this.screen.frame;
		return { x: f.x + f.w - DOT_SIZE - DOT_INSET, y: f.y + f.h - DOT_SIZE - DOT_INSET, w: DOT_SIZE, h: DOT_SIZE };
	}

	// Moves every window to a screen, given as an HSScreen, an index or a name.
	place(screen: ScreenChoice): void {
		this.screen = resolveScreen(screen);
		const full = this.screen.fullFrame;
		this.background?.setFrame(full);
		for (const canvas of this.layers) canvas.setFrame(full);
		this.dot?.setFrame(this.dotFrame());
		this.cursor.hide();
		this.cursor.place(full);
		this.frame.follow(this.screen);
		this.frame.save();
		this.placeFrame();
	}

	// Scale and offset that map scene units to points from the screen's top
	// left: the tablet view onto the frame, or one unit per point with the
	// "canvas" mapping.
	sceneMapping(view: View): Mapping {
		if (this.settings.mapping === "canvas") return { scale: 1, ox: 0, oy: 0 };
		return this.frame.mapping(view);
	}

	// Sets the transformation of the three ink canvases for a tablet view.
	applyView(view: View): void {
		const m = this.sceneMapping(view);
		const matrix = {
			m11: m.scale,
			m12: 0,
			m21: 0,
			m22: m.scale,
			tX: m.ox - view.x * m.scale,
			tY: m.oy - view.y * m.scale,
		};
		for (const canvas of this.layers) canvas.setTransformation(matrix);
	}

	// Shows the hover cursor at a scene point, using the same mapping as the ink.
	showCursor(view: View, x: number, y: number): void {
		if (!this.isShown()) return;
		const m = this.sceneMapping(view);
		this.cursor.showAt(m.ox + (x - view.x) * m.scale, m.oy + (y - view.y) * m.scale);
	}

	// The absolute screen point where a tablet click or scroll at a scene
	// point acts, or null when that point falls outside the visible frame.
	mousePoint(view: View, x: number, y: number): Point | null {
		const reach = this.frame.reach(view, this.settings.mapping === "canvas");
		const p = Frame.mousePoint(this.sceneMapping(view), view, reach, x, y);
		if (!p) return null;
		const full = this.screen.fullFrame;
		return { x: full.x + p.x, y: full.y + p.y };
	}

	// Screen points per pixel of the tablet screen.
	tabletScale(): number {
		return this.frame.target().w / this.frame.tablet.w;
	}

	setConnected(connected: boolean): void {
		this.dot?.setElementAttribute(0, "fillColor", connected ? DOT_GREEN : DOT_GREY);
	}

	// True when the windows are on screen: shown and not concealed for a capture.
	isShown(): boolean {
		return this.visible && !this.concealed;
	}

	// True when the close button has something to close: ink on the overlay or
	// the frame outline.
	closeWanted(): boolean {
		return this.hasInk || this.frameShown();
	}

	// True while the frame outline and handles exist.
	frameShown(): boolean {
		return this.frameView !== null;
	}

	// Says whether the overlay holds any ink, which decides whether the close
	// button shows.
	setHasInk(hasInk: boolean): void {
		if (this.hasInk === hasInk) return;
		this.hasInk = hasInk;
		this.refreshClose();
	}

	refreshClose(): void {
		if (this.isShown() && this.closeWanted()) {
			this.closeButton?.show();
			return;
		}
		this.closeButton?.hide();
	}

	// Shows or hides every window to match isShown.
	refresh(): void {
		const shown = this.isShown();
		for (const w of this.windows) {
			if (shown) w.show();
			else w.hide();
		}
		this.refreshClose();
		if (!shown) this.cursor.hide();
		if (!this.frameView) return;
		if (shown) this.frameView.show();
		else this.frameView.hide();
	}

	show(): void {
		this.visible = true;
		this.refresh();
	}

	hide(): void {
		this.visible = false;
		this.refresh();
	}

	// Hides every window so a screen capture shows only the apps below.
	conceal(): void {
		this.concealed = true;
		this.refresh();
	}

	reveal(): void {
		this.concealed = false;
		this.refresh();
	}

	// Shows or hides the frame outline and handles.
	setFrameVisible(visible: boolean): void {
		if (!visible) {
			this.frameView?.delete();
			this.frameView = null;
			this.refreshClose();
			return;
		}
		if (this.frameView) return;
		this.frameView = new FrameView(this.topLevel);
		this.placeFrame();
		if (this.isShown()) this.frameView.show();
		this.refreshClose();
	}

	// What is under an absolute screen point while the windows are on screen:
	// "close", "move", "resize" or null.
	hitAt(point: Point): Hit | null {
		if (!this.isShown()) return null;
		if (this.closeWanted() && this.closeButton?.contains(point)) return "close";
		if (!this.frameView || this.frame.isWide()) return null;
		return this.frameView.handleAt(point);
	}

	// Places the close button in the top right corner of the frame, and the
	// frame outline and handles when they exist.
	placeFrame(): void {
		const rect = this.frame.absolute(this.screen);
		this.closeButton?.place(rect.x + rect.w - CLOSE_BUTTON_SIZE - CLOSE_BUTTON_INSET, rect.y + CLOSE_BUTTON_INSET);
		if (!this.frameView) return;
		this.frameView.place(rect, this.screen.fullFrame, this.frame.isWide());
	}

	// Captures the whole screen and saves it as a PNG of Frame.captureSize.
	// Resolves with the path and the image size in pixels, or null and an
	// error message. HSScreen.snapshot() has one pixel per point also on a
	// Retina screen, so the picture comes from screencapture.
	async capture(): Promise<[string, Size] | [null, string]> {
		const path = hs.fs.tempDirectory() + CAPTURE_FILE;
		const size = this.frame.captureSize();
		const f = this.screen.fullFrame;
		const args = ["-x", "-t", "png", `-R${f.x},${f.y},${f.w},${f.h}`, path];
		const error = await hs.task
			.runAsync(SCREENCAPTURE, args)
			.then(() => this.scaleCapture(path, size))
			.catch(() => "screen capture failed");
		if (error === null) return [path, size];
		hs.fs.deletePath(path);
		return [null, error];
	}

	// Scales the PNG at path to size in pixels. Returns null, or an error
	// message.
	private scaleCapture(path: string, size: Size): string | null {
		const image = HSImage.fromPath(path);
		if (!image) return "screen capture failed";
		// A resized or cropped image gets the pixel density of the screen, so
		// on a Retina screen the file would have twice the pixels. The PNG
		// header of a one point crop holds that density at byte 16.
		const dot = image.croppedCopy(new HSRect(0, 0, 1, 1))?.toUint8Array("png");
		if (!dot) return "scaling the capture failed";
		const density = new DataView(dot.buffer, dot.byteOffset).getUint32(16);
		image.size = new HSSize(size.w / density, size.h / density);
		return image.saveToFile(path) ? null : `saving ${path} failed`;
	}

	// Lights up the captured screen for a moment and fades it out, also while
	// the overlay is hidden, so a capture never goes unnoticed.
	flashScreen(): void {
		const flash = newWindow(this.screen.fullFrame, this.topLevel);
		flash.appendElements([
			{ type: "rectangle", action: "fill", fillColor: FLASH_FILL },
			{ type: "rectangle", action: "stroke", strokeColor: FLASH_EDGE, strokeWidth: FLASH_EDGE_WIDTH },
		]);
		flash.show();
		hs.timer.doAfter(FLASH_SECONDS, () => flash.destroy(FLASH_FADE_SECONDS));
	}

	delete(): void {
		for (const w of this.windows) w.destroy();
		this.closeButton?.delete();
		this.cursor.delete();
		this.frameView?.delete();
		this.windows = [];
		this.layers = [];
		this.background = null;
		this.ink = null;
		this.recent = null;
		this.live = null;
		this.dot = null;
		this.closeButton = null;
		this.frameView = null;
	}
}
