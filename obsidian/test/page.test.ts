import { describe, expect, it } from 'vitest';
import template from '../clipper/read-later-clipper.json';
import alreadyRead from '../clipper/already-read-clipper.json';
import readNow from '../clipper/read-now-clipper.json';
import { fileNameOf, noteOf, readPage } from '../src/reading/page';

const TEXT = 'Every reader leaves something behind in the margin. '.repeat(20);

function html(head: string, body = `<article><h1>A title</h1><p>${TEXT}</p></article>`): string {
	return `<!doctype html><html><head><title>A title</title>${head}</head><body>${body}</body></html>`;
}

describe('noteOf', () => {
	const page = readPage(
		html(`
			<meta name="author" content="Ann Lee, Bo Ray">
			<meta property="og:site_name" content="The &quot;Site&quot;">
			<meta property="og:image" content="https://a.com/i.png">
			<meta property="article:published_time" content="2024-05-06T12:00:00Z">`),
		'https://www.blog.a.com/x?utm_source=b',
	)!;

	it('knows every property of the template, in its order', () => {
		const properties = noteOf(page).split('\n---\n')[0]!.split('\n').slice(1);
		const names = properties.filter((line) => !line.startsWith(' ')).map((line) => line.split(':')[0]);
		expect(names).toEqual(template.properties.map(({ name }) => name));
	});

	it('writes only text and links to the web', () => {
		const content = '[a](obsidian://new?file=x)\n\n```dataviewjs\nx\n```';
		expect(noteOf({ ...page, content })).not.toMatch(/\]\(obsidian|dataviewjs/);
	});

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

	it('is the same for the three templates, which differ only in the folder', () => {
		for (const other of [readNow, alreadyRead]) {
			expect(other.properties).toEqual(template.properties);
		}
		expect([template.path, readNow.path, alreadyRead.path]).toEqual([
			'Reading/Later',
			'Reading/Inbox',
			'Reading/Archive',
		]);
	});
});

describe('readPage', () => {
	it('keeps the pictures of a site with a name that ends like x.com', () => {
		const address = 'https://slatestarcodex.com/2014/a/';
		const pictures = `<p>${TEXT}</p>
			<p><img src="https://slatestarcodex.com/one.png" alt="One"></p><p>${TEXT}</p>
			<p><img src="/two.png" alt="Two"></p><p>${TEXT}</p>
			<p><img src="three.png" srcset="/3.png 300w, /6.png 600w" alt="Three"></p><p>${TEXT}</p>
			<p><img src="data:image/gif;base64,R0lGODlhAQABAAAAACw=" data-src="https://slatestarcodex.com/four.png" alt="Four"></p><p>${TEXT}</p>
			<p><img src="https://a.com/five.png" alt="Five"> and <a href="/about">a link</a></p>`;
		const content = readPage(html('', `<article>${pictures}</article>`), address)!.content;
		expect(content).not.toContain('c--om');
		expect(content).toContain('[a link](https://slatestarcodex.com/about)');
		expect(content.match(/!\[[^)]*\)/g)).toEqual([
			'![One](https://slatestarcodex.com/one.png)',
			'![Two](https://slatestarcodex.com/two.png)',
			expect.stringMatching(/^!\[Three\]\(https:\/\/slatestarcodex\.com\/(2014\/a\/three|3|6)\.png\)$/),
			'![Four](https://slatestarcodex.com/four.png)',
			'![Five](https://a.com/five.png)',
		]);
	});

	describe('with the picture of the image property', () => {
		const read = (body: string, image = 'https://a.com/i/bread.jpg') =>
			readPage(
				html(`<meta property="og:image" content="${image}">`, `<article>${body}</article>`),
				'https://a.com/bread',
			)!;
		const picturesIn = (content: string) => content.match(/!\[[^)]*\)/g) ?? [];
		const bread = '<p><img src="i/bread.jpg" alt="Bread"></p>';

		it('keeps it at its place in the text', () => {
			const page = read(`<p>Before. ${TEXT}</p>${bread}<p>After. ${TEXT}</p>`);
			expect(page.image).toBe('https://a.com/i/bread.jpg');
			expect(page.content).toMatch(/^Before\.[^!]*\n\n!\[Bread\]\(https:\/\/a\.com\/i\/bread\.jpg\)\n\nAfter\./);
		});

		it('still finds the largest size for the property', () => {
			const sizes = '<img src="i/bread.jpg" srcset="/s.jpg 300w, /l.jpg 2000w" alt="Bread">';
			const page = read(`<p>${TEXT}</p><p>${sizes}</p><p>${TEXT}</p>`);
			expect(page.image).toBe('https://a.com/l.jpg');
			expect(picturesIn(page.content)).toHaveLength(1);
		});

		it('has it once when the page has it twice', () => {
			const page = read(`${bread}<p>${TEXT}</p>${bread}<p>${TEXT}</p>`);
			expect(picturesIn(page.content)).toHaveLength(1);
		});

		it('does not add one that is not in the text', () => {
			const page = read(`<p>${TEXT}</p>`, 'https://a.com/card.png');
			expect(page.image).toBe('https://a.com/card.png');
			expect(picturesIn(page.content)).toEqual([]);
		});
	});

	it('gives nothing for a page without its text', () => {
		expect(readPage(html('', '<p>Turn on JavaScript.</p>'), 'https://a.com/x')).toBeNull();
	});

	it('takes the real address of a page behind a redirect', () => {
		const canonical = (url: string) => html(`<link rel="canonical" href="${url}">`);
		const address = 'https://click.mail.com/abc';
		expect(readPage(canonical('https://a.com/x?utm_source=b'), address)?.url).toBe('https://a.com/x');
		expect(readPage(canonical('https://a.com/'), address)?.url).toBe(address);
		expect(readPage(canonical('javascript:alert(1)'), address)?.url).toBe(address);
		expect(readPage(canonical('https://a.com/other'), 'https://www.a.com/x')?.url).toBe('https://www.a.com/x');
	});

	it('runs nothing of the page', () => {
		const attack = '<img src=x onerror="window.hacked = true"><script>window.hacked = true</script>';
		readPage(html(attack, `${attack}<article><p>${TEXT}</p>${attack}</article>`), 'https://a.com/x');
		expect('hacked' in window).toBe(false);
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
