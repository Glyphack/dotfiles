import { Favicons } from "./favicons";
import { FuzzyChooser } from "./fuzzy_chooser";
import { logger } from "./log";

const APP_SUPPORT_DIR = `${hs.fs.homeDirectory()}/Library/Application Support`;
const ROOT_KEYS = ["bookmark_bar", "other", "synced"];
const ALERT_SECONDS = 2;

const log = logger("clay.bookmarks");

export interface BookmarkChoice {
	text: string;
	// the folders the bookmark is in
	subText: string;
	image?: HSImage;
	url: string;
	bundleId: string;
	// true when image is the icon of the page and not of the browser
	pageIcon?: boolean;
}

// The part of the Clay spoon that opening a bookmark needs.
interface Clay {
	focus: { launchOrFocusOrRotate(target: { app: string; url: string }): void };
}

interface Browser {
	bundleId: string;
	path: string;
	favicons: Favicons;
}

// A bookmark or a folder in the Bookmarks file. Only a bookmark has a url.
interface BookmarkNode {
	type: string;
	name: string;
	url: string;
	children?: BookmarkNode[];
}

function browser(bundleId: string, profileFolder: string): Browser {
	const profileDir = `${APP_SUPPORT_DIR}/${profileFolder}`;
	return {
		bundleId,
		path: `${profileDir}/Bookmarks`,
		favicons: new Favicons(profileDir),
	};
}

// The first of these that has a Bookmarks file is used.
const BROWSERS = [
	browser("com.brave.Browser", "BraveSoftware/Brave-Browser/Default"),
	browser("com.google.Chrome", "Google/Chrome/Default"),
];

// Adds a choice for every bookmark in node and the folders in it. source holds
// the bundle id and the icon of the browser.
function collectBookmarks(
	node: BookmarkNode,
	folderPath: string,
	source: { bundleId: string; icon?: HSImage },
	choices: BookmarkChoice[],
): void {
	for (const child of node.children ?? []) {
		if (child.type === "url") {
			choices.push({
				text: child.name,
				subText: folderPath,
				image: source.icon,
				url: child.url,
				bundleId: source.bundleId,
			});
		} else if (child.type === "folder") {
			const childPath = folderPath === "" ? child.name : `${folderPath} / ${child.name}`;
			collectBookmarks(child, childPath, source, choices);
		}
	}
}

// Returns the browser to list and the version of its file, or null when no
// browser has one.
function currentBrowser(): [Browser, string] | null {
	for (const candidate of BROWSERS) {
		if (!hs.fs.exists(candidate.path)) {
			continue;
		}
		const file = hs.fs.attributes(candidate.path);
		if (file) {
			return [candidate, `${candidate.path}:${file.modificationDate}:${file.size}`];
		}
	}
	return null;
}

// Returns the bookmarks in the file of a browser, or null when it cannot be read.
function readBookmarks(from: Browser): BookmarkChoice[] | null {
	const contents = hs.fs.read(from.path);
	if (contents === null) {
		return null;
	}
	let data: { roots?: Record<string, BookmarkNode | undefined> } | null;
	try {
		data = JSON.parse(contents);
	} catch {
		return null;
	}
	if (!data || !data.roots) {
		return null;
	}
	const choices: BookmarkChoice[] = [];
	const source = { bundleId: from.bundleId, icon: HSImage.fromAppBundle(from.bundleId) ?? undefined };
	for (const key of ROOT_KEYS) {
		const root = data.roots[key];
		if (root) {
			collectBookmarks(root, root.name ?? "", source, choices);
		}
	}
	from.favicons.setImages(choices);
	for (const choice of choices) {
		choice.pageIcon = choice.image !== source.icon;
	}
	return choices;
}

export const BookmarkChooser = {
	chooser: null as FuzzyChooser<BookmarkChoice> | null,
	clay: null as Clay | null,
	// the bookmarks read last, and the version of the file they are from
	choices: [] as BookmarkChoice[],
	version: null as string | null,

	init(clay: Clay): void {
		this.clay = clay;
	},

	// Returns the bookmarks. It is the same list until the file changes.
	load(): BookmarkChoice[] {
		const current = currentBrowser();
		if (!current) {
			return [];
		}
		const [from, version] = current;
		if (version === this.version) {
			return this.choices;
		}
		const choices = readBookmarks(from);
		if (!choices) {
			log.e(`could not read ${from.path}`);
			return this.choices;
		}
		this.choices = choices;
		this.version = version;
		return choices;
	},

	// Returns the URL of the bookmark called name, or null and shows an alert when no bookmark has that name.
	bookmarkToURL(name: string): string | null {
		for (const bookmark of this.load()) {
			if (bookmark.text === name) {
				return bookmark.url;
			}
		}
		hs.ui.alert(`No bookmark named ${name}`).duration(ALERT_SECONDS).show();
		return null;
	},

	open(choice: BookmarkChoice): void {
		this.clay?.focus.launchOrFocusOrRotate({ app: choice.bundleId, url: choice.url });
	},

	show(): void {
		this.chooser?.show();
	},

	toggle(): void {
		this.chooser?.toggle();
	},
};

BookmarkChooser.chooser = new FuzzyChooser<BookmarkChoice>(
	"Bookmark",
	() => {
		const choices = BookmarkChooser.load();
		if (choices.length === 0) {
			hs.ui.alert("No bookmarks found").duration(ALERT_SECONDS).show();
		}
		return choices;
	},
	(choice) => BookmarkChooser.open(choice),
);
