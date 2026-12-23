import { describe, expect, it } from 'vitest';
import { cleanHtml, withPlainCode } from '../src/reading/html';

function clean(html: string): string {
	const root = document.createElement('div');
	root.append(...new DOMParser().parseFromString(html, 'text/html').body.childNodes);
	return cleanHtml(root);
}

describe('cleanHtml', () => {
	it.each([
		['the text and its structure', '<h1 data-heading="A" class="x">A</h1><p style="color:red">b <em>c</em></p>', '<h1>A</h1><p>b <em>c</em></p>'],
		['links to the web', '<p><a class="external-link" target="_blank" href="https://a.com/">a</a></p>', '<p><a href="https://a.com/">a</a></p>'],
		['a footnote and its note', '<p>a<sup id="r1"><a href="#n1" class="footnote-link">1</a></sup></p><ol><li id="n1">b<a class="footnote-backref" href="#r1">x</a></li></ol>', '<p>a<sup id="r1"><a href="#n1">1</a></sup></p><ol><li id="n1">b</li></ol>'],
		['pictures of the web', '<p><img src="https://a.com/i.png" alt="i" width="3" referrerpolicy="x"></p>', '<p><img src="https://a.com/i.png" alt="i" width="3"></p>'],
		['a hard space, as XML knows it', '<p>a&nbsp;b &amp;nbsp; &lt;</p>', '<p>a&#160;b &amp;nbsp; &lt;</p>'],
		['the direction of the text', '<p dir="rtl">a</p>', '<p dir="rtl">a</p>'],
	])('keeps %s', (_, html, expected) => {
		expect(clean(html)).toBe(expected);
	});

	it.each([
		['links inside the vault, not their text', '<p><a class="internal-link" href="Note">a</a> <a class="tag" href="#b">#b</a> <a href="Note.md">c</a> <a href="javascript:x">d</a></p>', '<p>a #b c d</p>'],
		['the button and colors of code', '<pre class="language-js"><code><span class="token">a</span></code><button class="copy-code-button"><svg></svg></button></pre>', '<pre><code><span>a</span></code></pre>'],
		['files of the vault', '<p>a<img src="app://1/home/me/i.png"><span class="internal-embed">x</span></p>', '<p>a</p>'],
		['a formula for its source', '<p><span class="math"><mjx-container><mjx-math data-latex="a^2 &lt; b"><mjx-c>𝑎</mjx-c></mjx-math></mjx-container></span></p>', '<p><span>a^2 &lt; b</span></p>'],
	])('takes out %s', (_, html, expected) => {
		expect(clean(html)).toBe(expected);
	});

	it('gives nothing for a note without text', () => {
		expect(clean('<p> </p>')).toBe('');
	});
});

describe('withPlainCode', () => {
	it('takes away the language and nothing else', () => {
		expect(withPlainCode('```dataviewjs\nx\n```\n> - ~~~ js run\n> x\n> ~~~\n```a``` b\ntext ```js')).toBe(
			'```\nx\n```\n> - ~~~\n> x\n> ~~~\n```a``` b\ntext ```js',
		);
	});
});
