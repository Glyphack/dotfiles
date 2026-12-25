interface SavedFrame {
	windowId: number;
	action: string;
	frame: HSRect;
}

let savedFrame: SavedFrame | null = null;

function focused(): HSWindow | null {
	return hs.window.focusedWindow();
}

function withUndo(win: HSWindow, action: string, applyFn: () => void): void {
	const id = win.id;
	if (id <= 0) return;
	if (savedFrame && savedFrame.windowId === id && savedFrame.action === action) {
		win.frame = savedFrame.frame;
		savedFrame = null;
		return;
	}
	const frame = win.frame;
	if (!frame) return;
	savedFrame = { windowId: id, action, frame };
	applyFn();
}

function followWindow(win: HSWindow): void {
	win.focus();
	const frame = win.frame;
	if (!frame) return;
	hs.mouse.setAbsolutePosition(frame.x + frame.w / 2, frame.y + frame.h / 2);
}

interface GridCell {
	column: number;
	row: number;
}

interface GridArea {
	x: number;
	y: number;
	w: number;
	h: number;
}

const GRID_KEYS = ["qwerty", "asdfgh", "zxcvbn"];
const GRID_COLUMNS = GRID_KEYS[0].length;
const GRID_ROWS = GRID_KEYS.length;
// Points left free on every side of a window placed on the grid.
const GRID_MARGIN = 5;
const GRID_TEXT_SIZE = 200;
const CELL_COLOR = { white: 0, alpha: 0.25 };
const SELECTED_COLOR = { red: 0.2, green: 0.7, blue: 0, alpha: 0.4 };
const HIGHLIGHT_COLOR = { red: 0.8, green: 0.8, blue: 0 };
const CYCLING_HIGHLIGHT_COLOR = { red: 0, green: 0.8, blue: 0.8 };
const HELP_TEXT = "    ←→↑↓:select screen\n ⇥:next win  ⇧⇥:prev win\n  space:fullscreen esc:exit";
const HELP_SIZE = { w: 550, h: 150 };

// The frame that covers every grid cell from one corner cell to the other, in
// a grid that fills area.
export function gridSpan(area: GridArea, corner: GridCell, opposite: GridCell): GridArea {
	const cellWidth = area.w / GRID_COLUMNS;
	const cellHeight = area.h / GRID_ROWS;
	const left = Math.min(corner.column, opposite.column);
	const top = Math.min(corner.row, opposite.row);
	const columns = Math.abs(corner.column - opposite.column) + 1;
	const rows = Math.abs(corner.row - opposite.row) + 1;
	return {
		x: area.x + left * cellWidth + GRID_MARGIN,
		y: area.y + top * cellHeight + GRID_MARGIN,
		w: columns * cellWidth - 2 * GRID_MARGIN,
		h: rows * cellHeight - 2 * GRID_MARGIN,
	};
}

// A block of cells, from the cell that was picked first to the opposite corner.
export class GridSelection {
	constructor(
		readonly corner: GridCell,
		readonly opposite: GridCell = corner,
	) {}

	get topLeft(): GridCell {
		return {
			column: Math.min(this.corner.column, this.opposite.column),
			row: Math.min(this.corner.row, this.opposite.row),
		};
	}

	get isOneCell(): boolean {
		return this.corner.column === this.opposite.column && this.corner.row === this.opposite.row;
	}

	covers(cell: GridCell): boolean {
		const { column, row } = this.topLeft;
		return (
			cell.column >= column &&
			cell.column <= Math.max(this.corner.column, this.opposite.column) &&
			cell.row >= row &&
			cell.row <= Math.max(this.corner.row, this.opposite.row)
		);
	}

	// Moves the opposite corner, which stops at the edge of the grid.
	stretch(columns: number, rows: number): GridSelection {
		return new GridSelection(this.corner, {
			column: Math.min(Math.max(this.opposite.column + columns, 0), GRID_COLUMNS - 1),
			row: Math.min(Math.max(this.opposite.row + rows, 0), GRID_ROWS - 1),
		});
	}
}

interface WindowCycle {
	start: HSWindow;
	windows: HSWindow[];
	index: number;
}

// Covers the screen of a window with a grid, one key per cell. The first key
// picks a cell and the second key makes the window fill every cell between the
// two. Once tab was used, the grid goes on to the next window after each move
// and stays open until escape.
class GridOverlay {
	private canvas: HSCanvas | null = null;
	private modal = hs.hotkey.createModal();
	private area = new HSRect(0, 0, 0, 0);
	private selection: GridSelection | null = null;
	private cycling: WindowCycle | null = null;

	constructor(private win: HSWindow) {
		GRID_KEYS.forEach((keys, row) => {
			[...keys].forEach((key, column) => {
				this.modal.bind([], key, () => this.pick({ column, row }));
			});
		});
		this.modal.bind([], "tab", () => this.cycle(1));
		this.modal.bind(["shift"], "tab", () => this.cycle(-1));
		this.modal.bind([], "left", () => this.arrow(-1, 0, (screen) => screen.toWest()));
		this.modal.bind([], "right", () => this.arrow(1, 0, (screen) => screen.toEast()));
		this.modal.bind([], "up", () => this.arrow(0, -1, (screen) => screen.toNorth()));
		this.modal.bind([], "down", () => this.arrow(0, 1, (screen) => screen.toSouth()));
		this.modal.bind([], "return", () => this.apply());
		this.modal.bind([], "space", () => {
			this.win.toggleFullscreen();
			if (this.win.isFullscreen) this.close();
		});
		this.modal.bind([], "delete", () => this.select(null));
		this.modal.bind([], "escape", this.close);
	}

	open(): void {
		hs.screen.on("spaceChange", this.close);
		hs.screen.on("change", this.close);
		this.modal.enter();
		this.draw();
	}

	// Draws an empty grid on the screen of the window.
	private draw(): void {
		this.canvas?.destroy();
		this.canvas = null;
		this.selection = null;
		const frame = this.win.frame;
		const screen = this.win.screen;
		if (!frame || !screen) {
			this.close();
			return;
		}
		this.area = screen.frame;
		const { x: left, y: top, w, h } = this.area;
		const cellWidth = w / GRID_COLUMNS;
		const cellHeight = h / GRID_ROWS;
		const highlight = this.cycling ? CYCLING_HIGHLIGHT_COLOR : HIGHLIGHT_COLOR;
		const elements: HSCanvasElement[] = [
			{
				type: "rectangle",
				action: "strokeAndFill",
				frame: { x: frame.x - left, y: frame.y - top, w: frame.w, h: frame.h },
				fillColor: { ...highlight, alpha: 0.5 },
				strokeColor: highlight,
				strokeWidth: 30,
			},
		];
		GRID_KEYS.forEach((keys, row) => {
			[...keys].forEach((key, column) => {
				const x = column * cellWidth;
				const y = row * cellHeight;
				elements.push({
					type: "rectangle",
					action: "strokeAndFill",
					frame: { x, y, w: cellWidth, h: cellHeight },
					fillColor: CELL_COLOR,
					strokeColor: { white: 0 },
					strokeWidth: 5,
				});
				elements.push({
					type: "text",
					text: key.toUpperCase(),
					textSize: GRID_TEXT_SIZE,
					textColor: { white: 1 },
					textAlignment: "center",
					frame: { x, y: y + cellHeight / 2 - GRID_TEXT_SIZE / 2, w: cellWidth, h: GRID_TEXT_SIZE * 1.1 },
				});
			});
		});
		// Sits on the line between the first two rows, clear of the keys.
		const helpFrame = {
			x: w / 2 - HELP_SIZE.w / 2,
			y: h / 2 - (HELP_SIZE.h * 2) / 3 - cellHeight / 2,
			...HELP_SIZE,
		};
		elements.push({
			type: "rectangle",
			action: "strokeAndFill",
			frame: helpFrame,
			fillColor: CELL_COLOR,
			strokeColor: { white: 0 },
			strokeWidth: 5,
		});
		elements.push({
			type: "text",
			text: HELP_TEXT,
			textFont: "LucidaGrande",
			textSize: 40,
			textColor: { white: 1 },
			frame: helpFrame,
		});
		this.canvas = hs.canvas.create(this.area).level("overlay").ignoreMouseEvents(true).appendElements(elements).show();
	}

	private select(selection: GridSelection | null): void {
		this.selection = selection;
		for (let row = 0; row < GRID_ROWS; row++) {
			for (let column = 0; column < GRID_COLUMNS; column++) {
				const color = selection?.covers({ column, row }) ? SELECTED_COLOR : CELL_COLOR;
				// The highlight comes first, then every cell has its rectangle and its key.
				this.canvas?.setElementAttribute(1 + 2 * (row * GRID_COLUMNS + column), "fillColor", color);
			}
		}
	}

	private pick(cell: GridCell): void {
		if (!this.selection) {
			this.select(new GridSelection(cell));
			return;
		}
		this.place(gridSpan(this.area, this.selection.topLeft, cell));
	}

	// One selected cell moves the window there without changing its size.
	private apply(): void {
		if (!this.selection) return;
		const span = gridSpan(this.area, this.selection.corner, this.selection.opposite);
		if (!this.selection.isOneCell) {
			this.place(span);
			return;
		}
		const frame = this.win.frame;
		if (!frame) return;
		this.place({ x: span.x, y: span.y, w: frame.w, h: frame.h });
	}

	private place(frame: GridArea): void {
		this.win.frame = new HSRect(frame.x, frame.y, frame.w, frame.h);
		if (this.cycling) {
			this.cycle(1);
		} else {
			this.close();
		}
	}

	// Stretches the selection, or moves the window to the screen on that side
	// when nothing is selected.
	private arrow(columns: number, rows: number, neighbor: (screen: HSScreen) => HSScreen | null): void {
		if (this.selection) {
			this.select(this.selection.stretch(columns, rows));
			return;
		}
		const screen = this.win.screen;
		const next = screen && neighbor(screen);
		if (!next) return;
		this.win.moveToScreen(next, { duration: 0 });
		this.draw();
	}

	// The first tab stays on the current window and only starts the cycle.
	private cycle(step: number): void {
		if (this.cycling) {
			const { windows, index } = this.cycling;
			this.cycling.index = (index + step + windows.length) % windows.length;
		} else {
			const start = this.win;
			const windows = hs.window.orderedWindows().filter((win) => win.isStandard || win.id === start.id);
			if (windows.length === 0) return;
			this.cycling = { start, windows, index: Math.max(windows.findIndex((win) => win.id === start.id), 0) };
		}
		this.win = this.cycling.windows[this.cycling.index];
		this.win.focus();
		this.draw();
	}

	private close = (): void => {
		hs.screen.off("spaceChange", this.close);
		hs.screen.off("change", this.close);
		this.modal.destroy();
		this.canvas?.destroy();
		gridOverlay = null;
		this.cycling?.start.focus();
	};
}

let gridOverlay: GridOverlay | null = null;

export const window = {
	snap(unit: HSRect, action: string): void {
		const win = focused();
		if (!win) return;
		withUndo(win, action, () => {
			const screen = win.screen;
			if (!screen) return;
			win.frame = unit.fromUnitRect(screen.frame);
		});
	},

	left(): void {
		window.snap(new HSRect(0, 0, 0.5, 1), "left");
	},

	right(): void {
		window.snap(new HSRect(0.5, 0, 0.5, 1), "right");
	},

	top(): void {
		window.snap(new HSRect(0, 0, 1, 0.5), "top");
	},

	bottom(): void {
		window.snap(new HSRect(0, 0.5, 1, 0.5), "bottom");
	},

	center(): void {
		const win = focused();
		if (!win) return;
		withUndo(win, "center", () => {
			win.centerOnScreen();
		});
	},

	// Fills the screen the focused window sits on. Running it again puts the
	// window back where it was, as long as it is still on that screen.
	maximize(): void {
		const win = focused();
		if (!win) return;
		const screen = win.screen;
		if (!screen) return;
		withUndo(win, `maximize:${screen.id}`, () => {
			win.frame = screen.frame;
		});
	},

	grid(): void {
		if (gridOverlay) return;
		const win = hs.window.frontmostWindow();
		if (!win) return;
		if (win.isFullscreen) win.isFullscreen = false;
		gridOverlay = new GridOverlay(win);
		gridOverlay.open();
	},

	// Moves the focused window to the next screen, keeping its size and its
	// relative position. Screens wrap around, so the last screen leads back to
	// the first. Focus and the mouse pointer go with the window.
	nextScreen(): void {
		const win = focused();
		if (!win) return;
		const screen = win.screen;
		if (!screen) return;
		win.moveToScreen(screen.next(), { resize: false, ensureInBounds: true });
		followWindow(win);
	},

	previousScreen(): void {
		const win = focused();
		if (!win) return;
		const screen = win.screen;
		if (!screen) return;
		win.moveToScreen(screen.previous(), { resize: false, ensureInBounds: true });
		followWindow(win);
	},
};
