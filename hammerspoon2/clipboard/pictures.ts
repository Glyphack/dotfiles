import { logger } from "../Spoons/Clay/log";
import { Tasks } from "../tasks";
import type { Item } from "./history";

const THUMBNAIL_PIXELS = "96";
const SHELL = "/bin/sh";
// Arguments: the copied data, the PNG to make and the thumbnail to make. The
// data has the PNG's own path when it is a PNG already.
const CONVERT = `
set -e
if [ "$1" != "$2" ]; then
	/usr/bin/sips -s format png "$1" --out "$2"
	rm "$1"
fi
# A picture that is too thin to make smaller is its own thumbnail.
/usr/bin/sips -Z "$4" "$2" --out "$3" || cp "$2" "$3"
`;

const log = logger("clipboard");

export interface CopiedPicture {
	id: string;
	data: Uint8Array;
	isPng: boolean;
}

export interface PictureSize {
	width: number;
	height: number;
}

// Each picture has two files: the full picture as PNG and a small one for the list.
export class Pictures {
	folder: string;
	// ids of the pictures that are being saved
	private saving = new Set<string>();

	constructor(folder: string) {
		this.folder = `${folder}/pictures`;
		if (!hs.fs.exists(this.folder)) {
			hs.fs.mkdir(this.folder);
			hs.fs.setPermissions(folder, 0o700);
		}
	}

	pathOf(id: string): string {
		return `${this.folder}/${id}.png`;
	}

	thumbnailOf(id: string): string {
		return `${this.folder}/${id}.small.png`;
	}

	rawOf(id: string): string {
		return `${this.folder}/${id}.raw`;
	}

	has(id: string): boolean {
		return hs.fs.exists(this.pathOf(id));
	}

	delete(id: string): void {
		for (const path of [this.pathOf(id), this.thumbnailOf(id), this.rawOf(id)]) {
			// deletePath logs an error for a file that is not there.
			if (hs.fs.exists(path)) {
				hs.fs.deletePath(path);
			}
		}
	}

	// Deletes the files of all pictures that are not in items.
	keepOnly(items: Item[]): void {
		const kept = new Set<string>();
		for (const item of items) {
			if (item.kind === "picture") {
				kept.add(item.id);
			}
		}
		const unused = new Set<string>();
		for (const name of hs.fs.list(this.folder) ?? []) {
			const id = name.match(/^([0-9a-fA-F]+)\./)?.[1];
			if (id !== undefined && !kept.has(id)) {
				unused.add(id);
			}
		}
		for (const id of unused) {
			this.delete(id);
		}
	}

	read(id: string): Uint8Array {
		const data: Uint8Array | null = hs.fs.withFile(this.pathOf(id), (file) => file.readBytes());
		if (!data) {
			throw new Error(`picture ${id} could not be read`);
		}
		return data;
	}

	// Reads the size in pixels from the start of the PNG.
	sizeOf(id: string): PictureSize {
		const header: Uint8Array | null = hs.fs.withFile(this.pathOf(id), (file) => file.readBytes(24));
		if (!header) {
			throw new Error(`picture ${id} could not be read`);
		}
		const view = new DataView(header.buffer, header.byteOffset, header.byteLength);
		return { width: view.getUint32(16), height: view.getUint32(20) };
	}

	// Saves a copied picture in the background. done gets its size, and is not
	// called when the picture could not be saved.
	save(picture: CopiedPicture, done: (size: PictureSize) => void): void {
		const id = picture.id;
		if (this.saving.has(id)) {
			return;
		}
		const source = picture.isPng ? this.pathOf(id) : this.rawOf(id);
		const file = hs.fs.open(source, "w");
		if (!file) {
			log.e(`picture not saved: ${hs.fs.lastError?.message}`);
			return;
		}
		file.writeBytes(picture.data);
		file.close();
		this.saving.add(id);
		Tasks.run(
			{
				path: SHELL,
				args: ["-c", CONVERT, "sh", source, this.pathOf(id), this.thumbnailOf(id), THUMBNAIL_PIXELS],
			},
			(result) => {
				this.saving.delete(id);
				if (!result.ok) {
					log.e(`picture not saved: ${result.message}`);
					this.delete(id);
					return;
				}
				done(this.sizeOf(id));
			},
		);
	}
}
