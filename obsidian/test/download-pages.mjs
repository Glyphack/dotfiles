// Downloads the pages in pages.txt that are not here yet.
import fs from 'node:fs';
import path from 'node:path';
import { pages } from './page-files.mjs';

for (const { url, file } of pages) {
	if (fs.existsSync(file)) {
		continue;
	}
	try {
		const response = await fetch(url, { headers: { 'User-Agent': 'Mozilla/5.0' } });
		if (!response.ok) {
			throw new Error(`HTTP ${response.status}`);
		}
		const body = Buffer.from(await response.arrayBuffer());
		fs.mkdirSync(path.dirname(file), { recursive: true });
		fs.writeFileSync(file, body);
		console.log(`Downloaded ${url}`);
	} catch (error) {
		console.error(`Not downloaded: ${url}: ${error.message}`);
	}
}
