import { config as loadEnv } from 'dotenv';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { defineConfig } from 'drizzle-kit';

const serverRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)));
loadEnv({ path: path.join(serverRoot, '.env') });

const port = Number(process.env.PG_PORT ?? '5432');

export default defineConfig({
  dialect: 'postgresql',
  schema: './src/db/schema.ts',
  out: './drizzle',
  strict: true,
  verbose: true,
  dbCredentials: {
    host: process.env.PG_HOST ?? '127.0.0.1',
    port: Number.isInteger(port) ? port : 5432,
    user: process.env.PG_USER ?? 'agent_hub_test_user',
    password: process.env.PG_PASSWORD ?? '',
    database: process.env.PG_DATABASE ?? 'agent_hub_test',
    ssl: false,
  },
});
