/**
 * Real pages through the same steps as a link in Links.md. Without the pages
 * (npm run test:pages gets them) there is nothing to test here.
 */
import fs from 'node:fs';
import { describe, expect, it } from 'vitest';
import template from '../clipper/read-later-clipper.json';
import { cleanUrl, domainOf } from '../src/reading/links';
import { decode, fileNameOf, noteOf, readPage } from '../src/reading/page';
import { pages } from './page-files.mjs';

describe.each(pages)('$url', ({ url, file }) => {
	it.skipIf(!fs.existsSync(file))('becomes a note with its text', () => {
		const body = new Uint8Array(fs.readFileSync(file)).buffer;
		const page = readPage(decode(body, ''), url);
		expect(page).not.toBeNull();
		const [, properties = '', ...rest] = noteOf(page!).split('---\n');
		const text = rest.join('---\n');
		const names = properties.split('\n').filter((line) => /^\w/.test(line));
		expect(names.map((line) => line.split(':')[0])).toEqual(
			template.properties.map(({ name }) => name),
		);
		expect(properties).toMatch(/^title: "\S/m);
		expect(properties).toContain(`source: ${JSON.stringify(cleanUrl(url))}\n`);
		expect(properties).toContain(`domain: ${JSON.stringify(domainOf(url))}\n`);
		expect(properties).toMatch(/^published:( \d{4}-\d{2}-\d{2})?$/m);
		expect(properties).toMatch(/^image:( "https?:.*")?$/m);
		expect(fileNameOf(page!.title)).not.toBe('Untitled');
		expect(text.length).toBeGreaterThan(1000);
		expect(text).not.toMatch(/<script|utm_source=newsletter/);
		expect(text).not.toMatch(/\]\((?![a-z]+:|#|<)[^)\s]*\)/);
	});
});
