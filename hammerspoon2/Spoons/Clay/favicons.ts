import { logger } from "./log";

const { DatabaseSync } = require("node:sqlite");

const log = logger("clay.favicons");

// Finds the largest tab icon saved for a page. Icon type 1 is the icon shown on the tab,
// the other types are touch and web app icons that look different.
const ICON_QUERY = `
SELECT favicon_bitmaps.image_data
FROM icon_mapping
JOIN favicons ON favicons.id = icon_mapping.icon_id
JOIN favicon_bitmaps ON favicon_bitmaps.icon_id = favicons.id
WHERE icon_mapping.page_url = ?
	AND favicons.icon_type = 1
	AND length(favicon_bitmaps.image_data) > 0
ORDER BY favicon_bitmaps.width DESC
LIMIT 1`;

export interface PageChoice {
	url: string;
	image?: HSImage;
}

// Reads the page icons a Chromium browser saved in the Favicons database of a profile.
export class Favicons {
	path: string;
	// images made in the latest setImages call, by the hash of their png data
	images = new Map<string, HSImage>();

	constructor(profileDir: string) {
		this.path = `${profileDir}/Favicons`;
	}

	// The database is opened as immutable because the browser keeps it locked while it runs.
	uri(): string {
		const path = this.path.replace(/[%?#]/g, (char) => `%${char.charCodeAt(0).toString(16).toUpperCase()}`);
		return `file:${path}?immutable=1`;
	}

	// Returns the png data of the icon saved for url, or null when there is none.
	savedPng(query: StatementSync, url: string): Uint8Array | null {
		try {
			const row: { image_data: Uint8Array } | undefined = query.get(url);
			return row ? row.image_data : null;
		} catch (error) {
			log.e(`could not read the icon of ${url}: ${error}`);
			return null;
		}
	}

	// Sets the image of each choice to the icon the browser shows for its url.
	// Choices whose page has no saved icon keep their image.
	setImages(choices: PageChoice[]): void {
		let db: DatabaseSync;
		try {
			db = new DatabaseSync(this.uri(), { readOnly: true });
		} catch (error) {
			log.e(`could not open ${this.path}: ${error}`);
			return;
		}
		let query: StatementSync;
		try {
			query = db.prepare(ICON_QUERY);
		} catch (error) {
			log.e(`could not read ${this.path}: ${error}`);
			db.close();
			return;
		}
		const images = new Map<string, HSImage>();
		for (const choice of choices) {
			const png = this.savedPng(query, choice.url);
			if (png) {
				const key = hs.hashing.md5(png);
				const image = images.get(key) ?? this.images.get(key) ?? HSImage.fromUint8Array(png);
				if (image) {
					images.set(key, image);
					choice.image = image;
				}
			}
		}
		this.images = images;
		// Closing the database also finalizes the query.
		db.close();
	}
}
