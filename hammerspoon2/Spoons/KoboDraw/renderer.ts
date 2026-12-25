import type { Note, NoteElement } from "./note";
import type { Overlay } from "./overlay";
import { Shapes, type ShapeStyle } from "./shapes";
import { DelayedTimer, Util } from "./util";

const REDRAW_SECONDS = 0.03;
const SETTLE_SECONDS = 1.0;
const RECENT_WEIGHT_MIN = 700;
const RECENT_WEIGHT_FACTOR = 14;
// About what an element itself costs on a redraw, counted in points.
const ELEMENT_WEIGHT = 25;
const LIVE_POINTS_LIMIT = 100;

export interface RendererSettings {
	strokeScale: number;
	colorOverride?: HSCanvasColor | string | null;
}

// The ink canvas: canvas element count per settled id, settled ids to draw
// again, and the weight of all settled elements.
interface InkState {
	pieces: Map<string, number>;
	dirty: Set<string>;
	weight: number;
}

// The recent canvas: its ids in order, their weight, and what still has to be
// appended. from is the point an element is drawn from, null for all of it.
interface RecentState {
	order: string[];
	weight: number;
	pending: { id: string; from: number | null }[];
	stale: boolean;
}

// The live canvas: its ids in order, one canvas element each. Per id, drawn is
// the point count already drawn. frozen is the point the live line starts at
// when the part before it is on the recent canvas. That part ends one point
// later: lines have flat ends, so the two must overlap to join without a gap.
interface LiveState {
	order: string[];
	drawn: Map<string, number>;
	frozen: Map<string, number>;
	stale: boolean;
}

function redraw(canvas: HSCanvas | null, elements: HSCanvasElement[]): void {
	canvas?.replaceElements(elements);
}

// Copies the note into three canvases. A canvas redraws every element whenever
// one of them changes, so elements are split by age:
//   live    strokes being drawn, one line each. Once a line holds
//           LIVE_POINTS_LIMIT points it moves to the recent canvas and the
//           live line starts again at its end, so a long stroke never makes a
//           redraw slower.
//   recent  elements finished since the last settle.
//   ink     settled elements. It is only redrawn when elements settle, change
//           or are removed, never while the pen moves.
// Recent elements settle into the ink canvas in one batch once no stroke has
// started for SETTLE_SECONDS, or when their weight reaches a limit. The limit
// grows with the square root of the ink weight: a large note settles less often.
// Changes are collected and written by a short timer, so a burst of messages
// costs one canvas update.
export class Renderer {
	overlay: Overlay;
	note: Note;
	style: ShapeStyle;
	// everything has to be drawn again
	stale = true;
	// the canvas transformation has to be set again
	viewDirty = true;
	timer: HSTimer | null = null;
	settleTimer: DelayedTimer;
	// the canvas of each id that is not settled
	layer!: Map<string, "live" | "recent">;
	ink!: InkState;
	recent!: RecentState;
	live!: LiveState;

	constructor(overlay: Overlay, note: Note, settings: RendererSettings) {
		this.overlay = overlay;
		this.note = note;
		this.style = {
			strokeScale: settings.strokeScale,
			colorOverride: settings.colorOverride ? Util.toColor(settings.colorOverride) : null,
		};
		this.reset();
		this.settleTimer = new DelayedTimer(SETTLE_SECONDS, () => this.settle());
	}

	// Forgets where every element is drawn.
	reset(): void {
		this.layer = new Map();
		this.ink = { pieces: new Map(), dirty: new Set(), weight: 0 };
		this.recent = { order: [], weight: 0, pending: [], stale: false };
		this.live = { order: [], drawn: new Map(), frozen: new Map(), stale: false };
	}

	// Asks for a redraw soon. While the overlay is hidden nothing is drawn;
	// everything is marked to be drawn again once it is shown.
	schedule(): void {
		if (this.timer) return;
		if (!this.overlay.visible) {
			this.stale = true;
			return;
		}
		this.timer = hs.timer.doAfter(REDRAW_SECONDS, () => this.flush());
	}

	// Draws what was left out while the overlay was hidden.
	resume(): void {
		if (this.stale || this.viewDirty) this.schedule();
	}

	markAll(): void {
		this.stale = true;
		this.schedule();
	}

	markView(): void {
		this.viewDirty = true;
		this.schedule();
	}

	// A new element: a stroke still being drawn goes to the live canvas,
	// anything else to the recent canvas.
	add(id: string): void {
		if (this.layer.has(id)) {
			this.markElement(id);
			return;
		}
		if (this.note.live[id]) {
			this.layer.set(id, "live");
			this.live.drawn.set(id, 0);
			this.live.order.push(id);
			this.settleTimer.stop();
		} else {
			this.toRecent(id, null);
		}
		this.schedule();
	}

	// Puts an element on the recent canvas, whole or from point from.
	toRecent(id: string, from: number | null): void {
		this.layer.set(id, "recent");
		this.recent.order.push(id);
		this.recent.pending.push({ id, from });
		this.recent.weight += this.weight(id);
		this.settleTimer.start();
	}

	weight(id: string): number {
		return ELEMENT_WEIGHT + (this.note.byId[id]?.points?.length ?? 0);
	}

	// An element whose content changed.
	markElement(id: string): void {
		const layer = this.layer.get(id);
		if (layer === "live") {
			this.live.stale = true;
			if (this.live.frozen.has(id)) this.recent.stale = true;
		} else if (layer === "recent") {
			this.recent.stale = true;
		} else {
			this.ink.dirty.add(id);
		}
		this.schedule();
	}

	// New points for a stroke.
	markPoints(id: string): void {
		if (this.layer.get(id) === "live") {
			this.schedule();
			return;
		}
		this.markElement(id);
	}

	// A finished stroke moves from the live canvas to the recent canvas, where
	// it joins the parts of it that are there already.
	markFinished(id: string): void {
		if (this.layer.get(id) !== "live") {
			this.markElement(id);
			return;
		}
		const live = this.live;
		live.order = live.order.filter((other) => other !== id);
		const from = live.frozen.get(id) ?? null;
		live.drawn.delete(id);
		live.frozen.delete(id);
		live.stale = true;
		this.toRecent(id, from);
		this.schedule();
	}

	// Moves every recent element to the ink canvas.
	settle(): void {
		const recent = this.recent;
		if (recent.order.length === 0) return;
		for (const id of recent.order) {
			this.layer.delete(id);
			if (this.note.byId[id]) this.ink.dirty.add(id);
		}
		this.ink.weight += recent.weight;
		recent.order = [];
		recent.weight = 0;
		recent.stale = true;
		this.schedule();
	}

	// The weight at which the recent elements settle.
	recentLimit(): number {
		return Math.max(RECENT_WEIGHT_MIN, RECENT_WEIGHT_FACTOR * Math.sqrt(this.ink.weight));
	}

	flush(): void {
		this.timer = null;
		if (!this.overlay.ink) return;
		if (!this.overlay.visible) {
			this.stale = true;
			return;
		}
		if (this.viewDirty) {
			this.overlay.applyView(this.note.view);
			this.viewDirty = false;
		}
		if (this.stale) {
			this.rebuildAll();
			return;
		}
		if (!this.patchInk(this.overlay.ink)) this.rebuildInk();
		this.ink.dirty.clear();
		if (this.recent.stale) this.rebuildRecent();
		else this.appendRecent();
		if (this.live.stale) this.rebuildLive();
		else this.updateLive();
		if (this.recent.weight >= this.recentLimit()) this.settle();
	}

	// Draws everything again: strokes being drawn on the live canvas, all
	// other elements on the ink canvas.
	rebuildAll(): void {
		this.reset();
		for (const id of this.note.order) {
			if (!this.note.live[id]) continue;
			this.layer.set(id, "live");
			this.live.order.push(id);
		}
		this.rebuildInk();
		this.rebuildRecent();
		this.rebuildLive();
		this.stale = false;
	}

	rebuildInk(): void {
		const all: HSCanvasElement[] = [];
		this.ink.pieces.clear();
		this.ink.weight = 0;
		for (const id of this.note.order) {
			if (this.layer.has(id)) continue;
			const list = Shapes.render(this.note.byId[id], this.style);
			this.ink.pieces.set(id, list.length);
			this.ink.weight += this.weight(id);
			Util.append(all, list);
		}
		redraw(this.overlay.ink, all);
	}

	// Writes only the changed settled elements. Returns false when the ink
	// canvas has to be drawn again.
	patchInk(canvas: HSCanvas): boolean {
		const ink = this.ink;
		if (ink.dirty.size === 0) return true;
		let index = 0;
		for (const id of this.note.order) {
			let known = ink.pieces.get(id);
			if (ink.dirty.has(id) && !this.layer.has(id)) {
				const list = Shapes.render(this.note.byId[id], this.style);
				if (!Renderer.writePieces(canvas, index, known, list)) return false;
				ink.pieces.set(id, list.length);
				known = list.length;
			}
			index += known ?? 0;
		}
		return true;
	}

	// Writes the canvas elements of one note element at index. known is how
	// many it has there now, undefined for a new one, which can only go at the
	// end. Returns false when they do not fit in place.
	static writePieces(canvas: HSCanvas, index: number, known: number | undefined, list: HSCanvasElement[]): boolean {
		if (known === undefined) {
			if (index !== canvas.elementCount()) return false;
			if (list.length > 0) canvas.appendElements(list);
			return true;
		}
		if (known !== list.length) return false;
		list.forEach((piece, i) => canvas.assignElement(piece, index + i));
		return true;
	}

	appendRecent(): void {
		const recent = this.recent;
		if (recent.pending.length === 0) return;
		const out: HSCanvasElement[] = [];
		for (const item of recent.pending) {
			const el = this.note.byId[item.id];
			if (!el) continue;
			if (item.from === null) {
				Util.append(out, Shapes.render(el, this.style));
				continue;
			}
			const part = Shapes.stroke(el, item.from, null, this.style);
			if (part) out.push(part);
		}
		recent.pending = [];
		if (out.length > 0) this.overlay.recent?.appendElements(out);
	}

	// Draws every recent element whole, plus the parts of strokes being drawn
	// that were moved here.
	rebuildRecent(): void {
		const recent = this.recent;
		const out: HSCanvasElement[] = [];
		const kept: string[] = [];
		for (const id of recent.order) {
			const el = this.note.byId[id];
			if (!el) continue;
			kept.push(id);
			Util.append(out, Shapes.render(el, this.style));
		}
		for (const id of this.live.order) {
			const el = this.note.byId[id];
			const frozen = this.live.frozen.get(id);
			if (!el || frozen === undefined) continue;
			const part = Shapes.stroke(el, 1, frozen + 1, this.style);
			if (part) out.push(part);
		}
		redraw(this.overlay.recent, out);
		recent.order = kept;
		recent.pending = [];
		recent.stale = false;
	}

	// The line of a stroke being drawn: its points after the part on the recent
	// canvas.
	liveLine(id: string, el: NoteElement): HSCanvasElement | null {
		return Shapes.stroke(el, this.live.frozen.get(id) ?? 1, null, this.style);
	}

	// Draws the points that arrived for every stroke being drawn.
	updateLive(): void {
		const live = this.live;
		const canvas = this.overlay.live;
		if (!canvas) return;
		for (const [i, id] of live.order.entries()) {
			const el = this.note.byId[id];
			const count = el?.points?.length ?? 0;
			if (count <= (live.drawn.get(id) ?? 0)) continue;
			if (i > canvas.elementCount()) {
				this.rebuildLive();
				return;
			}
			this.freezeLong(id, el, count);
			const line = this.liveLine(id, el);
			if (!line) continue;
			if (i === canvas.elementCount()) canvas.appendElements([line]);
			else canvas.setElementAttribute(i, "coordinates", line.coordinates);
			live.drawn.set(id, count);
		}
	}

	// Moves the live line of a stroke to the recent canvas when it has grown to
	// LIVE_POINTS_LIMIT points.
	freezeLong(id: string, el: NoteElement, count: number): void {
		const live = this.live;
		if (count - (live.frozen.get(id) ?? 1) < LIVE_POINTS_LIMIT) return;
		const line = this.liveLine(id, el);
		if (line) this.overlay.recent?.appendElements([line]);
		live.frozen.set(id, count - 1);
	}

	// Draws every stroke being drawn again, one line each. A stroke without
	// points or without its element leaves the live canvas.
	rebuildLive(): void {
		const live = this.live;
		const out: HSCanvasElement[] = [];
		const kept: string[] = [];
		for (const id of live.order) {
			const el = this.note.byId[id];
			const line = el ? this.liveLine(id, el) : null;
			if (!line) {
				this.layer.delete(id);
				live.drawn.delete(id);
				live.frozen.delete(id);
				continue;
			}
			kept.push(id);
			out.push(line);
			live.drawn.set(id, el.points?.length ?? 0);
		}
		redraw(this.overlay.live, out);
		live.order = kept;
		live.stale = false;
	}

	stop(): void {
		this.timer?.stop();
		this.timer = null;
		this.settleTimer.stop();
	}
}
