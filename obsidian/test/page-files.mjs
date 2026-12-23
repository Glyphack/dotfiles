// Where the test pages are. Their HTML is other people's work and this
// repository is public, so it is downloaded and never committed.
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';

const folder = path.join(import.meta.dirname, 'pages');

export const pages = fs
	.readFileSync(path.join(import.meta.dirname, 'pages.txt'), 'utf8')
	.split('\n')
	.map((line) => line.trim())
	.filter((line) => line !== '' && !line.startsWith('#'))
	.map((url) => ({
		url,
		file: path.join(folder, `${createHash('sha1').update(url).digest('hex').slice(0, 12)}.html`),
	}));
