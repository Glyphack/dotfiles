import { describe, expect, it } from 'vitest';
import { drawingKey, subjectOf, subjectsOf } from '../src/reading/drawings';
import {
	addDrawing,
	addHighlight,
	findExactEntry,
	mergeNote,
	newHighlightsFile,
	parseHighlights,
	removeHighlight,
	setArticleNote,
} from '../src/reading/highlights';

const HEAD = '---\nhighlights_of: https://example.com/article\narticle: "[[Title]]"\n---\n';
const EMPTY = newHighlightsFile('highlights_of: https://example.com/article\narticle: "[[Title]]"');
const WORD = { text: 'set', context: 'The committee set a new date for the vote.', note: '' };
const SENTENCE = { text: 'A whole sentence.', context: '', note: 'Mine.' };
const PARAGRAPHS = { text: 'First one.\n\nSecond one.', context: '', note: '' };

/** The example in the plan. */
const PLAN = `${HEAD}
A note about the whole article.

***

> set

Context: The committee set a new date for the vote.

My note, a link or a drawing.

***
`;

describe('parseHighlights', () => {
	it('reads the example of the plan', () => {
		const { note, entries } = parseHighlights(PLAN);
		expect(note).toBe('A note about the whole article.');
		expect(entries).toHaveLength(1);
		expect(entries[0]).toMatchObject({ ...WORD, note: 'My note, a link or a drawing.', line: 9 });
	});

	it('reads what it wrote', () => {
		const file = [WORD, SENTENCE, PARAGRAPHS].reduce((text, entry) => addHighlight(text, entry), EMPTY);
		expect(parseHighlights(file).note).toBe('');
		expect(parseHighlights(file).entries.map(({ text, context, note }) => ({ text, context, note }))).toEqual([
			WORD,
			SENTENCE,
			PARAGRAPHS,
		]);
		expect(file).toBe(`${HEAD}
***

> set

Context: The committee set a new date for the vote.

***

> A whole sentence.

Mine.

***

> First one.
>
> Second one.

***
`);
	});

	it('keeps quotes in a note with the note', () => {
		const file = `${HEAD}\n***\n\n> set\n\nLike she said:\n\n> not a highlight\n\nand more\n\n***\n\n> other\n\n***\n`;
		const { entries } = parseHighlights(file);
		expect(entries.map(({ text }) => text)).toEqual(['set', 'other']);
		expect(entries[0]?.note).toBe('Like she said:\n\n> not a highlight\n\nand more');
	});

	it('keeps quotes in the note about the article with that note', () => {
		const file = `${HEAD}\nThoughts\n\n> a famous line\n\n***\n\n> set\n\n***\n`;
		const { note, entries } = parseHighlights(file);
		expect(note).toBe('Thoughts\n\n> a famous line');
		expect(entries.map(({ text }) => text)).toEqual(['set']);
	});

	it('reads the last entry when its *** is missing', () => {
		const { entries } = parseHighlights(`${HEAD}\n***\n\n> set\n\nmy note`);
		expect(entries).toMatchObject([{ text: 'set', note: 'my note' }]);
	});

	it('reads both entries when the *** between them is missing', () => {
		const { entries } = parseHighlights(
			`${HEAD}\n***\n\n> one\n\nnote\n\n> set\n\nContext: They set it.\n\n***\n`,
		);
		expect(entries).toMatchObject([
			{ text: 'one', note: 'note' },
			{ text: 'set', context: 'They set it.' },
		]);
	});

	it('takes text you typed between the first *** and the first passage as the article note', () => {
		const { note, entries } = parseHighlights(`${HEAD}\n***\n\nTyped here\n\n> set\n\n***\n`);
		expect(note).toBe('Typed here');
		expect(entries).toMatchObject([{ text: 'set' }]);
	});

	it('is not confused by a file without front matter, by Windows line ends or by nothing', () => {
		expect(parseHighlights('')).toMatchObject({ note: '', entries: [] });
		expect(parseHighlights('> set\r\n\r\nnote\r\n\r\n***\r\n').entries).toMatchObject([
			{ text: 'set', note: 'note' },
		]);
	});
});

describe('addHighlight', () => {
	it('adds the same passage once', () => {
		const once = addHighlight(EMPTY, WORD);
		expect(addHighlight(once, WORD)).toBe(once);
		expect(addHighlight(once, { ...WORD, text: ' set\n' })).toBe(once);
		expect(addHighlight(once, { ...WORD, context: '' })).toBe(once);
	});

	it('adds the same word in another sentence', () => {
		const file = addHighlight(addHighlight(EMPTY, WORD), { ...WORD, context: 'A set of rules.' });
		expect(parseHighlights(file).entries).toHaveLength(2);
	});

	it('knows a sentence that starts or ends somewhere else on the Kobo', () => {
		const long = '"Set?" they said, and left. ';
		const file = addHighlight(EMPTY, { ...WORD, context: long });
		expect(addHighlight(file, { ...WORD, context: 'they said, and left' })).toBe(file);
		expect(addHighlight(file, { ...WORD, context: `He asked: “Set?” they said, and left…` })).toBe(file);
		const other = { ...WORD, context: 'They said' };
		expect(parseHighlights(addHighlight(file, other, [], findExactEntry)).entries).toHaveLength(2);
	});

	it('knows a Persian word with or without its half spaces, and keeps them', () => {
		const half = { text: 'مصاحبه\u200cای', context: 'در مصاحبه\u200cای گفت.', note: '' };
		const file = addHighlight(EMPTY, half);
		expect(file).toContain('> مصاحبه\u200cای\n\nContext: در مصاحبه\u200cای گفت.');
		expect(addHighlight(file, { ...half, text: 'مصاحبهای', context: 'در مصاحبهای گفت.' })).toBe(file);
	});

	it('keeps everything typed by hand, byte for byte', () => {
		const typed = `${HEAD}\n\n  My  thoughts\t\n\n> quoted\n***\n> set\nright under it  \n\n- a\n   - b\n\n\n***\nloose text\n\n\n> A whole sentence.\n\n\n\n![[drawing.excalidraw]]\n\n#tag   \n`;
		const added = addHighlight(typed, PARAGRAPHS);
		expect(added.startsWith(typed)).toBe(true);
		const changed = addHighlight(added, { ...PARAGRAPHS, note: 'New.' });
		expect(changed.startsWith(typed)).toBe(true);
		expect(changed.replace('\n\nNew.', '')).toBe(added);
		expect(removeHighlight(added, PARAGRAPHS).startsWith(typed)).toBe(true);
	});

	it('changes only the note of the entry it is about', () => {
		const file = [WORD, SENTENCE, PARAGRAPHS].reduce((text, entry) => addHighlight(text, entry), EMPTY);
		const changed = addHighlight(file, { ...SENTENCE, note: 'Better.' }, ['Mine.']);
		expect(changed).toBe(file.replace('Mine.', 'Better.'));
		expect(addHighlight(changed, { ...SENTENCE, note: '' }, ['Better.'])).toBe(
			file.replace('\n\nMine.', ''),
		);
	});

	it('does not let a *** in a note end the entry', () => {
		const file = addHighlight(EMPTY, { ...SENTENCE, note: 'a\n***\nb' });
		expect(parseHighlights(file).entries).toMatchObject([{ note: 'a\n* * *\nb' }]);
		expect(addHighlight(file, { ...SENTENCE, note: 'a\n***\nb' })).toBe(file);
	});
});

describe('removeHighlight', () => {
	it('removes only that entry', () => {
		const file = addHighlight(addHighlight(EMPTY, WORD), PARAGRAPHS);
		expect(removeHighlight(file, WORD)).toBe(addHighlight(EMPTY, PARAGRAPHS));
		expect(removeHighlight(file, SENTENCE)).toBe(file);
	});

	it('does not take another place with the same word when it is gone already', () => {
		const file = addHighlight(EMPTY, { ...WORD, note: '' });
		expect(removeHighlight(file, { ...WORD, context: '' })).toBe(file);
		expect(removeHighlight(file, { ...WORD, context: 'A set of rules.' })).toBe(file);
	});

	it('keeps an entry with a note the sender does not know', () => {
		const file = addHighlight(EMPTY, SENTENCE);
		expect(removeHighlight(file, SENTENCE)).toBe(file);
		expect(removeHighlight(file, SENTENCE, ['Old.'])).toBe(file);
		expect(removeHighlight(file, SENTENCE, ['Mine.'])).toBe(EMPTY);
	});
});

describe('setArticleNote', () => {
	it('puts the note at the top, once', () => {
		const file = addHighlight(EMPTY, WORD);
		const noted = setArticleNote(file, 'About it all.');
		expect(noted).toBe(file.replace('---\n\n***', '---\n\nAbout it all.\n\n***'));
		expect(setArticleNote(noted, 'About it all.')).toBe(noted);
		expect(parseHighlights(noted)).toMatchObject({ note: 'About it all.', entries: [WORD] });
	});

	it('adds the *** when the first passage comes right after the front matter', () => {
		const noted = setArticleNote(`${HEAD}\n> set\n\n***\n`, 'All.');
		expect(parseHighlights(noted)).toMatchObject({ note: 'All.', entries: [{ text: 'set' }] });
	});

	it('keeps both notes when the old one was not known', () => {
		expect(parseHighlights(setArticleNote(PLAN, 'From the Kobo.', ['x'])).note).toBe(
			'A note about the whole article.\n\nFrom the Kobo.',
		);
	});
});

describe('mergeNote', () => {
	it.each([
		['replaces the note the sender knew', 'old', 'new', ['old'], 'new'],
		['fills an empty note', '', 'new', undefined, 'new'],
		['takes a longer version', 'one', 'one two', undefined, 'one two'],
		['keeps a longer version', 'one two', 'one', undefined, 'one two'],
		['replaces any note the sender knew', 'old', 'new', ['', 'old', 'older'], 'new'],
		['keeps both otherwise', 'mine', 'theirs', ['other'], 'mine\n\ntheirs'],
		['removes a note the sender knew', 'old', '', ['old'], ''],
		['does not remove a note the sender did not know', 'mine', '', ['old'], 'mine'],
	])('%s', (_, current, next, known, expected) => {
		expect(mergeNote(current, next, known)).toBe(expected);
		expect(mergeNote(expected, next, known)).toBe(expected);
	});
});

describe('a drawing', () => {
	it('is at the top, once, and not in the note about the article', () => {
		const file = addDrawing(PLAN, 'Title.excalidraw');
		expect(file).toBe(PLAN.replace('---\n\nA note', '---\n\n![[Title.excalidraw]]\n\nA note'));
		expect(addDrawing(file, 'Title.excalidraw')).toBe(file);
		expect(parseHighlights(file).note).toBe(parseHighlights(PLAN).note);
		expect(parseHighlights(file).entries.map(({ text }) => text)).toEqual(
			parseHighlights(PLAN).entries.map(({ text }) => text),
		);
	});

	it('stays when the first highlight and a note come after it', () => {
		const drawn = addDrawing(addDrawing(EMPTY, 'A.excalidraw'), 'B (book-1).excalidraw');
		expect(parseHighlights(drawn)).toMatchObject({ note: '', entries: [] });
		const file = setArticleNote(addHighlight(drawn, WORD), 'About it.');
		expect(file).toContain('![[A.excalidraw]]\n\n![[B (book-1).excalidraw]]\n\nAbout it.\n\n***\n\n> set');
		expect(parseHighlights(file)).toMatchObject({ note: 'About it.', entries: [{ text: 'set' }] });
		expect(setArticleNote(file, '', ['About it.'])).toContain('![[A.excalidraw]]');
	});

	it('keeps the size you gave it', () => {
		const file = addDrawing(EMPTY, 'A.excalidraw').replace(']]\n\n***', '|400]]\n\n***');
		expect(file).toContain('![[A.excalidraw|400]]');
		expect(addDrawing(file, 'A.excalidraw')).toBe(file);
	});

	it('is found by the title that kobo-draw writes', () => {
		expect(drawingKey('[[What Why a set matters]]')).toBe(drawingKey('What? Why a "set" matters'));
		expect(drawingKey('[[Dune Messiah]]')).toBe(drawingKey('Dune: Messiah'));
	});

	it('with a link is on the article with that link, whatever its title', () => {
		const url = 'https://example.com/news/?id=7';
		const drawing = subjectOf('https://example.com/news/?id=7&utm_source=mail', '[[The News]]');
		expect(subjectsOf(url, 'Another title')).toContain(drawing);
		expect(subjectsOf('https://example.com/other', 'The News')).not.toContain(drawing);
	});

	it('without a link is on what has its title', () => {
		for (const link of [undefined, null, '', 'not a link', 'isbn:123', 7, ['https://example.com/other']]) {
			const drawing = subjectOf(link, '[[The News]]');
			expect(subjectsOf('https://example.com/news', 'The "News"')).toContain(drawing);
			expect(subjectsOf('https://example.com/news', 'Other')).not.toContain(drawing);
		}
		expect(subjectOf(undefined, undefined)).toBeNull();
	});

	it('is on the right one of two articles with the same title', () => {
		const urls = ['https://example.com/monday', 'https://example.com/tuesday'];
		const drawings = urls.map((url) => subjectOf(url, '[[The News]]'));
		// The one of the link comes before one that only has the title.
		expect(urls.map((url) => subjectsOf(url, 'The News')[0])).toEqual(drawings);
		expect(subjectsOf(urls[0]!, 'The News')).not.toContain(drawings[1]);
		expect(subjectsOf(urls[1]!, 'The News')).not.toContain(drawings[0]);
	});
});
