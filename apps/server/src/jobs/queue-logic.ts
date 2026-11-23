import { JOB_MAX_ATTEMPTS } from '../uploads/limits.js';

const BACKOFF_MS = [1_000, 4_000, 16_000, 64_000] as const;

export function retryDelayMs(attempts: number): number | null {
  if (attempts >= JOB_MAX_ATTEMPTS) return null;
  const index = Math.min(Math.max(attempts, 1), BACKOFF_MS.length) - 1;
  return BACKOFF_MS[index] ?? null;
}

export function publicErrorText(error: unknown): string {
  const raw = error instanceof Error ? error.message : String(error);
  const cleaned = raw
    .replace(/https?:\/\/\S+/gi, '[url]')
    .replace(/[?&]X-Amz-[A-Za-z0-9-]+=[^&\s]+/gi, '')
    .replace(/\s+/g, ' ')
    .trim();
  const text = cleaned.length > 0 ? cleaned : 'unknown error';
  return text.length > 400 ? text.slice(0, 400) : text;
}
