import { Util } from "./util";

export interface Point {
	x: number;
	y: number;
}

export interface Size {
	w: number;
	h: number;
}

export interface Rect extends Point, Size {}

// The tablet view: the scene point at the tablet's top left and the zoom.
export interface View extends Point {
	scale: number;
}

// Scale and offset that map the tablet view onto the screen.
export interface Mapping {
	scale: number;
	ox: number;
	oy: number;
}

// The upright tablet screen in pixels.
const TABLET: Size = { w: 1264, h: 1680 };
const TABLET_RATIO = TABLET.w / TABLET.h;
const SETTINGS_KEY = "kobodraw.frame";
const MIN_WIDTH = 200;
// A new frame takes this share of the largest tablet shaped rectangle, so
// it has room to move in every direction.
const DEFAULT_SHARE = 0.75;

function screenBounds(screen: HSScreen): Size {
	const f = screen.fullFrame;
	return { w: f.w, h: f.h };
}

function isSize(size: unknown): size is Size {
	return Util.isTable(size) && typeof size.w === "number" && typeof size.h === "number" && size.w > 0 && size.h > 0;
}

function isRect(rect: unknown): rect is Rect {
	return isSize(rect) && typeof (rect as Partial<Rect>).x === "number" && typeof (rect as Partial<Rect>).y === "number";
}

// The rectangle on the overlay screen that the tablet screen maps onto. rect
// is in points relative to the top left of the screen's full frame and always
// has the upright tablet's aspect ratio. bounds is the screen size the rect
// was last fitted to, so the rect can follow a screen that changes size. The
// rect and screen id are saved with hs.userdefaults. tablet is the tablet's
// screen size as it is turned now. While the tablet lies on its side the rect
// is left alone and the tablet maps onto the whole screen instead.
export class Frame {
	static readonly TABLET = TABLET;

	screenId: number;
	rect: Rect;
	bounds: Size;
	tablet: Size;

	constructor(screen: HSScreen) {
		this.bounds = screenBounds(screen);
		this.screenId = screen.id;
		this.rect = Frame.defaultRect(this.bounds);
		this.tablet = { w: TABLET.w, h: TABLET.h };
	}

	// The largest tablet shaped rectangle centred in bounds.
	static fitRect(bounds: Size): Rect {
		const scale = Math.min(bounds.w / TABLET.w, bounds.h / TABLET.h);
		const w = TABLET.w * scale;
		const h = TABLET.h * scale;
		return { x: (bounds.w - w) / 2, y: (bounds.h - h) / 2, w, h };
	}

	// The rectangle a new frame starts with: a share of the fit rectangle,
	// centred.
	static defaultRect(bounds: Size): Rect {
		const fit = Frame.fitRect(bounds);
		const w = fit.w * DEFAULT_SHARE;
		const h = fit.h * DEFAULT_SHARE;
		return { x: (bounds.w - w) / 2, y: (bounds.h - h) / 2, w, h };
	}

	// Stores the tablet's screen size. Returns true when it changed.
	setTablet(width: unknown, height: unknown): boolean {
		const w = Util.toNumber(width);
		const h = Util.toNumber(height);
		if (w === null || h === null || w <= 0 || h <= 0) return false;
		if (w === this.tablet.w && h === this.tablet.h) return false;
		this.tablet = { w, h };
		return true;
	}

	// True while the tablet lies on its side.
	isWide(): boolean {
		return this.tablet.w > this.tablet.h;
	}

	// The rectangle the tablet screen maps onto: rect while the tablet is
	// upright. On its side, the smallest tablet shaped rectangle that covers
	// the whole screen from the top left corner, so every screen point can be
	// reached; the part of the tablet past the right or bottom edge maps off
	// screen.
	target(): Rect {
		if (!this.isWide()) return this.rect;
		const t = this.tablet;
		const b = this.bounds;
		const scale = Math.max(b.w / t.w, b.h / t.h);
		return { x: 0, y: 0, w: t.w * scale, h: t.h * scale };
	}

	// The part of the target that lies on the screen.
	visibleRect(): Rect {
		const r = this.target();
		const b = this.bounds;
		return { x: r.x, y: r.y, w: Math.min(r.w, b.w - r.x), h: Math.min(r.h, b.h - r.y) };
	}

	// Where a tablet point may click or scroll on the Mac, in points from the
	// screen's top left: the visible part of the target. With the "canvas"
	// mapping (canvas true) it is the area the tablet view covers from the
	// screen's top left, cut to the screen.
	reach(view: View, canvas?: boolean): Rect {
		if (!canvas) return this.visibleRect();
		const w = this.tablet.w / view.scale;
		const h = this.tablet.h / view.scale;
		return { x: 0, y: 0, w: Math.min(w, this.bounds.w), h: Math.min(h, this.bounds.h) };
	}

	// True when x, y lies inside rect. Points on the right or bottom edge are
	// outside, and so is a point that is not a number.
	static inside(rect: Rect, x: number, y: number): boolean {
		return x >= rect.x && y >= rect.y && x < rect.x + rect.w && y < rect.y + rect.h;
	}

	// The point, in points from the screen's top left, where a scene point
	// x, y of the tablet view lands with mapping m, or null when it falls
	// outside reach. A tablet click or scroll outside reach is dropped, not
	// moved to the edge.
	static mousePoint(m: Mapping, view: View, reach: Rect, x: number, y: number): Point | null {
		const px = m.ox + (x - view.x) * m.scale;
		const py = m.oy + (y - view.y) * m.scale;
		if (!Frame.inside(reach, px, py)) return null;
		return { x: px, y: py };
	}

	// The saved frame for this screen, or a new default frame.
	static restore(screen: HSScreen): Frame {
		const frame = new Frame(screen);
		const saved: unknown = hs.userdefaults.get(SETTINGS_KEY);
		if (!Util.isTable(saved) || saved.screenId !== screen.id || !isRect(saved.rect)) return frame;
		frame.rect = { x: saved.rect.x, y: saved.rect.y, w: saved.rect.w, h: saved.rect.h };
		if (isSize(saved.bounds)) frame.bounds = { w: saved.bounds.w, h: saved.bounds.h };
		frame.follow(screen);
		return frame;
	}

	// The screen a saved frame belongs to, when that screen exists.
	static savedScreen(): HSScreen | null {
		const saved: unknown = hs.userdefaults.get(SETTINGS_KEY);
		if (!Util.isTable(saved) || typeof saved.screenId !== "number") return null;
		return hs.screen.all().find((screen) => screen.id === saved.screenId) ?? null;
	}

	save(): void {
		hs.userdefaults.set(SETTINGS_KEY, { screenId: this.screenId, rect: this.rect, bounds: this.bounds });
	}

	// Keeps the aspect ratio, a minimum width and the whole rect inside bounds.
	static clamp(rect: Rect, bounds: Size): Rect {
		const maxW = Math.min(bounds.w, bounds.h * TABLET_RATIO);
		const w = Math.min(Math.max(rect.w, MIN_WIDTH), maxW);
		const h = w / TABLET_RATIO;
		const x = Math.min(Math.max(rect.x, 0), bounds.w - w);
		const y = Math.min(Math.max(rect.y, 0), bounds.h - h);
		return { x, y, w, h };
	}

	// Moves the rect to a screen, scaled by how much the screen size changed.
	follow(screen: HSScreen): void {
		const bounds = screenBounds(screen);
		const sx = bounds.w / this.bounds.w;
		const sy = bounds.h / this.bounds.h;
		const r = this.rect;
		const w = r.w * Math.min(sx, sy);
		const h = w / TABLET_RATIO;
		const cx = (r.x + r.w / 2) * sx;
		const cy = (r.y + r.h / 2) * sy;
		this.rect = Frame.clamp({ x: cx - w / 2, y: cy - h / 2, w, h }, bounds);
		this.bounds = bounds;
		this.screenId = screen.id;
	}

	// Puts the rect back to the default for a screen.
	reset(screen: HSScreen): void {
		this.bounds = screenBounds(screen);
		this.rect = Frame.defaultRect(this.bounds);
		this.screenId = screen.id;
	}

	// Moves the rect by dx, dy from start, the rect it had when a drag began.
	moveFrom(start: Rect, dx: number, dy: number): void {
		this.rect = Frame.clamp({ x: start.x + dx, y: start.y + dy, w: start.w, h: start.h }, this.bounds);
	}

	// Grows or shrinks the rect from its top left corner by a drag of dx, dy
	// from start, the rect it had when the drag began. The larger of the two
	// changes wins, so a diagonal drag feels natural.
	resizeFrom(start: Rect, dx: number, dy: number): void {
		const wanted = Math.max(start.w + dx, (start.h + dy) * TABLET_RATIO);
		const w = Math.min(wanted, this.bounds.w - start.x, (this.bounds.h - start.y) * TABLET_RATIO);
		this.rect = Frame.clamp({ x: start.x, y: start.y, w, h: w / TABLET_RATIO }, this.bounds);
	}

	// The visible rect in absolute screen coordinates.
	absolute(screen: HSScreen): Rect {
		const f = screen.fullFrame;
		const r = this.visibleRect();
		return { x: f.x + r.x, y: f.y + r.y, w: r.w, h: r.h };
	}

	// The size in pixels of the Mac screen picture: the whole screen fitted
	// into the tablet screen lying on its side, however the tablet is turned
	// now, so upright and sideways send the same picture. Sideways that is the
	// tablet's own scale, so the picture lines up with the mapping.
	captureSize(): Size {
		const t = this.tablet;
		const b = this.bounds;
		const scale = Math.min(Math.max(t.w, t.h) / b.w, Math.min(t.w, t.h) / b.h);
		return { w: Math.floor(b.w * scale + 0.5), h: Math.floor(b.h * scale + 0.5) };
	}

	// Scale and offset that map the tablet view onto the target: a scene point
	// (sx, sy) lands at (ox + (sx - view.x) * scale, oy + (sy - view.y) * scale)
	// in points from the screen's top left.
	mapping(view: View): Mapping {
		const r = this.target();
		return { scale: r.w / (this.tablet.w / view.scale), ox: r.x, oy: r.y };
	}
}
