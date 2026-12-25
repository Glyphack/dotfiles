// Answers spell check and dictionary requests for the define panel, outside of
// Hammerspoon. It reads one request per line and writes one answer per line.
// osascript runs it as a plain script, so it has no imports or exports.
//
// A request is a HelperRequest as JSON in base64. An answer is: the id, a
// space, the page function to call, a space, its JSON argument. It has only
// ASCII characters, so it can be read in parts.

type HelperRequest = import("./messages").HelperRequest;
type RequestSettings = import("./messages").RequestSettings;

declare const ObjC: {
	import(framework: string): void;
	bindFunction(name: string, types: [result: string, parameters: string[]]): void;
	unwrap(value: any): any;
};
// The macOS functions and classes.
declare const $: any;
declare function Ref(): any;

interface Spelling {
	text: string;
	misspelled: boolean;
	unchecked: boolean;
	guesses: string[];
	completions: string[];
	seq?: number;
}

interface DictionaryRecord {
	headword: string;
	xml?: string;
	html?: string;
}

interface FoundRecords {
	name: string;
	records: DictionaryRecord[];
}

interface LookupResult {
	word: string;
	languages: {
		code: string;
		name: string;
		layout: string;
		dictionaries: FoundRecords[];
		thesaurus: DictionaryRecord[];
		translate: boolean;
	}[];
	suggestions?: string[];
}

ObjC.import("AppKit");
ObjC.import("CoreServices");
ObjC.bindFunction("DCSCopyAvailableDictionaries", ["id", []]);
ObjC.bindFunction("DCSDictionaryGetName", ["id", ["id"]]);
ObjC.bindFunction("DCSCopyRecordsForSearchString", ["id", ["id", "id", "unsigned long", "unsigned long"]]);
ObjC.bindFunction("DCSRecordCopyData", ["id", ["id", "unsigned long"]]);
ObjC.bindFunction("DCSRecordGetHeadword", ["id", ["id"]]);

const EXACT_MATCH = 0;
const XML_FORMAT = 0;
const STYLED_PAGE_FORMAT = 2;
const WARM_UP_WORD = "a";

// The items of an NSArray, without converting them.
function itemsOf(list: any): any[] {
	if (!list || list.isNil()) {
		return [];
	}
	return Array.from({ length: Number(list.count) }, (_, index) => list.objectAtIndex(index));
}

function stringsOf(list: any): string[] {
	return itemsOf(list).map((item) => ObjC.unwrap(item));
}

function textOf(value: any): string {
	return value && !value.isNil() ? value.js : "";
}

// The words without an empty one, and without one that only differs in capitals.
function differentWords(words: string[]): string[] {
	const seen = new Set<string>([""]);
	return words.filter((word) => {
		const key = word.toLowerCase();
		if (seen.has(key)) {
			return false;
		}
		seen.add(key);
		return true;
	});
}

// Gives every language a share of the limit.
function interleave(lists: string[][], limit: number): string[] {
	const longest = Math.max(0, ...lists.map((list) => list.length));
	const turns = Array.from({ length: longest }, (_, turn) => lists.filter((list) => turn < list.length).map((list) => list[turn]));
	return differentWords(turns.flat()).slice(0, limit);
}

const checker = $.NSSpellChecker.sharedSpellChecker;
const spellLanguages = stringsOf(checker.availableLanguages);

// With guessesOnlyWhenNeeded the guesses are left out when the text is spelled
// right or can still grow into a word.
function spell(text: string, settings: RequestSettings, guessesOnlyWhenNeeded: boolean): Spelling {
	const str = $(text);
	const range = $.NSMakeRange(0, str.length);
	const checked = settings.codes.filter((code) => spellLanguages.includes(code));
	let misspelled = checked.length > 0;
	const completions: string[][] = [];
	for (const code of checked) {
		const bad = checker.checkSpellingOfStringStartingAtLanguageWrapInSpellDocumentWithTagWordCount(str, 0, code, false, 0, Ref());
		if (Number(bad.length) === 0) {
			misspelled = false;
		}
		completions.push(stringsOf(checker.completionsForPartialWordRangeInStringLanguageInSpellDocumentWithTag(range, str, code, 0)));
	}
	// Letters past the Latin blocks belong to a script such as Arabic or Cyrillic.
	const otherScript = /[\u0250-\uffff]/.test(text);
	const spelling: Spelling = {
		text,
		misspelled,
		unchecked: checked.length === 0 || (checked.length < settings.codes.length && otherScript),
		completions: interleave(completions, settings.maxCompletions),
		guesses: [],
	};
	const canGrow = spelling.completions.length > 0;
	if (guessesOnlyWhenNeeded && (canGrow || !(spelling.misspelled || spelling.unchecked))) {
		return spelling;
	}
	const guesses = checked.map((code) => stringsOf(checker.guessesForWordRangeInStringLanguageInSpellDocumentWithTag(range, str, code, 0)));
	spelling.guesses = interleave(guesses, settings.maxGuesses);
	return spelling;
}

let installed: { name: string; dictionary: any }[] | null = null;

function installedDictionaries(): { name: string; dictionary: any }[] {
	installed ??= itemsOf($.DCSCopyAvailableDictionaries().allObjects).map((dictionary) => ({
		name: textOf($.DCSDictionaryGetName(dictionary)),
		dictionary,
	}));
	return installed;
}

function recordsOf(dictionary: any, word: string, format: number): DictionaryRecord[] {
	const list = $.DCSCopyRecordsForSearchString(dictionary, $(word), EXACT_MATCH, 0);
	const records = itemsOf(list).map((record): DictionaryRecord => {
		const headword = textOf($.DCSRecordGetHeadword(record));
		const data = textOf($.DCSRecordCopyData(record, format));
		return format === XML_FORMAT ? { headword, xml: data } : { headword, html: data };
	});
	const same = records.filter((record) => record.headword.toLowerCase() === word.toLowerCase());
	return same.length > 0 ? same : records;
}

// Searches the dictionaries whose name matches pattern.
function search(pattern: string | undefined, word: string, format: number): FoundRecords[] {
	if (!pattern) {
		return [];
	}
	const regex = new RegExp(pattern);
	return installedDictionaries()
		.filter((entry) => regex.test(entry.name))
		.map((entry) => ({ name: entry.name, records: recordsOf(entry.dictionary, word, format) }))
		.filter((found) => found.records.length > 0);
}

// Returns what the page draws for a word: a tab per language, and suggestions
// when no language knows the word.
function lookup(word: string, settings: RequestSettings): LookupResult {
	const languages = settings.languages.map((language) => ({
		code: language.code,
		name: language.name,
		layout: language.layout || "page",
		dictionaries: search(language.dictionary, word, language.layout === "oxford" ? XML_FORMAT : STYLED_PAGE_FORMAT),
		thesaurus: search(language.thesaurus, word, XML_FORMAT).flatMap((found) => found.records),
		translate: language.translate === true,
	}));
	if (languages.some((language) => language.dictionaries.length > 0 || language.thesaurus.length > 0)) {
		return { word, languages };
	}
	const { guesses, completions } = spell(word, settings, false);
	return { word, languages, suggestions: differentWords([...guesses, ...completions]).slice(0, settings.maxSuggestions) };
}

function answer(request: HelperRequest): string {
	switch (request.type) {
		case "suggest":
			return `onSuggest ${JSON.stringify({ ...spell(request.text, request, true), seq: request.seq })}`;
		case "lookup":
			return `onResult ${JSON.stringify(lookup(request.word, request))}`;
		case "warm":
			spell(WARM_UP_WORD, request, false);
			lookup(WARM_UP_WORD, request);
			return "warmed {}";
	}
}

function ascii(text: string): string {
	return text.replace(/[\u007f-\uffff]/g, (character) => `\\u${character.charCodeAt(0).toString(16).padStart(4, "0")}`);
}

function decode(line: string): HelperRequest {
	const data = $.NSData.alloc.initWithBase64EncodedStringOptions(line, 0);
	return JSON.parse($.NSString.alloc.initWithDataEncoding(data, $.NSUTF8StringEncoding).js);
}

function reply(line: string): string {
	let id = 0;
	try {
		const request = decode(line);
		id = request.id;
		return `${id} ${ascii(answer(request))}\n`;
	} catch (error) {
		return `${id} error ${ascii(JSON.stringify({ message: String(error) }))}\n`;
	}
}

function serve(): void {
	const input = $.NSFileHandle.fileHandleWithStandardInput;
	const output = $.NSFileHandle.fileHandleWithStandardOutput;
	let pending = "";
	while (true) {
		const data = input.availableData;
		// The length arrives as text.
		if (Number(data.length) === 0) {
			return;
		}
		pending += $.NSString.alloc.initWithDataEncoding(data, $.NSASCIIStringEncoding).js;
		const lines = pending.split("\n");
		pending = lines.pop() ?? "";
		for (const line of lines.filter((text) => text !== "")) {
			output.writeData($(reply(line)).dataUsingEncoding($.NSASCIIStringEncoding));
		}
	}
}

serve();
