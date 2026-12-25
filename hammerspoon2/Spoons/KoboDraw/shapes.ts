import type { NoteElement } from "./note";
import { Util } from "./util";

export interface Point {
	x: number;
	y: number;
}

// How every element is drawn: a factor on line widths and text sizes, and a
// color that replaces the color of every element.
export interface ShapeStyle {
	strokeScale: number;
	colorOverride?: HSCanvasColor | null;
}

// Excalidraw stroke widths are 1, 2 or 4 scene units; doubling keeps them visible.
const WIDTH_BOOST = 2;

// Where the text frame sits against the element's box for each alignment:
// the share of the spare width that goes left of the text.
const ALIGN_SHARE = { left: 0, center: 0.5, right: 1 };

function isAlign(value: unknown): value is keyof typeof ALIGN_SHARE {
	return typeof value === "string" && Object.hasOwn(ALIGN_SHARE, value);
}

// Turns one Excalidraw element into a list of hs.canvas elements. Coordinates
// stay in scene units; the canvas transformation maps them to screen points,
// which also scales line widths and text sizes.
export const Shapes = {
	color(el: NoteElement, style: ShapeStyle): HSCanvasColor {
		if (style.colorOverride) return style.colorOverride;
		const opacity = (Util.toNumber(el.opacity) ?? 100) / 100;
		return { hex: el.strokeColor ?? "#1e1e1e", alpha: opacity };
	},

	width(el: NoteElement, style: ShapeStyle): number {
		return (Util.toNumber(el.strokeWidth) ?? 2) * WIDTH_BOOST * style.strokeScale;
	},

	line(points: Point[], color: HSCanvasColor, width: number): HSCanvasElement {
		return {
			type: "segments",
			action: "stroke",
			closed: false,
			coordinates: points,
			strokeColor: color,
			strokeWidth: width,
		};
	},

	// Points first to last of an element, which are relative to its x, y, as
	// absolute scene points. first and last count from 1. Without them it
	// returns all points. A single point becomes a line dot long around it:
	// lines have flat ends, so only a line as long as it is wide shows as a dot.
	points(el: NoteElement, first?: number | null, last?: number | null, dot = 0.01): Point[] {
		const all = el.points ?? [];
		const from = Math.max(first ?? 1, 1);
		const to = Math.min(last ?? all.length, all.length);
		const ox = Util.toNumber(el.x) ?? 0;
		const oy = Util.toNumber(el.y) ?? 0;
		const out: Point[] = [];
		for (let i = from; i <= to; i++) {
			const p = all[i - 1];
			out.push({ x: ox + (p[0] ?? 0), y: oy + (p[1] ?? 0) });
		}
		if (out.length !== 1) return out;
		const only = out[0];
		return [{ x: only.x - dot / 2, y: only.y }, { x: only.x + dot / 2, y: only.y }];
	},

	// Points first to last of a freedraw element as one line, all of them
	// without first and last. Lines have flat ends, so parts must overlap by one
	// point to join without a gap. Returns null when the range holds no point.
	stroke(el: NoteElement, first: number | null | undefined, last: number | null | undefined, style: ShapeStyle): HSCanvasElement | null {
		const width = Shapes.width(el, style);
		const points = Shapes.points(el, first, last, width);
		if (points.length === 0) return null;
		return Shapes.line(Shapes.smooth(points, width), Shapes.color(el, style), width);
	},

	// Points of a pen line of this width without the corners that would stick
	// out: the canvas draws them pointed, up to 5 line widths long.
	smooth(points: Point[], width: number): Point[] {
		let [left, right, top, bottom] = [Infinity, -Infinity, Infinity, -Infinity];
		for (const p of points) {
			left = Math.min(left, p.x);
			right = Math.max(right, p.x);
			top = Math.min(top, p.y);
			bottom = Math.max(bottom, p.y);
		}
		if (Math.hypot(right - left, bottom - top) <= width) {
			const x = (left + right) / 2;
			const y = (top + bottom) / 2;
			return [{ x: x - width / 2, y }, { x: x + width / 2, y }];
		}

		const last = points.length - 1;
		const kept = [points[0]];
		for (const p of points.slice(1, last)) {
			const before = kept[kept.length - 1];
			if (Math.hypot(p.x - before.x, p.y - before.y) >= width / 2) kept.push(p);
		}
		kept.push(points[last]);

		const out = [kept[0]];
		for (let i = 1; i < kept.length - 1; i++) {
			const p = kept[i];
			const back = { x: kept[i - 1].x - p.x, y: kept[i - 1].y - p.y };
			const ahead = { x: kept[i + 1].x - p.x, y: kept[i + 1].y - p.y };
			if (back.x * ahead.x + back.y * ahead.y <= 0) {
				out.push(p);
				continue;
			}
			// The same cut on both sides leaves two corners of more than 90 degrees.
			const backLength = Math.hypot(back.x, back.y);
			const aheadLength = Math.hypot(ahead.x, ahead.y);
			const cut = Math.min(width / 4, backLength / 3, aheadLength / 3);
			out.push({ x: p.x + (back.x / backLength) * cut, y: p.y + (back.y / backLength) * cut });
			out.push({ x: p.x + (ahead.x / aheadLength) * cut, y: p.y + (ahead.y / aheadLength) * cut });
		}
		out.push(kept[kept.length - 1]);
		return out;
	},

	freedraw(el: NoteElement, style: ShapeStyle): HSCanvasElement[] {
		const line = Shapes.stroke(el, null, null, style);
		return line ? [line] : [];
	},

	box(kind: "rectangle" | "oval", el: NoteElement, style: ShapeStyle): HSCanvasElement[] {
		return [{
			type: kind,
			action: "stroke",
			frame: { x: el.x ?? 0, y: el.y ?? 0, w: el.width ?? 0, h: el.height ?? 0 },
			strokeColor: Shapes.color(el, style),
			strokeWidth: Shapes.width(el, style),
		}];
	},

	// The two short lines of an arrow head at to, for a line coming from from.
	// Returns null when both points are the same.
	arrowHead(from: Point, to: Point, width: number): Point[] | null {
		const dx = to.x - from.x;
		const dy = to.y - from.y;
		const length = Math.sqrt(dx * dx + dy * dy);
		if (length === 0) return null;
		const ux = dx / length;
		const uy = dy / length;
		const size = Math.max(12, width * 4);
		const cos = Math.cos(Math.PI / 6);
		const sin = Math.sin(Math.PI / 6);
		const left = { x: to.x - size * (ux * cos - uy * sin), y: to.y - size * (uy * cos + ux * sin) };
		const right = { x: to.x - size * (ux * cos + uy * sin), y: to.y - size * (uy * cos - ux * sin) };
		return [left, { x: to.x, y: to.y }, right];
	},

	// Draws a line, adding an arrow head at the last point when the element has one.
	linear(el: NoteElement, style: ShapeStyle): HSCanvasElement[] {
		const width = Shapes.width(el, style);
		const points = Shapes.points(el, null, null, width);
		if (points.length < 2) return [];
		const color = Shapes.color(el, style);
		const shaft = Shapes.line(points, color, width);
		const wantsHead = el.type === "arrow" || typeof el.endArrowhead === "string";
		if (!wantsHead) return [shaft];
		const head = Shapes.arrowHead(points[points.length - 2], points[points.length - 1], width);
		if (!head) return [shaft];
		return [shaft, Shapes.line(head, color, width)];
	},

	text(el: NoteElement, style: ShapeStyle): HSCanvasElement[] {
		const text = String(el.text ?? el.originalText ?? "");
		const size = (Util.toNumber(el.fontSize) ?? 20) * style.strokeScale;
		const width = Util.toNumber(el.width) ?? 0;
		const w = Math.max(width, size) * 1.5 + size;
		const h = Math.max(Util.toNumber(el.height) ?? 0, size * 1.25) * 1.5;
		const align = isAlign(el.textAlign) ? el.textAlign : "left";
		const x = (Util.toNumber(el.x) ?? 0) + (width - w) * ALIGN_SHARE[align];
		return [{
			type: "text",
			text,
			textSize: size,
			textColor: Shapes.color(el, style),
			textAlignment: align,
			frame: { x, y: el.y ?? 0, w, h },
		}];
	},

	// The four sides of a diamond inside the element's box as one closed line.
	diamond(el: NoteElement, style: ShapeStyle): HSCanvasElement[] {
		const x = Util.toNumber(el.x) ?? 0;
		const y = Util.toNumber(el.y) ?? 0;
		const w = Util.toNumber(el.width) ?? 0;
		const h = Util.toNumber(el.height) ?? 0;
		const cx = x + w / 2;
		const cy = y + h / 2;
		const corners = [{ x: cx, y }, { x: x + w, y: cy }, { x: cx, y: y + h }, { x, y: cy }, { x: cx, y }];
		return [Shapes.line(corners, Shapes.color(el, style), Shapes.width(el, style))];
	},

	// The canvas elements that draw el. Deleted elements and unknown types give none.
	render(el: NoteElement, style: ShapeStyle): HSCanvasElement[] {
		if (el.isDeleted === true) return [];
		const fn = Object.hasOwn(Shapes.byType, el.type ?? "") ? Shapes.byType[el.type ?? ""] : null;
		if (!fn) return [];
		return fn(el, style);
	},

	byType: {} as Record<string, (el: NoteElement, style: ShapeStyle) => HSCanvasElement[]>,
};

Shapes.byType = {
	freedraw: Shapes.freedraw,
	line: Shapes.linear,
	arrow: Shapes.linear,
	rectangle: (el, style) => Shapes.box("rectangle", el, style),
	ellipse: (el, style) => Shapes.box("oval", el, style),
	diamond: Shapes.diamond,
	text: Shapes.text,
};
