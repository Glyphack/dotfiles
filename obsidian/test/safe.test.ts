import { describe, expect, it } from 'vitest';
import { pageText } from '../src/reading/safe';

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
