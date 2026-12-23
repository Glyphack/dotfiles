// Is the text the local server gives the Kobo the same as the text Dots gives it from the real Obsidian?
import { Obsidian, freshVault } from './lib.mjs';
import { htmlOf } from '../server/reading-server.mjs';
import { SAMPLES } from '../server/test/samples.mjs';

const text = (html) => html.replace(/<[^>]+>/g, ' ').replace(/&#160;|&nbsp;/g, ' ').replace(/\s+/g, ' ').trim();
freshVault();
const app = await Obsidian.start();
let different = 0;
try {
	for (const [name, markdown] of Object.entries(SAMPLES)) {
		const dots = await app.eval(`app.plugins.plugins.dots.reading.html(${JSON.stringify(markdown)})`);
		const server = htmlOf(markdown);
		const isSame = text(dots) === text(server);
		different += isSame ? 0 : 1;
		console.log(`${isSame ? 'same text' : 'OTHER TEXT'}, ${dots === server ? 'same HTML' : 'other HTML'}: ${name}`);
		if (process.argv[2] === 'show' || !isSame) console.log(`  Obsidian: ${dots}\n  server:   ${server}`);
	}
} finally {
	await app.stop();
}
process.exit(different ? 1 : 0);
