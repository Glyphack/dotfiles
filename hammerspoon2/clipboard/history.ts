import { logger } from "../Spoons/Clay/log";
import type { Pictures } from "./pictures";

const MAX_AGE_SECONDS = 2 * 24 * 60 * 60;
const MAX_ITEMS = 1000;
const CLEAN_INTERVAL_SECONDS = 60 * 60;
const FILE_NAME = "history.jsonl";
const SKIP_BYTES = 64 * 1024;
const LINE_BREAK = 10;

const log = logger("clipboard");

export type Content =
	| { kind: "text"; text: string }
	// text has the paths of the files with one on each line
	| { kind: "files"; text: string; files: string[] }
	// size in pixels
	| { kind: "picture"; width: number; height: number };

export type Item = Content & {
	// hash of the content, so the same content is never listed twice
	id: string;
	// when it was last copied, in seconds
	time: number;
	// name of the app it was copied in
	app?: string;
};

function isTooOld(item: Item): boolean {
	return item.time < hs.timer.secondsSinceEpoch() - MAX_AGE_SECONDS;
}

// The items are newest first. Their file has one item per line as JSON. A new
// item is added to the end, so copying never writes the whole file again. When
// an item is in the file more than once, the last line counts.
export class History {
	items: Item[] = [];
	private path: string;
	private pictures: Pictures;
	// text in lower case by item, made when it is first searched
	private lowered = new WeakMap<Item, string>();
	private listener: (() => void) | null = null;

	constructor(folder: string, pictures: Pictures) {
		this.path = `${folder}/${FILE_NAME}`;
		this.pictures = pictures;
		this.load();
		hs.timer.doEvery(CLEAN_INTERVAL_SECONDS, () => this.dropOld());
	}

	// listener is called after every change.
	onChange(listener: () => void): void {
		this.listener = listener;
	}

	isUsable(item: Item): boolean {
		return !isTooOld(item) && (item.kind !== "picture" || this.pictures.has(item.id));
	}

	load(): void {
		const file = hs.fs.open(this.path, "r");
		if (!file) {
			this.pictures.keepOnly(this.items);
			return;
		}
		const byId = new Map<string, Item>();
		let lines = 0;
		const readLine = (line: string) => {
			lines += 1;
			let item: Item | null = null;
			try {
				item = JSON.parse(line);
			} catch {
				return;
			}
			if (item && this.isUsable(item)) {
				byId.set(item.id, item);
			}
		};
		// Reading stops in front of a line that is not valid text, so that one is skipped.
		while (!file.eachLine(readLine) && file.lastError?.code === "EILSEQ") {
			lines += 1;
			let bytes = file.readBytes(SKIP_BYTES);
			while (bytes && !bytes.includes(LINE_BREAK)) {
				bytes = file.readBytes(SKIP_BYTES);
			}
			if (bytes) {
				file.seek(bytes.indexOf(LINE_BREAK) + 1 - bytes.length, "cur");
			}
		}
		file.close();
		this.items = [...byId.values()].sort((a, b) => b.time - a.time);
		this.pictures.keepOnly(this.items);
		if (lines !== this.items.length) {
			this.save();
		}
	}

	// The old file stays in place until the new one is complete.
	save(): void {
		const lines = this.items.toReversed().map((item) => `${JSON.stringify(item)}\n`);
		if (!hs.fs.write(this.path, lines.join(""))) {
			log.e(`history not saved: ${hs.fs.lastError?.message}`);
		}
	}

	append(item: Item): void {
		const file = hs.fs.open(this.path, "a");
		if (!file) {
			log.e(`item not saved: ${hs.fs.lastError?.message}`);
			return;
		}
		file.writeLine(JSON.stringify(item));
		file.close();
	}

	indexOf(id: string): number {
		return this.items.findIndex((item) => item.id === id);
	}

	find(id: string): Item | undefined {
		return this.items[this.indexOf(id)];
	}

	// Adds item at the place its time gives it. The same content from before is replaced.
	add(item: Item): void {
		const old = this.indexOf(item.id);
		if (old >= 0) {
			this.items.splice(old, 1);
		}
		let index = 0;
		while (index < this.items.length && this.items[index].time > item.time) {
			index += 1;
		}
		this.items.splice(index, 0, item);
		this.append(item);
		this.listener?.();
	}

	removeWhere(shouldRemove: (item: Item) => boolean): void {
		const kept: Item[] = [];
		const removed: Item[] = [];
		for (const item of this.items) {
			(shouldRemove(item) ? removed : kept).push(item);
		}
		if (removed.length === 0) {
			return;
		}
		this.items = kept;
		this.save();
		for (const item of removed) {
			if (item.kind === "picture") {
				this.pictures.delete(item.id);
			}
		}
		this.listener?.();
	}

	remove(ids: string[]): void {
		this.removeWhere((item) => ids.includes(item.id));
	}

	// Removes the items that are too old, and the oldest ones when there are too many.
	dropOld(): void {
		let count = 0;
		this.removeWhere((item) => {
			count += 1;
			return count > MAX_ITEMS || isTooOld(item);
		});
	}

	loweredText(item: Item): string {
		let lowered = this.lowered.get(item);
		if (lowered === undefined) {
			const text = item.kind === "picture" ? `picture image ${item.width}x${item.height}` : item.text;
			lowered = `${text}\n${item.app ?? ""}`.toLowerCase();
			this.lowered.set(item, lowered);
		}
		return lowered;
	}

	// Returns the items that have every word of query in their text or app name.
	search(query: string): Item[] {
		const words = query.toLowerCase().match(/\S+/g) ?? [];
		if (words.length === 0) {
			return this.items;
		}
		return this.items.filter((item) => {
			const text = this.loweredText(item);
			return words.every((word) => text.includes(word));
		});
	}

	// Returns the texts of these items as one text, in the order of ids.
	joinedText(ids: string[]): string {
		const texts: string[] = [];
		for (const id of ids) {
			const item = this.find(id);
			if (item && item.kind !== "picture") {
				texts.push(item.text);
			}
		}
		return texts.join(" ");
	}
}
