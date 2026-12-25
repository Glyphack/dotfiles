import { fzy } from "./fzy";
import { onShutdown } from "./on_shutdown";

const EXACT = 0;
const FUZZY = 1;

// What is searched for a choice.
interface Entry {
	text: string;
	// text in lower case
	lower: string;
	group: number;
}

interface Match {
	tier: number;
	score: number;
	index: number;
	group: number;
}

class FuzzyQuery {
	words: string[];

	constructor(text: string) {
		this.words = text.toLowerCase().match(/\S+/g) ?? [];
	}

	match(entry: Entry): { tier: number; score: number } | null {
		let tier = EXACT;
		let score = 0;
		for (const word of this.words) {
			if (!fzy.has_match(word, entry.lower, true)) {
				return null;
			}
			if (!entry.lower.includes(word)) {
				tier = FUZZY;
			}
			score = score + fzy.score(word, entry.text);
		}
		return { tier, score };
	}

	// Ranks entries and returns their places in entries, counted from 0. Exact
	// matches come before fuzzy ones. Among matches that are equally exact, lower
	// groups come first, then better scores.
	rank(entries: Entry[]): number[] {
		const matches: Match[] = [];
		entries.forEach((entry, index) => {
			const match = this.match(entry);
			if (match) {
				matches.push({ ...match, index, group: entry.group });
			}
		});
		matches.sort((a, b) => {
			if (a.tier !== b.tier) {
				return a.tier - b.tier;
			}
			if (a.group !== b.group) {
				return a.group - b.group;
			}
			if (a.score !== b.score) {
				return a.score > b.score ? -1 : 1;
			}
			return a.index - b.index;
		});
		return matches.map((match) => match.index);
	}
}

export interface FuzzyChoice {
	text: string;
	subText: string;
	image?: HSImage;
}

export class FuzzyChooser<Choice extends FuzzyChoice> {
	load: () => Choice[];
	group: (choice: Choice) => number;
	choices: Choice[] = [];
	// the entries of a list of choices, in the same order
	searched: { choices: Choice[]; entries: Entry[] } = { choices: [], entries: [] };
	chooser: HSChooser;

	// pick gets a copy of the picked choice, with the same fields. group is optional.
	// It returns a number for a choice, and among matches that are equally exact,
	// choices in lower groups are listed first.
	constructor(
		placeholder: string,
		load: () => Choice[],
		pick: (choice: Choice) => void,
		group?: (choice: Choice) => number,
	) {
		this.load = load;
		this.group = group ?? (() => 0);
		this.chooser = hs.chooser.create();
		this.chooser.placeholder = placeholder;
		this.chooser.width = 0.4;
		this.chooser.onSelect = (choice) => {
			if (choice) {
				pick(choice as Choice);
			}
		};
		// Given a function, the chooser lists what it returns for the query and
		// does no matching of its own.
		this.chooser.setChoices((query) => this.filter(query));
		onShutdown(() => {
			this.chooser.hide();
		});
	}

	filter(query: string): Choice[] {
		if (query === "") {
			return this.choices;
		}
		if (this.searched.choices !== this.choices) {
			const entries = this.choices.map((choice) => {
				const text = `${choice.text} ${choice.subText}`;
				return { text, lower: text.toLowerCase(), group: this.group(choice) };
			});
			this.searched = { choices: this.choices, entries };
		}
		return new FuzzyQuery(query).rank(this.searched.entries).map((index) => this.choices[index]);
	}

	// Replaces the choices, refreshing the open list with the current query.
	setChoices(choices: Choice[]): void {
		this.choices = choices;
		if (!this.chooser.isVisible) {
			return;
		}
		// Refreshing moves the selection to the first row, so it is put back.
		const row = this.chooser.selectedRow;
		this.chooser.refreshChoices();
		this.chooser.selectedRow = row;
	}

	show(): void {
		this.choices = this.load();
		this.chooser.query = "";
		this.chooser.show();
	}

	toggle(): void {
		if (this.chooser.isVisible) {
			this.chooser.hide();
			return;
		}
		this.show();
	}
}
