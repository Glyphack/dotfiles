import { defineConfig } from 'vitest/config';

export default defineConfig({
	test: {
		alias: { obsidian: new URL('test/obsidian.ts', import.meta.url).pathname },
		environment: 'jsdom',
		testTimeout: 30000,
		include: ['test/**/*.test.ts'],
	},
});
