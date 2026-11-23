import type { ExtractTablesWithRelations } from 'drizzle-orm';
import { drizzle } from 'drizzle-orm/node-postgres';
import type { NodePgQueryResultHKT } from 'drizzle-orm/node-postgres';
import type { PgTransaction } from 'drizzle-orm/pg-core';
import { Pool, type PoolConfig } from 'pg';
import { config } from '../config.js';
import * as schema from './schema.js';

const poolConfig: PoolConfig = {
  host: config.PG_HOST,
  port: config.PG_PORT,
  user: config.PG_USER,
  password: config.PG_PASSWORD,
  database: config.PG_DATABASE,
  max: 10,
  connectionTimeoutMillis: 8_000,
  idleTimeoutMillis: 30_000,
  allowExitOnIdle: true,
  application_name: 'agent-hub-server',
};

if (config.PG_SSL) {
  poolConfig.ssl = { rejectUnauthorized: false };
}

export const pool = new Pool(poolConfig);

// A dropped remote connection emits this on an idle client. Without a listener the process exits.
pool.on('error', (error: Error) => {
  console.error(JSON.stringify({ event: 'db.pool_error', message: error.message }));
});

export const db = drizzle(pool, { schema });
export type Database = typeof db;
export type DbTx = PgTransaction<NodePgQueryResultHKT, typeof schema, ExtractTablesWithRelations<typeof schema>>;

export function getDb(): Database {
  return db;
}
