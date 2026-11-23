import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';

describe('process entrypoints', () => {
  it('does not migrate or push schema while starting the API', () => {
    const source = readFileSync(new URL('./index.ts', import.meta.url), 'utf8');
    expect(source).not.toMatch(/applyMigrations|drizzle-kit|\.push\(|migrate\(/);
  });

  it('runs migrations from the migrate entrypoint and does not push', () => {
    const source = readFileSync(new URL('./db/migrate.ts', import.meta.url), 'utf8');
    expect(source).toContain('applyMigrations');
    expect(source).not.toMatch(/\.push\(/);
  });

  it('does not run the job queue from the API process', () => {
    const index = readFileSync(new URL('./index.ts', import.meta.url), 'utf8');
    const app = readFileSync(new URL('./app.ts', import.meta.url), 'utf8');
    const worker = readFileSync(new URL('./worker.ts', import.meta.url), 'utf8');
    expect(index).not.toMatch(/processDueJobs|recoverStuckJobs|worker\.ts/);
    expect(app).not.toMatch(/processDueJobs|recoverStuckJobs|setInterval/);
    expect(worker).toContain('processDueJobs');
    expect(worker).toContain('recoverStuckJobs');
  });
});
