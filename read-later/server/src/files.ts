/**
 * The files of the vault, for a program next to Obsidian and iCloud. It only
 * reaches Reading/ and Clippings/, and follows no link out of them. A file is
 * written whole under another name and then put in place, after a last look
 * that nobody changed it meanwhile. Everything here is done in one go, so two
 * requests never mix.
 */
import fs from 'node:fs';
import path from 'node:path';
import { randomBytes } from 'node:crypto';
import { parse as parseYaml } from 'yaml';

export const ROOTS = ['Reading', 'Clippings'];
const FRONT_MATTER = /^---[ \t]*\r?\n([\s\S]*?\r?\n)?---[ \t]*(?:\r?\n|$)/;

/** iCloud has not brought a file to this computer, so it is not known what is in the vault. */
export class NotDownloaded extends Error {
	constructor(where: string) {
		super(`iCloud has not downloaded everything in ${where}. Open that folder in Finder and wait, then try again.`);
	}
}

export interface Note {
	/** From the vault, like Reading/Inbox/Title.md. */
	path: string;
	name: string;
	properties: Record<string, unknown>;
	created: number;
}

export class Files {
	private readonly known = new Map<string, { stamp: string; note: Note }>();
	readonly vault: string;

	constructor(vault: string) {
		this.vault = fs.realpathSync(vault);
	}

	/**
	 * The place on disk. Nothing outside Reading and Clippings, whatever is
	 * asked: not by its name, and not through a link in the vault.
	 */
	private at(file: string): string {
		const full = path.resolve(this.vault, file);
		const inside = (place: string) => ROOTS.includes(path.relative(this.vault, place).split(path.sep)[0] ?? '');
		// The part of the path that is there already, as it really is.
		let there = full;
		while (!fs.existsSync(there)) {
			there = path.dirname(there);
		}
		const real = path.join(fs.realpathSync(there), path.relative(there, full));
		if (!inside(full) || real !== full || file.includes('\0') || fs.lstatSync(full, { throwIfNoEntry: false })?.isSymbolicLink()) {
			throw new Error(`${file} is not in Reading or Clippings.`);
		}
		return full;
	}

	/** Null when there is none. */
	read(file: string): string | null {
		const full = this.at(file);
		try {
			return fs.readFileSync(full, 'utf8');
		} catch (error) {
			if ((error as NodeJS.ErrnoException).code !== 'ENOENT') {
				throw error;
			}
			if (fs.existsSync(path.join(path.dirname(full), `.${path.basename(full)}.icloud`))) {
				throw new NotDownloaded(file);
			}
			return null;
		}
	}

	exists(file: string): boolean {
		return fs.existsSync(this.at(file));
	}

	/** The notes of a folder. `complete` is false when iCloud keeps some of them elsewhere. */
	notes(folder: string): { notes: Note[]; complete: boolean } {
		const full = this.at(folder);
		const names = fs.existsSync(full) ? fs.readdirSync(full).sort() : [];
		const notes = names.filter((name) => name.endsWith('.md') && !name.startsWith('.')).flatMap((name) => {
			const note = this.note(`${folder}/${name}`);
			return note ? [note] : [];
		});
		return { notes, complete: !names.some((name) => /^\..*\.icloud$/.test(name)) };
	}

	private note(file: string): Note | null {
		const stat = fs.statSync(this.at(file), { throwIfNoEntry: false });
		if (!stat?.isFile()) {
			return null;
		}
		const stamp = `${stat.mtimeMs} ${stat.size}`;
		const known = this.known.get(file);
		if (known?.stamp === stamp) {
			return known.note;
		}
		const note = {
			path: file,
			name: path.basename(file, '.md'),
			properties: propertiesOf(this.read(file) ?? ''),
			created: stat.birthtimeMs,
		};
		this.known.set(file, { stamp, note });
		return note;
	}

	/** Changes a text file, and makes it when it is missing. Written only when its text changes. */
	edit(file: string, change: (text: string) => string): void {
		const full = this.at(file);
		for (let tries = 0; ; tries++) {
			const before = this.read(file);
			const after = change(before ?? '');
			if (after === (before ?? '')) {
				return;
			}
			fs.mkdirSync(path.dirname(full), { recursive: true });
			// Obsidian and iCloud leave names with a dot in front alone.
			const draft = path.join(path.dirname(full), `.${randomBytes(6).toString('hex')}.tmp`);
			try {
				const handle = fs.openSync(draft, 'wx');
				fs.writeFileSync(handle, after);
				fs.fsyncSync(handle);
				fs.closeSync(handle);
				// Somebody typed in it since it was read: start again with that text.
				if (this.read(file) !== before) {
					if (tries === 5) {
						throw new Error(`${file} keeps changing.`);
					}
					continue;
				}
				fs.renameSync(draft, full);
				return;
			} finally {
				fs.rmSync(draft, { force: true });
			}
		}
	}

	/** Moves a note to another folder, under a name that is free there. Nothing is ever written over. */
	move(file: string, folder: string): void {
		fs.mkdirSync(this.at(folder), { recursive: true });
		fs.renameSync(this.at(file), this.at(this.freePath(folder, path.basename(file, '.md'))));
	}

	/** Title.md, Title 1.md and so on. */
	freePath(folder: string, name: string): string {
		for (let i = 0; ; i++) {
			const file = `${folder}/${name}${i ? ` ${i}` : ''}.md`;
			if (this.read(file) === null) {
				return file;
			}
		}
	}
}

export function bodyOf(text: string): string {
	return text.slice(FRONT_MATTER.exec(text)?.[0].length ?? 0);
}

export function propertiesOf(text: string): Record<string, unknown> {
	try {
		const properties: unknown = parseYaml(FRONT_MATTER.exec(text)?.[1] ?? '');
		return properties && typeof properties === 'object' ? (properties as Record<string, unknown>) : {};
	} catch {
		return {};
	}
}
