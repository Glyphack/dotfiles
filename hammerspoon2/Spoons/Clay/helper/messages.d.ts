export interface DefineLanguage {
	/** Two letter language code, such as "nl". */
	code: string;
	/** Display name, such as "Dutch". */
	name: string;
	/** JavaScript regex matched against Dictionary.app dictionary names. Every match is searched. define.dictionaryNames() lists the names. */
	dictionary?: string;
	/** The same, for a thesaurus in Oxford markup. */
	thesaurus?: string;
	/** "oxford" for dictionaries in Oxford markup. Any other value shows each dictionary in its own Dictionary.app style. */
	layout?: string;
	/** true adds the Google Translate translation of the word into this language, or into define.translateBack when the word is already in it. */
	translate?: boolean;
}

/** What every request to the helper carries. */
export interface RequestSettings {
	/** The language codes to check the spelling in. */
	codes: string[];
	languages: DefineLanguage[];
	maxGuesses: number;
	maxCompletions: number;
	maxSuggestions: number;
}

/**
 * id comes back with the answer, and seq comes back to the page with the
 * suggestions. "warm" makes the requests after it fast.
 */
export type HelperQuestion =
	| { id: number; type: "suggest"; text: string; seq?: number }
	| { id: number; type: "lookup"; word: string }
	| { id: number; type: "warm" };

export type HelperRequest = HelperQuestion & RequestSettings;
