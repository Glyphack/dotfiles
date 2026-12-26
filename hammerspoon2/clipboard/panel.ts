import { Tasks } from "../tasks";
import { Panel as Base, type PageMessage } from "../ui";
import type { History, Item } from "./history";
import type { Pictures } from "./pictures";
import type { Recorder } from "./recorder";

const MAX_TITLE = 160;
const MAX_PREVIEW = 20000;
const MAX_PREVIEW_FILES = 20;
// Characters of a text that are looked at to make its title.
const TITLE_SOURCE_LENGTH = 2000;
// Seconds the other app gets to take the keyboard back before the paste.
const PASTE_DELAY = 0.08;
// Seconds between two looks at whether the other app is in front, and for how long.
const PASTE_INTERVAL = 0.02;
const PASTE_TIMEOUT = 1;
const ALERT_SECONDS = 2;
// A web page can only drag text out of its window. macOS keeps what is dragged on
// a pasteboard of its own, and this puts files on it while the drag is going on.
const DRAG_SCRIPT = `
	ObjC.import("AppKit")
	function run(paths) {
		const pb = $.NSPasteboard.pasteboardWithName($.NSPasteboardNameDrag)
		pb.clearContents
		pb.writeObjects($(paths.map(p => $.NSURL.fileURLWithPath(p))))
	}`;

export interface Row {
	id: string;
	kind: Item["kind"];
	time: number;
	app?: string;
	title: string;
	isLink?: boolean;
}

export interface FilePreview {
	name: string;
	folder: string;
	// picture of the file as Finder shows it
	icon?: string;
	isMissing: boolean;
}

export interface PanelParts {
	history: History;
	pictures: Pictures;
	recorder: Recorder;
	// path of a script that replaces the picture on the clipboard with its text
	ocrScript: string;
}

// Returns the start of text on one line.
function titleOf(text: string): string {
	const start = text.trimStart().slice(0, TITLE_SOURCE_LENGTH);
	return Base.cut(start.replace(/\s+/g, " "), MAX_TITLE)[0];
}

function nameOf(path: string): string {
	return path.match(/([^/]+)\/*$/)?.[1] ?? path;
}

function filePreviewOf(path: string): FilePreview {
	const name = nameOf(path);
	const home = `${hs.fs.homeDirectory()}/`;
	const folder = path.slice(0, -name.length);
	return {
		name,
		folder: folder.startsWith(home) ? `~/${folder.slice(home.length)}` : folder,
		icon: HSImage.iconForFile(path)?.toDataURL() ?? undefined,
		isMissing: !hs.fs.exists(path),
	};
}

function fileTitleOf(files: string[]): string {
	const name = nameOf(files[0]);
	return files.length === 1 ? name : `${name} and ${files.length - 1} more`;
}

function rowOf(item: Item): Row {
	const row = { id: item.id, kind: item.kind, time: item.time, app: item.app };
	if (item.kind === "picture") {
		return { ...row, title: `Picture ${item.width} × ${item.height}` };
	}
	if (item.kind === "files") {
		return { ...row, title: fileTitleOf(item.files) };
	}
	return { ...row, title: titleOf(item.text), isLink: /^\s*https?:\/\/\S+\s*$/.test(item.text) };
}

// The window with the clipboard history. The page gets short titles only. The
// text of the selected item is sent when it is needed, and pictures are read
// from disk by the page itself.
export class Panel extends Base {
	readonly name = "clipboard";
	readonly size = { w: 820, h: 500 };
	private history: History;
	private pictures: Pictures;
	private recorder: Recorder;
	private ocrScript: string;
	// true while the script reads a picture
	private reading = false;
	// rows by item, so they are made once
	private rows = new WeakMap<Item, Row>();

	readonly handlers = {
		preview: (message: PageMessage) => {
			this.sendPreview(message.ids as string[]);
		},
		paste: (message: PageMessage) => {
			this.hide();
			this.copy(message.ids as string[]);
			this.pasteWhenBack();
		},
		drag: (message: PageMessage) => {
			this.dragFiles(message.id as string);
		},
		delete: (message: PageMessage) => {
			this.history.remove(message.ids as string[]);
		},
		ocr: (message: PageMessage) => {
			this.readPicture((message.ids as string[])[0]);
		},
	};

	constructor(parts: PanelParts) {
		super();
		this.history = parts.history;
		this.pictures = parts.pictures;
		this.recorder = parts.recorder;
		this.ocrScript = parts.ocrScript;
		this.history.onChange(() => {
			if (this.visible) {
				this.draw();
			}
		});
	}

	rowFor(item: Item): Row {
		let row = this.rows.get(item);
		if (!row || row.time !== item.time) {
			row = rowOf(item);
			this.rows.set(item, row);
		}
		return row;
	}

	// Returns what the page needs to draw the current query.
	state(): { rows: Row[]; seq: number; folder: string } {
		const rows = this.history.search(this.query.text).map((item) => this.rowFor(item));
		return { rows, seq: this.query.seq, folder: this.pictures.folder };
	}

	sendPreview(ids: string[]): void {
		const item = ids.length === 1 ? this.history.find(ids[0]) : undefined;
		if (item?.kind === "files") {
			const files = item.files.slice(0, MAX_PREVIEW_FILES).map(filePreviewOf);
			this.sendToPage("showFiles", { ids, files, count: item.files.length });
			return;
		}
		const text = this.history.joinedText(ids);
		const [shown, isCut] = Base.cut(text, MAX_PREVIEW);
		this.sendToPage("preview", { ids, text: shown, isCut, length: [...text].length });
	}

	showStatus(text: string): void {
		this.sendToPage("showStatus", { text });
	}

	// Makes the drag that the page just started carry the files of an item.
	dragFiles(id: string): void {
		const item = this.history.find(id);
		if (item?.kind !== "files") {
			return;
		}
		const files = item.files.filter((path) => hs.fs.exists(path));
		if (files.length === 0) {
			this.showStatus("The file is not there any more");
			return;
		}
		Tasks.run({ path: "/usr/bin/osascript", args: ["-l", "JavaScript", "-e", DRAG_SCRIPT, ...files] }, (result) => {
			if (!result.ok) {
				hs.ui.alert(`The file could not be dragged: ${result.message}`).duration(ALERT_SECONDS).show();
			}
		});
	}

	// Copies one item as it is, and the texts of several items as one text.
	copy(ids: string[]): void {
		if (ids.length > 1) {
			hs.pasteboard.writeString(this.history.joinedText(ids));
			return;
		}
		const item = this.history.find(ids[0]);
		if (!item) {
			throw new Error(`item ${ids[0]} is not in the history`);
		}
		this.recorder.copy(item);
	}

	// Pastes the clipboard into the app from before the panel, once that app has the
	// keyboard again. When another app is in front by then, nothing is pasted.
	pasteWhenBack(): void {
		this.stopTimer("paste");
		let tries = Math.floor(PASTE_TIMEOUT / PASTE_INTERVAL);
		this.timers.set(
			"paste",
			hs.timer.doEvery(PASTE_INTERVAL, () => {
				tries -= 1;
				if (this.origin?.isInFront() && !this.onScreen) {
					this.pasteSoon();
					return;
				}
				if (tries <= 0) {
					this.stopTimer("paste");
				}
			}),
		);
	}

	pasteSoon(): void {
		this.startTimer("paste", PASTE_DELAY, () => {
			if (this.origin?.isInFront()) {
				hs.eventtap.keyStroke(["cmd"], "v");
			}
		});
	}

	// Copies the text in a picture. The panel stays open and shows the text.
	readPicture(id: string): void {
		const item = this.history.find(id);
		if (!item || this.reading) {
			return;
		}
		this.recorder.write(item);
		this.showStatus("Reading the text…");
		this.reading = true;
		Tasks.run({ path: this.ocrScript }, (result) => {
			this.reading = false;
			this.recorder.check();
			this.reportOcr(result.ok ? null : (result.message.match(/[^\n]+/)?.[0] ?? "The picture could not be read"));
		});
	}

	// problem is what went wrong, or null when the text is on the clipboard.
	reportOcr(problem: string | null): void {
		const message = problem ?? "Text copied";
		if (!this.visible) {
			hs.ui.alert(message).duration(ALERT_SECONDS).show();
			return;
		}
		if (problem === null) {
			// Without a search the new text is the first row, and that one is selected.
			this.resetPage();
		}
		this.showStatus(message);
	}

	prepare(): void {
		this.stopTimer("paste");
		this.recorder.check();
		this.history.dropOld();
	}
}
