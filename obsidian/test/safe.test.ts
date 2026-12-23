import { describe, expect, it } from 'vitest';
import { note, pageText, plain, safeMessage } from '../src/reading/safe';

describe('pageText', () => {
	it('keeps only links to the web', () => {
		const text = [
			'[a](obsidian://new?file=x&overwrite=true)',
			'[b](\n  <file:///etc/passwd>)',
			'[c](JavaScript:alert(1))',
			'[d]: shortcuts://run',
			'[e](https://a.com/x) [f](#note) [g](mailto:a@a.com) ![h](data:image/png;base64,AA)',
		].join('\n');
		const safe = pageText(text);
		expect(safe).not.toMatch(/\]\(\s*<?(?:obsidian|file|javascript):/i);
		expect(safe).toContain('\\[d]: shortcuts');
		expect(safe).toContain(text.split('\n').pop());
		expect(pageText(safe)).toBe(safe);
	});

	it('leaves no code that another plugin runs', () => {
		const text = '```dataviewjs\nx\n```\n\n> ~~~js-engine\n> x\n> ~~~\n\n`$= app` <%* app %>\n\n```python\nx = 1\n```';
		const safe = pageText(text);
		expect(safe).not.toMatch(/dataviewjs|js-engine|`\$=|<%/);
		expect(safe).toContain('```python\nx = 1\n```');
		expect(pageText(safe)).toBe(safe);
	});
});

describe('the text of the Kobo', () => {
	it('has no HTML, also twice in a row', () => {
		expect(note('<b>a</b><<i>')).toBe('\\<b>a\\</b><\\<i>');
		expect(note(note('<b>a</b>'))).toBe(note('<b>a</b>'));
	});

	it('has no control characters', () => {
		expect(plain('a\u0000b\u001bc\u0085d\u2028e\tf\r\ng')).toBe('a b c d e\tf\ng');
	});

	it('is safe in every part of a message, and the rest of it stays', () => {
		const text = '<iframe src=x>';
		const message = { id: 1, kind: 'highlight', article: 'https://a.com/', at: 'x', body: { text: 'a', note: text, was: text, value: 0.5 } };
		expect(safeMessage(message)).toEqual({ ...message, body: { text: 'a', note: `\\${text}`, was: `\\${text}`, value: 0.5 } });
		expect(safeMessage({ ...message, kind: 'article_note', body: { text: '> a' } }).body.text).toBe('\\> a');
	});
});
