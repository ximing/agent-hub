import { AppError } from '../errors.js';

export function readIdempotencyKey(value: string | string[] | undefined): string | null {
  if (value === undefined) return null;
  if (Array.isArray(value) || !/^[A-Za-z0-9._:-]{1,200}$/.test(value)) {
    throw new AppError(400, 'VALIDATION', 'Request validation failed.', [
      { path: ['Idempotency-Key'], message: 'invalid idempotency key' },
    ]);
  }
  return value;
}
