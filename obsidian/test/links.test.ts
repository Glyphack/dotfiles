import { describe, expect, it } from 'vitest';
import {
	BY_HAND,
	FOR_MAC,
	addLink,
	addWord,
	cleanUrl,
	domainOf,
	isYouTube,
	markLink,
	openLinks,
	removeLink,
	urlsIn,
} from '../src/reading/links';

describe('cleanUrl', () => {
	it.each([
		['https://a.com/x?utm_source=b&utm_medium=c', 'https://a.com/x'],
		['https://a.com/x?id=5&fbclid=abc&page=2', 'https://a.com/x?id=5&page=2'],
		['https://a.com/x?gclid=1#part', 'https://a.com/x#part'],
		['https://a.com/x?UTM_Source=b', 'https://a.com/x'],
		['https://a.com/x?__readwiseLocation=', 'https://a.com/x'],
		['https://a.com/x?id=5&__readwiseLocation=later#part', 'https://a.com/x?id=5#part'],
		['https://a.com/x#:~:text=some%20words', 'https://a.com/x'],
		['https://a.com/x#part:~:text=words', 'https://a.com/x#part'],
		['https://youtu.be/abc?si=xyz&t=10', 'https://youtu.be/abc?t=10'],
	])('%s', (address, clean) => {
		expect(cleanUrl(address)).toBe(clean);
		expect(cleanUrl(clean)).toBe(clean);
	});

	it.each([
		'https://a.com/x?q=a%20b&ref=home',
		'https://A.com',
		'https://a.com/x?si=1',
		'https://a.com/x#fbclid=1?utm_source=x',
		'not a url?utm_source=x',
	])('leaves %s as it is', (address) => {
		expect(cleanUrl(address)).toBe(address);
	});
});

it('knows domains and videos', () => {
	expect(domainOf('https://www.blog.example.com/x')).toBe('blog.example.com');
	expect(domainOf('https://news.example.com')).toBe('news.example.com');
	expect(isYouTube('https://m.youtube.com/watch?v=1')).toBe(true);
	expect(isYouTube('https://youtu.be/1')).toBe(true);
	expect(isYouTube('https://notyoutube.com/watch?v=1')).toBe(false);
});

describe('Links.md', () => {
	it.each([
		['- [ ] https://a.com/x', 'https://a.com/x'],
		['A title https://a.com/x', 'https://a.com/x'],
		['[A title](https://a.com/x_(y))', 'https://a.com/x_(y)'],
		['(see https://a.com/x).', 'https://a.com/x'],
		['<https://a.com/x>', 'https://a.com/x'],
	])('finds the link in %s', (line, url) => {
		expect(urlsIn(line)).toEqual([url]);
	});

	it('takes only web addresses', () => {
		expect(urlsIn('javascript:alert(1) file:///etc/passwd obsidian://x http://')).toEqual([]);
	});

	it('adds a clean link once', () => {
		const list = addLink('Mine', 'https://a.com/x?utm_source=b');
		expect(list).toBe('Mine\n- [ ] https://a.com/x\n');
		expect(addLink(list, 'https://a.com/x?fbclid=1')).toBe(list);
	});

	it('leaves alone what is done or failed', () => {
		const list = `# Links\n- [ ] https://a.com\n- [x] https://b.com\n- [ ] https://c.com ${BY_HAND}\nT https://d.com ${FOR_MAC}\n`;
		expect(openLinks(list, false)).toEqual(['https://a.com']);
		expect(openLinks(list, true)).toEqual(['https://a.com', 'https://d.com']);
	});

	it('removes and marks only its own line', () => {
		const list = '# Links\r\n- [ ] https://a.com\nTitle https://b.com\n\nmy text';
		expect(removeLink(list, 'https://a.com')).toBe('# Links\r\nTitle https://b.com\n\nmy text');
		const marked = markLink(list, 'https://b.com', FOR_MAC);
		expect(marked).toBe(list.replace('b.com', `b.com ${FOR_MAC}`));
		expect(markLink(marked, 'https://b.com', BY_HAND)).toBe(list.replace('b.com', `b.com ${BY_HAND}`));
		expect(removeLink(list, 'https://gone.com')).toBe(list);
	});

	it('does not lose the other link on a line', () => {
		const list = 'https://a.com and https://b.com\n';
		expect(openLinks(removeLink(list, 'https://a.com'), true)).toEqual(['https://b.com']);
		const marked = markLink(list, 'https://a.com', BY_HAND);
		expect(openLinks(marked, true)).toEqual(['https://b.com']);
		expect(marked).toContain(`- [ ] https://a.com ${BY_HAND}`);
	});
});

it('saves a word once, whatever its case', () => {
	const list = addWord('margin\n', ' Vote, ');
	expect(list).toBe('margin\nVote\n');
	expect(addWord(list, 'vote')).toBe(list);
	expect(addWord(list, 'MARGIN.')).toBe(list);
	expect(addWord('margin', 'co-op')).toBe('margin\nco-op\n');
	expect(addWord(list, '...')).toBe(list);
});
