import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { defineConfig } from 'vitest/config';

const here = dirname(fileURLToPath(import.meta.url));

export default defineConfig({
  test: {
    include: ['src/**/*.test.ts'],
    environment: 'node',
  },
  resolve: {
    alias: {
      '@agent-hub/dto': resolve(here, '../dto/src/index.ts'),
    },
  },
  server: {
    fs: {
      allow: [resolve(here, '../..')],
    },
  },
});
