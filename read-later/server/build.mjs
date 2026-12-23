// Makes reading-server.mjs, one file that runs without npm install.
import { build } from 'esbuild';
import path from 'node:path';

await build({
	entryPoints: ['src/server.ts'],
	outfile: 'reading-server.mjs',
	bundle: true,
	platform: 'node',
	format: 'esm',
	target: 'node20',
	// The code of Dots, so that one place decides each rule. Its page.ts also reads web pages, which is not needed here.
	alias: { '@dots': path.resolve(import.meta.dirname, '../../obsidian/src'), 'defuddle/full': './src/nothing.ts' },
	loader: { '.json': 'json' },
	external: ['canvas'],
	minify: true,
	banner: { js: "import { createRequire as __cr } from 'node:module'; const require = __cr(import.meta.url);" },
});
