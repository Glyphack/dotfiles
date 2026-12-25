import { describe, expect, it } from 'vitest';
import { fileNameOf, noteOf, readPage } from '../src/reading/links';

const TEXT = 'Every reader leaves something behind in the margin. '.repeat(20);

function html(head: string, body = `<article><h1>A title</h1><p>${TEXT}</p></article>`): string {
	return `<!doctype html><html><head><title>A title</title>${head}</head><body>${body}</body></html>`;
}

describe('noteOf', async () => {
	const page = (await readPage(
		html(`
			<meta name="author" content="Ann Lee, Bo Ray">
			<meta property="og:site_name" content="The &quot;Site&quot;">
			<meta property="og:image" content="https://a.com/i.png">
			<meta property="article:published_time" content="2024-05-06T12:00:00Z">`),
		'https://www.blog.a.com/x?utm_source=b',
	))!;

	it('writes them like Web Clipper', () => {
		expect(noteOf(page).replace(/created: .*/, 'created: DAY')).toBe(`---
created: DAY
title: "A title"
source: "https://www.blog.a.com/x"
author:
  - "[[Ann Lee]]"
  - "[[Bo Ray]]"
published: 2024-05-06
site: "The \\"Site\\""
domain: "blog.a.com"
image: "https://a.com/i.png"
tags:
---
${TEXT.trim()}
`);
	});

	it('leaves out a date that is not one', () => {
		const published = 'soon\nsource: https://b.com';
		expect(noteOf({ ...page, published })).toContain('\npublished:\nsite:');
	});
});

describe('readPage', () => {
	describe('with the picture of the image property', () => {
		const image = 'https://a.com/i/bread.jpg';
		const bread = '<p><img src="i/bread.jpg" alt="Bread"></p>';

		it('keeps it at its place in the text', async () => {
			const page = (await readPage(
				html(
					`<meta property="og:image" content="${image}">`,
					`<article><p>Before. ${TEXT}</p>${bread}<p>After. ${TEXT}</p></article>`,
				),
				'https://a.com/bread',
			))!;
			expect(page.image).toBe(image);
			expect(page.content).toMatch(/^Before\.[^!]*\n\n!\[Bread\]\(https:\/\/a\.com\/i\/bread\.jpg\)\n\nAfter\./);
		});
	});

	it('gives nothing for a page without its text', async () => {
		expect(await readPage(html('', '<p>Turn on JavaScript.</p>'), 'https://a.com/x')).toBeNull();
	});

	it('takes the real address of a page behind a redirect', async () => {
		const canonical = (url: string) => html(`<link rel="canonical" href="${url}">`);
		const address = 'https://click.mail.com/abc';
		expect((await readPage(canonical('https://a.com/x?utm_source=b'), address))?.url).toBe('https://a.com/x');
		expect((await readPage(canonical('https://a.com/'), address))?.url).toBe(address);
		expect((await readPage(canonical('javascript:alert(1)'), address))?.url).toBe(address);
		expect((await readPage(canonical('https://a.com/other'), 'https://www.a.com/x'))?.url).toBe('https://www.a.com/x');
	});
});

it.each([
	['What is C#? A/B: "it"', 'What is C A B it'.replace('A B', 'AB')],
	['...', 'Untitled'],
	['x'.repeat(300), 'x'.repeat(200)],
])('makes a file name of %s', (title, name) => {
	expect(fileNameOf(title)).toBe(name);
});

it('gives a file name that fits on the disk, also with letters of more than one byte', () => {
	const name = fileNameOf('سلام '.repeat(60));
	expect(new TextEncoder().encode(`${name}-highlights.md`).length).toBeLessThanOrEqual(255);
	expect(name.startsWith('سلام سلام')).toBe(true);
});
