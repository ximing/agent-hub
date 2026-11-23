import { pool } from './index.js';
import { applyMigrations, migrationsFolder } from './migrator.js';

try {
  console.log(`applying migrations from ${migrationsFolder}`);
  await applyMigrations();
  console.log('migrations applied');
} catch (error) {
  const message = error instanceof Error ? error.message : 'unknown error';
  console.error(message.replace(/postgres(?:ql)?:\/\/\S+/gi, 'postgres://[redacted]'));
  process.exitCode = 1;
} finally {
  await pool.end();
}
