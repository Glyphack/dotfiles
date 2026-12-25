import { Util } from "./util";

// An Excalidraw element. points are relative to x, y.
export interface NoteElement {
	id: string;
	type?: string;
	x?: number;
	y?: number;
	width?: number;
	height?: number;
	angle?: number;
	strokeColor?: string;
	strokeWidth?: number;
	opacity?: number;
	text?: string;
	originalText?: string;
	fontSize?: number;
	textAlign?: string;
	endArrowhead?: string;
	isDeleted?: boolean;
	points?: number[][];
	pressures?: number[];
	[key: string]: unknown;
}

// A full Excalidraw document with its kobodraw block.
export interface NoteDocument {
	kobodraw?: { id?: string };
	appState?: { name?: string; scrollX?: unknown; scrollY?: unknown; zoom?: unknown };
	elements?: NoteElement[];
}

// The tablet view: the scene point at the tablet's top left and the zoom.
export interface NoteView {
	x: number;
	y: number;
	scale: number;
}

// What differs between two copies of a note: the ids whose content differs
// and the new ids at the end.
export interface NoteChanges {
	changed: string[];
	added: string[];
}

interface NoteState {
	id: string | null;
	order: string[];
	byId: Record<string, NoteElement>;
	live: Record<string, true>;
}

const LOOK_FIELDS = [
	"type", "x", "y", "width", "height", "angle", "strokeColor", "strokeWidth", "opacity",
	"text", "fontSize", "textAlign", "endArrowhead", "isDeleted",
];

// The elements of the note being shown, in drawing order. byId and live are
// keyed by element id and have no inherited keys, since ids come from the
// network.
export class Note {
	id: string | null = null;
	name: string | null = null;
	view: NoteView = { x: 0, y: 0, scale: 1 };
	order: string[] = [];
	byId: Record<string, NoteElement> = Object.create(null);
	live: Record<string, true> = Object.create(null);

	clear(): void {
		this.order = [];
		this.byId = Object.create(null);
		this.live = Object.create(null);
	}

	// Marks a stroke as still being drawn, or finished when isLive is false.
	setLive(id: string, isLive: boolean): boolean {
		if (this.byId[id] === undefined) return false;
		if (isLive) this.live[id] = true;
		else delete this.live[id];
		return true;
	}

	// Loads a full Excalidraw document with its kobodraw block. When the
	// document is a newer copy of the shown note that keeps every element in
	// the same order, it returns what differs: changed, the ids whose content
	// differs, and added, the new ids at the end. Otherwise it returns null and
	// everything has to be drawn again. Strokes still being drawn keep the
	// points that arrived live.
	load(doc: NoteDocument): NoteChanges | null {
		const meta = Util.isTable(doc.kobodraw) ? doc.kobodraw : {};
		const appState = Util.isTable(doc.appState) ? doc.appState : {};
		const before: NoteState = { id: this.id, order: this.order, byId: this.byId, live: this.live };
		this.clear();
		this.id = meta.id ?? null;
		this.name = appState.name ?? null;
		this.setView(appState.scrollX, appState.scrollY, appState.zoom);
		for (const el of doc.elements ?? []) this.put(el);
		if (before.id === null || before.id !== this.id) return null;
		for (const id of Object.keys(before.live)) {
			if (this.byId[id] !== undefined) this.byId[id] = before.byId[id];
			else this.put(before.byId[id]);
			this.live[id] = true;
		}
		return this.differences(before);
	}

	// What differs from an earlier state of the same note, or null when an
	// element was removed or the order changed.
	differences(before: NoteState): NoteChanges | null {
		for (let i = 0; i < before.order.length; i++) {
			if (this.order[i] !== before.order[i]) return null;
		}
		const changes: NoteChanges = { changed: [], added: [] };
		this.order.forEach((id, i) => {
			if (i >= before.order.length) changes.added.push(id);
			else if (!this.live[id] && !Note.sameLook(before.byId[id], this.byId[id])) changes.changed.push(id);
		});
		return changes;
	}

	// True when two copies of an element draw the same: the fields the overlay
	// uses match, and so do the point count and the last point.
	static sameLook(a: unknown, b: unknown): boolean {
		if (!Util.isTable(a) || !Util.isTable(b)) return false;
		for (const key of LOOK_FIELDS) {
			if (a[key] !== b[key]) return false;
		}
		const pa = (a.points ?? []) as number[][];
		const pb = (b.points ?? []) as number[][];
		if (pa.length !== pb.length) return false;
		if (pa.length === 0) return true;
		const la = pa[pa.length - 1];
		const lb = pb[pb.length - 1];
		return la[0] === lb[0] && la[1] === lb[1];
	}

	// Stores the tablet view from Excalidraw terms: the scene point at the
	// tablet's top left is (-scrollX, -scrollY). zoom is a number or { value: n }.
	setView(scrollX: unknown, scrollY: unknown, zoom: unknown): void {
		const value = Util.isTable(zoom) ? zoom.value : zoom;
		let scale = Util.toNumber(value) ?? 1;
		if (scale <= 0) scale = 1;
		this.view = { x: -(Util.toNumber(scrollX) ?? 0), y: -(Util.toNumber(scrollY) ?? 0), scale };
	}

	// Stores an element. Returns true when the id is new.
	put(el: unknown): boolean {
		if (!Util.isTable(el) || el.id == null) return false;
		const element = el as NoteElement;
		const isNew = this.byId[element.id] === undefined;
		this.byId[element.id] = element;
		if (isNew) this.order.push(element.id);
		return isNew;
	}

	// Appends points (relative to the element's x, y) and their pressures.
	// Returns false when the element is not known.
	appendPoints(id: string, points: unknown, pressures?: unknown): boolean {
		const el = this.byId[id];
		if (!el || !Array.isArray(points)) return false;
		el.points ??= [];
		Util.append(el.points, points);
		if (!Array.isArray(pressures)) return true;
		el.pressures ??= [];
		Util.append(el.pressures, pressures);
		return true;
	}

	// Removes the elements with the given ids. Returns true when any was known.
	remove(ids?: string[] | null): boolean {
		const doomed = new Set<string>();
		for (const id of ids ?? []) {
			if (this.byId[id] !== undefined) doomed.add(id);
			delete this.byId[id];
			delete this.live[id];
		}
		if (doomed.size === 0) return false;
		this.order = this.order.filter((id) => !doomed.has(id));
		return true;
	}

	// Accepts events for the shown note, or adopts the note id when none is
	// shown yet.
	accepts(noteId?: string | null): boolean {
		if (this.id === null) this.id = noteId ?? null;
		return noteId == null || noteId === this.id;
	}
}
