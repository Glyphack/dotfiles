import { defineConfig } from 'vitest/config';

export default defineConfig({
	test: {
		environment: 'jsdom',
		testTimeout: 30000,
		include: ['test/**/*.test.ts'],
	},
});
