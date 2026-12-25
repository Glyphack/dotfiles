import { fzy } from "../Spoons/Clay/fzy";

// How well a query matches a choice, best first.
const EXACT = 1;
const TITLE_START = 2;
const WORD_START = 3;
const INITIALS = 4;
const INSIDE = 5;
const DETAIL = 6;
const FUZZY = 7;

// Score of a word equal to the whole title, above every score of a partial match.
const MAX_SCORE = 1000;

// What a choice is found by: its text and its optional keywords, which count as
// titles, and its matchDetail.
export interface Searchable {
	text: string;
	matchDetail: string;
	keywords?: string[];
}

interface Title {
	text: string;
	lower: string;
	initials: string;
}

interface Match {
	tier: number;
	score: number;
}

interface Ranked extends Match {
	index: number;
	group: number;
}

// True when a word of text starts at position.
function startsWord(text: string, position: number): boolean {
	const before = text.charAt(position - 1);
	// Characters above 127 are letters outside ASCII.
	if (!/[A-Za-z0-9\u0080-\uffff]/.test(before)) {
		return true;
	}
	return /[a-z]/.test(before) && /[A-Z]/.test(text.charAt(position));
}

// Returns the first letter of every word in text, in lower case.
function initialsOf(text: string): string {
	let initials = "";
	for (let position = 0; position < text.length; position++) {
		const char = text[position];
		if (/[A-Za-z0-9]/.test(char) && startsWord(text, position)) {
			initials += char.toLowerCase();
		}
	}
	return initials;
}

// Returns how well word is contained in a title, or null when it is not. The
// initials of a title have to start with word, and a title of one word has none.
function tierIn(title: Title, word: string): number | null {
	const byInitials = title.initials.length > 1 && title.initials.startsWith(word) ? INITIALS : null;
	let position = title.lower.indexOf(word);
	if (position === -1) {
		return byInitials;
	}
	if (position === 0) {
		return TITLE_START;
	}
	while (position !== -1) {
		if (startsWord(title.text, position)) {
			return WORD_START;
		}
		position = title.lower.indexOf(word, position + 1);
	}
	return byInitials ?? INSIDE;
}

function scoreIn(title: Title, word: string): number {
	if (title.initials === word) {
		return MAX_SCORE;
	}
	return Math.max(-MAX_SCORE, Math.min(MAX_SCORE, fzy.score(word, title.text)));
}

// SearchText is the text of a choice a query is matched against.
class SearchText {
	titles: Title[] = [];
	detail: string;

	constructor(choice: Searchable) {
		this.detail = choice.matchDetail.toLowerCase();
		this.addTitle(choice.text);
		for (const keyword of choice.keywords ?? []) {
			this.addTitle(keyword);
		}
	}

	addTitle(text: string): void {
		text = text.slice(0, fzy.get_max_length());
		this.titles.push({ text, lower: text.toLowerCase(), initials: initialsOf(text) });
	}

	// Returns the tier and score of the title that contains word best.
	containing(word: string): Match | null {
		let best: Match | null = null;
		for (const title of this.titles) {
			const tier = tierIn(title, word);
			if (tier === null || (best !== null && tier > best.tier)) {
				continue;
			}
			const score = scoreIn(title, word);
			if (best === null || tier !== best.tier || score > best.score) {
				best = { tier, score };
			}
		}
		return best;
	}

	// Returns the best score of the titles that have the letters of word in order.
	fuzzyScore(word: string): number | null {
		let score: number | null = null;
		for (const title of this.titles) {
			if (fzy.has_match(word, title.lower, true)) {
				score = Math.max(score ?? -MAX_SCORE, scoreIn(title, word));
			}
		}
		return score;
	}

	// Returns the tier and score of word, or null when it does not match.
	match(word: string): Match | null {
		const contained = this.containing(word);
		if (contained) {
			return contained;
		}
		if (this.detail.includes(word)) {
			return { tier: DETAIL, score: 0 };
		}
		const score = this.fuzzyScore(word);
		if (score !== null) {
			return { tier: FUZZY, score };
		}
		return null;
	}

	// Returns the tier of a whole query, or null when no title starts with it.
	tierOfPhrase(phrase: string): number | null {
		let tier: number | null = null;
		for (const title of this.titles) {
			if (title.lower === phrase) {
				return EXACT;
			}
			if (title.lower.startsWith(phrase)) {
				tier = TITLE_START;
			}
		}
		return tier;
	}
}

// The search text of each choice, dropped together with the choice.
const searchTexts = new WeakMap<Searchable, SearchText>();

function searchTextOf(choice: Searchable): SearchText {
	const known = searchTexts.get(choice);
	if (known) {
		return known;
	}
	const searchText = new SearchText(choice);
	searchTexts.set(choice, searchText);
	return searchText;
}

class FuzzyQuery {
	words: string[];
	phrase: string;

	constructor(text: string) {
		this.words = text.toLowerCase().match(/\S+/g) ?? [];
		this.phrase = this.words.join(" ");
	}

	// Every word has to match. The word that matches worst sets the tier.
	match(searchText: SearchText): Match | null {
		const match: Match = { tier: TITLE_START, score: 0 };
		for (const word of this.words) {
			const found = searchText.match(word);
			if (!found) {
				return null;
			}
			match.tier = Math.max(match.tier, found.tier);
			match.score = match.score + found.score;
		}
		match.tier = searchText.tierOfPhrase(this.phrase) ?? match.tier;
		return match;
	}
}

// Negative when a is the better match.
function compare(a: Ranked, b: Ranked): number {
	if (a.tier !== b.tier) {
		return a.tier - b.tier;
	}
	if (a.group !== b.group) {
		return a.group - b.group;
	}
	if (a.score !== b.score) {
		return b.score - a.score;
	}
	return a.index - b.index;
}

// Returns the choices that match query, best first. A title equal to the query
// comes first, then one that starts with it, then one where a word starts with
// it, then one whose words have it as initials, then one that contains it, then
// a match in the detail line, then a title that has the letters in order. group
// returns a number for a choice, and among equally good matches lower groups are
// listed first. What a choice is found by must not change after its first ranking.
export function rank<Choice extends Searchable>(choices: Choice[], query: string, group: (choice: Choice) => number): Choice[] {
	const fuzzyQuery = new FuzzyQuery(query);
	if (fuzzyQuery.words.length === 0) {
		return choices;
	}
	const matches: Ranked[] = [];
	choices.forEach((choice, index) => {
		const match = fuzzyQuery.match(searchTextOf(choice));
		if (match) {
			matches.push({ ...match, index, group: group(choice) });
		}
	});
	matches.sort(compare);
	return matches.map((match) => choices[match.index]);
}
