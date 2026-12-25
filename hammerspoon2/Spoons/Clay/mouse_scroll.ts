const SCROLL_MOUSE_BUTTON = 2;
const SCROLL_MULTIPLIER = -4;
// Scroll events are counted in lines. Browsers move 40 pixels for each line.
const PIXELS_PER_LINE = 40;

const RING_RADIUS = 22;
const OUTLINE_WIDTH = 1.5;
const ARROW_NEAR = 8;
const ARROW_FAR = 16;
const ARROW_HALF_WIDTH = 5;
const BAND_WIDTH = 3;
const TIP_RADIUS = 4.5;
const FADE_IN = 0.08;
const FADE_OUT = 0.25;
const MOTION_SMOOTHING = 0.35;
const LIT_SHARE = 0.5;

const ACCENT_COLOR: HSCanvasColor = { list: "System", name: "controlAccentColor" };
const OUTLINE_COLOR: HSCanvasColor = { white: 1, alpha: 0.9 };
const IDLE_ARROW_COLOR: HSCanvasColor = { white: 1, alpha: 0.35 };

interface Point {
	x: number;
	y: number;
}

const DIRECTIONS: Point[] = [
	{ x: 0, y: -1 },
	{ x: 1, y: 0 },
	{ x: 0, y: 1 },
	{ x: -1, y: 0 },
];

// Places of the elements on the canvas. The disc is between the band and the arrows.
const BAND = 0;
const FIRST_ARROW = 2;
const TIP = FIRST_ARROW + DIRECTIONS.length;

function arrowPoints(center: Point, direction: Point): Point[] {
	const sideX = -direction.y;
	const sideY = direction.x;
	const at = (distance: number, side: number): Point => ({
		x: center.x + direction.x * distance + sideX * side,
		y: center.y + direction.y * distance + sideY * side,
	});
	return [at(ARROW_FAR, 0), at(ARROW_NEAR, ARROW_HALF_WIDTH), at(ARROW_NEAR, -ARROW_HALF_WIDTH)];
}

class PanIndicator {
	private motion: Point = { x: 0, y: 0 };
	private anchor: Point;
	private canvas: HSCanvas;

	constructor(
		point: Point,
		private screenFrame: HSRect,
	) {
		this.anchor = this.toCanvas(point);
		this.canvas = hs.canvas
			.create(screenFrame)
			.level("overlay")
			.ignoreMouseEvents(true)
			.replaceElements(this.elements())
			.show(FADE_IN);
	}

	private toCanvas(point: Point): Point {
		return { x: point.x - this.screenFrame.x, y: point.y - this.screenFrame.y };
	}

	private ringEdgeToward(tip: Point): Point {
		const dx = tip.x - this.anchor.x;
		const dy = tip.y - this.anchor.y;
		const distance = Math.hypot(dx, dy);
		if (distance <= RING_RADIUS) return tip;
		const scale = RING_RADIUS / distance;
		return { x: this.anchor.x + dx * scale, y: this.anchor.y + dy * scale };
	}

	private elements(): HSCanvasElement[] {
		return [
			{
				type: "segments",
				coordinates: [this.anchor, this.anchor],
				action: "stroke",
				strokeColor: { ...ACCENT_COLOR, alpha: 0.6 },
				strokeWidth: BAND_WIDTH,
			},
			{
				type: "circle",
				center: this.anchor,
				radius: RING_RADIUS,
				action: "strokeAndFill",
				fillColor: { white: 0, alpha: 0.55 },
				strokeColor: OUTLINE_COLOR,
				strokeWidth: OUTLINE_WIDTH,
			},
			...DIRECTIONS.map(
				(direction): HSCanvasElement => ({
					type: "segments",
					coordinates: arrowPoints(this.anchor, direction),
					closed: true,
					action: "fill",
					fillColor: IDLE_ARROW_COLOR,
				}),
			),
			{
				type: "circle",
				center: this.anchor,
				radius: TIP_RADIUS,
				action: "strokeAndFill",
				fillColor: ACCENT_COLOR,
				strokeColor: OUTLINE_COLOR,
				strokeWidth: OUTLINE_WIDTH,
			},
		];
	}

	follow(point: Point, dx: number, dy: number): void {
		const tip = this.toCanvas(point);
		this.canvas.setElementAttribute(BAND, "coordinates", [this.ringEdgeToward(tip), tip]);
		this.canvas.setElementAttribute(TIP, "center", tip);

		this.motion.x += (dx - this.motion.x) * MOTION_SMOOTHING;
		this.motion.y += (dy - this.motion.y) * MOTION_SMOOTHING;
		const strongest = Math.max(Math.abs(this.motion.x), Math.abs(this.motion.y));
		DIRECTIONS.forEach((direction, i) => {
			const along = this.motion.x * direction.x + this.motion.y * direction.y;
			const lit = strongest > 0 && along >= strongest * LIT_SHARE;
			this.canvas.setElementAttribute(FIRST_ARROW + i, "fillColor", lit ? ACCENT_COLOR : IDLE_ARROW_COLOR);
		});
	}

	hide(): void {
		this.canvas.destroy(FADE_OUT);
	}
}

let deferred = false;
let indicator: PanIndicator | null = null;
let lastPoint: Point = { x: 0, y: 0 };
// Scrolling not sent yet, in lines. Only whole lines can be sent.
let pending: Point = { x: 0, y: 0 };

let mouseDownWatcher: HSEventTap | null = null;
let mouseUpWatcher: HSEventTap | null = null;
let dragWatcher: HSEventTap | null = null;

function hideIndicator(): void {
	indicator?.hide();
	indicator = null;
}

// The click that onMouseUp posts comes back to the watchers and has to pass through.
function isScrollButton(e: HSEventTapEvent): boolean {
	return e.buttonNumber === SCROLL_MOUSE_BUTTON && e.sourcePID !== hs.appinfo.pid;
}

function onMouseDown(e: HSEventTapEvent): boolean {
	if (!isScrollButton(e)) return hs.eventtap.emit;
	deferred = true;
	const { x, y } = e.location;
	lastPoint = { x, y };
	pending = { x: 0, y: 0 };
	return hs.eventtap.consume;
}

function onMouseUp(e: HSEventTapEvent): boolean {
	if (!isScrollButton(e)) return hs.eventtap.emit;
	hideIndicator();
	if (!deferred) return hs.eventtap.emit;
	const { x, y } = e.location;
	hs.eventtap.middleClick(x, y);
	return hs.eventtap.consume;
}

function onDrag(e: HSEventTapEvent): boolean {
	if (!isScrollButton(e)) return hs.eventtap.emit;

	deferred = false;
	const { x, y } = e.location;
	const point = { x, y };
	if (!indicator) {
		const screen = hs.mouse.getCurrentScreen();
		if (screen) indicator = new PanIndicator(point, screen.fullFrame);
	}
	const dx = x - lastPoint.x;
	const dy = y - lastPoint.y;
	lastPoint = point;
	indicator?.follow(point, dx, dy);

	pending.x += (-dx * SCROLL_MULTIPLIER) / PIXELS_PER_LINE;
	pending.y += (dy * SCROLL_MULTIPLIER) / PIXELS_PER_LINE;
	const linesX = Math.trunc(pending.x);
	const linesY = Math.trunc(pending.y);
	if (linesX !== 0 || linesY !== 0) {
		pending.x -= linesX;
		pending.y -= linesY;
		hs.eventtap.scrollWheel(linesX, linesY, x, y);
	}
	return hs.eventtap.consume;
}

export const mouseScroll = {
	start(): void {
		const types = hs.eventtap.eventTypes;
		mouseDownWatcher = hs.eventtap.addWatcher([types.otherMouseDown], onMouseDown);
		mouseUpWatcher = hs.eventtap.addWatcher([types.otherMouseUp], onMouseUp);
		dragWatcher = hs.eventtap.addWatcher([types.otherMouseDragged], onDrag);

		mouseDownWatcher?.start();
		mouseUpWatcher?.start();
		dragWatcher?.start();
	},

	stop(): void {
		mouseDownWatcher?.stop();
		mouseUpWatcher?.stop();
		dragWatcher?.stop();
		hideIndicator();
	},
};
