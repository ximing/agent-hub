import type { JsonValue } from '@agent-hub/dto';

export class AppError extends Error {
  readonly status: number;
  readonly code: string;
  readonly details: JsonValue;

  constructor(status: number, code: string, message: string, details: JsonValue = null) {
    super(message);
    this.name = 'AppError';
    this.status = status;
    this.code = code;
    this.details = details;
  }
}

export function notFound(message: string): AppError {
  return new AppError(404, 'NOT_FOUND', message, null);
}
