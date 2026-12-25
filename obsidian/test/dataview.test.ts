import { expect, it } from 'vitest';
import { withoutDataview } from '../src/reading/links';

it.each([
	['```dataview\nLIST\n```', '```\nLIST\n```'],
	['> - ~~~~ DataviewJS\n> - x\n> - ~~~~', '> - ~~~~ \n> - x\n> - ~~~~'],
	['[^1]: ```dataviewjs {a}\nx\n```', '[^1]: ``` {a}\nx\n```'],
])('takes the name of Dataview off %s', (text, clean) => {
	expect(withoutDataview(text)).toBe(clean);
});

it.each([
	'```python\nx = "dataview"\n```',
	'```dataview-notes\n```',
	'```\ndataview\n```',
	'About ```dataview``` and `$= app` and [a](obsidian://new)',
])('leaves %s', (text) => {
	expect(withoutDataview(text)).toBe(text);
});
