import type { Choice } from "../list";

// A bookmark as Clay's bookmark chooser lists it.
export interface Bookmark {
	text: string;
	// the folder of the bookmark
	subText: string;
	url: string;
	image?: HSImage | null;
	pageIcon?: boolean;
}

// What is used of Clay's bookmark chooser.
export interface BookmarkChooser {
	load(): Bookmark[];
	open(bookmark: Bookmark): void;
}

export interface BookmarkChoice extends Choice {
	url: string;
	target: Bookmark;
}

// Returns the folder of a bookmark, with the site after it when the address has one.
function detailOf(bookmark: Bookmark): string {
	const site = /^[A-Za-z][A-Za-z0-9+.-]*:\/\/([^/?#]+)/.exec(bookmark.url)?.[1];
	return site ? `${bookmark.subText} · ${site.replace(/^www\./, "")}` : bookmark.subText;
}

function choiceFor(bookmark: Bookmark, index: number): BookmarkChoice {
	const detail = detailOf(bookmark);
	return {
		id: `bookmark:${index}`,
		kind: "bookmark",
		label: "Bookmark",
		text: bookmark.text !== "" ? bookmark.text : bookmark.url,
		detail,
		matchDetail: detail,
		image: bookmark.image,
		pageIcon: bookmark.pageIcon,
		url: bookmark.url,
		target: bookmark,
	};
}

export class BookmarkSource {
	constructor(public chooser: BookmarkChooser) {}

	load(done: (choices: BookmarkChoice[]) => void): void {
		done(this.chooser.load().map(choiceFor));
	}

	pick(choice: BookmarkChoice): void {
		this.chooser.open(choice.target);
	}
}
