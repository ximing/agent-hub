import type { JsonValue } from '@agent-hub/dto';
import type { ZodError, ZodType, ZodTypeDef } from 'zod';
import { AppError } from '../errors.js';

export function parseBody<T>(schema: ZodType<T, ZodTypeDef, unknown>, value: unknown): T {
  const parsed = schema.safeParse(value);
  if (!parsed.success) throw validationError(parsed.error);
  return parsed.data;
}

export function validationError(error: ZodError): AppError {
  const details: JsonValue = error.issues.map((issue) => ({
    path: issue.path.filter((part): part is string | number => typeof part !== 'symbol'),
    message: issue.message,
  }));
  return new AppError(400, 'VALIDATION', 'Request validation failed.', details);
}

export function pageWindow(query: { cursor?: string | undefined; limit?: string | undefined }): {
  offset: number;
  limit: number;
} {
  const limit = query.limit === undefined ? 50 : Number(query.limit);
  const offset = query.cursor === undefined ? 0 : Number(query.cursor);
  if (!Number.isSafeInteger(limit) || limit < 1 || limit > 100) {
    throw new AppError(400, 'VALIDATION', 'Request validation failed.', [
      { path: ['limit'], message: 'limit must be from 1 to 100' },
    ]);
  }
  if (!Number.isSafeInteger(offset) || offset < 0) {
    throw new AppError(400, 'VALIDATION', 'Request validation failed.', [
      { path: ['cursor'], message: 'cursor is too large' },
    ]);
  }
  return { offset, limit };
}

export function toIso(value: Date | string): string {
  const date = value instanceof Date ? value : new Date(value);
  if (Number.isNaN(date.getTime())) {
    throw new AppError(500, 'INTERNAL', 'Stored timestamp is invalid.', null);
  }
  return date.toISOString();
}
