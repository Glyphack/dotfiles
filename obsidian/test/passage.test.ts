import { beforeEach, describe, expect, it } from 'vitest';
import { PageText, findPassage, markOf, paint, sentenceAround } from '../src/reading/passage';

function show(...blocks: string[]): HTMLElement[] {
	const html = blocks.map((block) => `<div>${block}</div>`).join('');
	document.body.replaceChildren(...new DOMParser().parseFromString(html, 'text/html').body.children);
	return Array.from(document.body.children) as HTMLElement[];
}

function select(from: Node, start: number, to: Node, end: number): Range {
	const range = document.createRange();
	range.setStart(from, start);
	range.setEnd(to, end);
	return range;
}

const colored = () =>
	Array.from(document.querySelectorAll('mark'), (mark) => mark.textContent).join('|');
const noIcon = () => undefined;

beforeEach(() => {
	document.body.innerHTML = '';
});

describe('PageText', () => {
	it('reads blocks apart and spaces as one', () => {
		const blocks = show('<p>One\n  <b>two</b>&nbsp;three</p>', '<ul><li>four</li><li>five<br>six</li></ul>');
		expect(new PageText(blocks).text).toBe('One two three four five six');
	});

	it('leaves out what is not the article', () => {
		const blocks = show('<h2><span class="collapse-indicator">x</span>Title</h2>', '<p>so\u00adft</p>');
		expect(new PageText(blocks).text).toBe('Title soft');
	});

	it('gives the passage and its sentence for a selection', () => {
		const blocks = show('<p>It rained. They <a>set a new</a> date. Then it stopped.</p>');
		const link = blocks[0]!.querySelector('a')!.firstChild!;
		const page = new PageText(blocks);
		const span = page.spanOf(select(link, 0, link, 4))!;
		expect(page.passage(span)).toBe('set');
		expect(page.context(span)).toBe('They set a new date.');
	});

	it('keeps paragraphs apart and gives them no context', () => {
		const blocks = show('<p>First one.</p>', '<p>Second <i>one</i>.</p>', '<p>Third.</p>');
		const page = new PageText(blocks);
		const span = page.spanOf(
			select(blocks[0]!.querySelector('p')!.firstChild!, 6, blocks[1]!.querySelector('p')!, 3),
		)!;
		expect(page.passage(span)).toBe('one.\n\nSecond one.');
		expect(page.context(span)).toBe('');
	});

	it('keeps the half spaces of Persian in the passage and its sentence', () => {
		const blocks = show('<p>\u200cاول. در مصاحبه\u200cای <b>می\u200cگوید</b> که نه. آخر.</p>');
		const page = new PageText(blocks);
		expect(page.text).toBe('اول. در مصاحبهای میگوید که نه. آخر.');
		const word = blocks[0]!.querySelector('b')!.firstChild!;
		const span = page.spanOf(select(word, 0, word, 7))!;
		expect(page.passage(span)).toBe('می\u200cگوید');
		expect(page.context(span)).toBe('در مصاحبه\u200cای می\u200cگوید که نه.');
	});

	it('gives nothing for a selection outside the text', () => {
		const blocks = show('<p>Text</p>');
		const other = document.body.appendChild(document.createElement('p'));
		other.textContent = 'Elsewhere';
		expect(new PageText(blocks).spanOf(select(other.firstChild!, 0, other.firstChild!, 4))).toBeNull();
	});
});

describe('sentenceAround', () => {
	const text = 'It rained. They set a date! Was it late?';
	it.each([
		['set', 'They set a date!'],
		['They set a date', ''],
		['They set a date!', ''],
		['rained. They', ''],
		['late', 'Was it late?'],
	])('%s', (passage, sentence) => {
		const start = text.indexOf(passage);
		expect(sentenceAround(text, { start, end: start + passage.length })).toBe(sentence);
	});

	it('works without Intl.Segmenter', () => {
		const { Segmenter } = Intl;
		Object.assign(Intl, { Segmenter: undefined });
		try {
			expect(sentenceAround(text, { start: 16, end: 19 })).toBe('They set a date!');
		} finally {
			Object.assign(Intl, { Segmenter });
		}
	});
});

describe('findPassage', () => {
	const sentences = Array.from({ length: 10 }, (_, i) => `Person ${i} will set table ${i}.`);
	const text = `The sunset and the reset. ${sentences.join(' ')}`;

	it('finds each of ten times a word by its sentence', () => {
		for (const sentence of sentences) {
			const at = findPassage(text, 'set', sentence)!.start;
			expect(at).toBe(text.indexOf(sentence) + sentence.indexOf('set'));
		}
	});

	it('takes whole words only', () => {
		expect(findPassage(text, 'set', '')!.start).toBe(text.indexOf(' set ') + 1);
		expect(findPassage('The sunset.', 'set', '')).toBeNull();
	});

	it('finds a part of a word with its sentence, for languages without spaces', () => {
		expect(findPassage('会议决定改期。会议结束。', '决定', '会议决定改期。')).toEqual({ start: 2, end: 4 });
	});

	it('does not guess when the sentence is nowhere', () => {
		expect(findPassage(text, 'set', 'A completely different set of words here.')).toBeNull();
	});

	it('still finds the place when the sentence is cut in another way', () => {
		const at = findPassage(text, 'set', 'Before. Person 4 will set table 4.')!.start;
		expect(at).toBe(text.indexOf('Person 4') + 'Person 4 will '.length);
	});

	it('finds Persian with or without its half spaces', () => {
		const [block] = show('<p>در مصاحبه\u200cای گفت.</p>');
		const page = new PageText([block!]).text;
		const at = findPassage(page, 'مصاحبه\u200cای', '');
		expect(at).not.toBeNull();
		expect(findPassage(page, 'مصاحبهای', '')).toEqual(at);
	});

	it('ignores line breaks and paragraphs', () => {
		expect(findPassage('a First one. Second one. b', 'First\none.\n\nSecond one.', '')).toEqual({
			start: 2,
			end: 24,
		});
	});
});

describe('paint', () => {
	it('colors across links, bold text and paragraphs', () => {
		const blocks = show('<p>One <a>two <b>three</b></a> four.</p>', '<p>Five six.</p>');
		paint(blocks, [{ text: 'two three four.\n\nFive', context: '', note: '' }], noIcon);
		expect(colored()).toBe('two |three| four.|Five');
		expect(document.querySelectorAll('.dots-highlight-icon')).toHaveLength(1);
		expect(document.querySelector('.dots-highlight-icon')?.previousSibling?.textContent).toBe('Five');
	});

	it('colors a word inside a colored sentence', () => {
		const blocks = show('<p>They set a date.</p>');
		const highlights = [
			{ text: 'They set a date.', context: '', note: '' },
			{ text: 'set', context: 'They set a date.', note: 'verb' },
		];
		paint(blocks, highlights, noIcon);
		expect(colored()).toBe('They |set| a date.');
		expect(markOf(blocks, 0)?.textContent).toBe('They ');
		expect(markOf(blocks, 1)?.textContent).toBe('set');
		expect(document.querySelectorAll('.dots-highlight-icon')).toHaveLength(2);
	});

	it('leaves the page as it was when a highlight is gone', () => {
		const html = '<p>One <a href="#">two <b>three</b></a> four.</p>';
		const blocks = show(html);
		for (let i = 0; i < 2; i++) {
			paint(blocks, [{ text: 'two three four', context: '', note: '' }], noIcon);
		}
		expect(colored()).toBe('two |three| four');
		paint(blocks, [], noIcon);
		expect(blocks[0]!.innerHTML).toBe(html);
		expect(blocks[0]!.querySelector('p')!.childNodes).toHaveLength(3);
	});
});
