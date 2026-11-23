import { pool } from './db/index.js';
import { processDueJobs, recoverStuckJobs } from './jobs/queue.js';
import { publicErrorText } from './jobs/queue-logic.js';

const once = process.argv.includes('--once');
console.log(JSON.stringify({ event: 'worker.ready', once }));

async function tick(): Promise<void> {
  const recovered = await recoverStuckJobs();
  const claimed = await processDueJobs();
  if (recovered > 0 || claimed > 0) {
    console.log(JSON.stringify({ event: 'worker.tick', recovered, claimed }));
  }
}

if (once) {
  try {
    await tick();
  } catch (error) {
    console.error(JSON.stringify({ event: 'worker.tick_failed', message: publicErrorText(error) }));
    process.exitCode = 1;
  } finally {
    await pool.end();
  }
} else {
  const timer = setInterval(() => {
    void tick().catch((error: unknown) => {
      console.error(JSON.stringify({ event: 'worker.tick_failed', message: publicErrorText(error) }));
    });
  }, 5_000);
  void tick().catch((error: unknown) => {
    console.error(JSON.stringify({ event: 'worker.tick_failed', message: publicErrorText(error) }));
  });
  const stop = (): void => {
    clearInterval(timer);
    void pool.end().finally(() => process.exit(0));
  };
  process.on('SIGINT', stop);
  process.on('SIGTERM', stop);
}
