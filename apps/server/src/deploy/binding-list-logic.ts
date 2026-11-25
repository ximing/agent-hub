import { AppError } from '../errors.js';

export function bindingDeleteGeneration(value: string | string[] | undefined): string | undefined {
  if (value === undefined) return undefined;
  const match = typeof value === 'string' ? /^"(0|[1-9][0-9]*)"$/.exec(value) : null;
  if (!match) throw new AppError(400, 'VALIDATION', 'If-Match must contain one quoted generation.', null);
  return match[1];
}
