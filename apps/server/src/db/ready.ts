import { sql } from 'drizzle-orm';
import { getDb } from './index.js';

export async function databaseReady(): Promise<boolean> {
  const db = getDb();
  await db.execute(sql`select 1`);
  const result: unknown = await db.execute(sql`select to_regclass('public.users')::text as name`);
  const rows = readRows(result);
  const name = rows[0]?.name;
  return typeof name === 'string' && name.length > 0;
}

function readRows(result: unknown): Array<{ name?: unknown }> {
  if (Array.isArray(result)) return result as Array<{ name?: unknown }>;
  if (typeof result === 'object' && result !== null && 'rows' in result) {
    const rows = (result as { rows: unknown }).rows;
    if (Array.isArray(rows)) return rows as Array<{ name?: unknown }>;
  }
  return [];
}
