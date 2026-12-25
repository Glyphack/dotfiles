// Clicks further apart than this many points start a new count.
const SAME_SPOT = 8;
// Scroll events count in lines, and macOS moves the content 10 points for a line.
const LINE_POINTS = 10;

export interface Point {
	x: number;
	y: number;
}

interface Click {
	time: number;
	point: Point;
	count: number;
}

// Clicks and scrolls on the Mac for the tablet's pen. Clicks that
// follow each other quickly at the same spot count up, so two taps make a
// double click.
export class Mouse {
	last: Click | null = null;
	// The part of the scrolls so far, in points, that did not fill a whole line.
	rest: Point = { x: 0, y: 0 };

	// The number of this click in a run of quick clicks at one spot.
	clickCount(point: Point, now: number): number {
		const last = this.last;
		if (!last || now - last.time > hs.eventtap.doubleClickInterval()) return 1;
		if (Math.abs(point.x - last.point.x) > SAME_SPOT || Math.abs(point.y - last.point.y) > SAME_SPOT) return 1;
		return last.count + 1;
	}

	// Left clicks at an absolute screen point. An event cannot be given a click
	// number, so a click that follows another is sent as a whole double click.
	click(point: Point): void {
		const now = hs.timer.secondsSinceEpoch();
		const count = this.clickCount(point, now);
		this.last = { time: now, point, count };
		if (count === 1) {
			hs.eventtap.leftClick(point.x, point.y);
			return;
		}
		hs.eventtap.doubleLeftClick(point.x, point.y);
	}

	// Puts the pointer at an absolute screen point and scrolls what is under
	// it by dx, dy points, in whole lines. What is left over is kept for the
	// next scroll, so slow scrolling adds up.
	scroll(point: Point, dx: number, dy: number): void {
		hs.mouse.setAbsolutePosition(point.x, point.y);
		this.rest.x += dx;
		this.rest.y += dy;
		const lines = { x: Math.trunc(this.rest.x / LINE_POINTS), y: Math.trunc(this.rest.y / LINE_POINTS) };
		if (lines.x === 0 && lines.y === 0) return;
		this.rest.x -= lines.x * LINE_POINTS;
		this.rest.y -= lines.y * LINE_POINTS;
		hs.eventtap.scrollWheel(lines.x, lines.y, point.x, point.y);
	}
}
