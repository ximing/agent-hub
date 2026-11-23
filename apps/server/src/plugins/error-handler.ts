import { httpErrorBodySchema, type JsonValue } from '@agent-hub/dto';
import type { FastifyError, FastifyInstance, FastifyReply } from 'fastify';
import { ZodError } from 'zod';
import { AppError } from '../errors.js';
import { isUniqueViolation } from '../db/pg-error.js';
import { validationError } from '../http/parse.js';

const fallbackBody = {
  error: {
    code: 'INTERNAL',
    message: 'Internal server error.',
    details: null,
  },
};

function send(reply: FastifyReply, status: number, code: string, message: string, details: JsonValue): void {
  const parsed = httpErrorBodySchema.safeParse({ error: { code, message, details } });
  void reply.status(status).send(parsed.success ? parsed.data : fallbackBody);
}

function findAppError(error: unknown): AppError | undefined {
  let current: unknown = error;
  for (let depth = 0; depth < 5 && current; depth += 1) {
    if (current instanceof AppError) return current;
    if (typeof current !== 'object' || !('cause' in current)) return undefined;
    current = (current as { cause: unknown }).cause;
  }
  return undefined;
}

function fastifyCode(error: unknown): string | undefined {
  if (typeof error === 'object' && error !== null && 'code' in error) {
    const code = (error as { code: unknown }).code;
    if (typeof code === 'string') return code;
  }
  return undefined;
}

export function registerErrorHandler(app: FastifyInstance): void {
  app.setErrorHandler((error: FastifyError | Error, request, reply) => {
    const appError = findAppError(error);
    if (appError) {
      send(reply, appError.status, appError.code, appError.message, appError.details);
      return;
    }
    if (error instanceof ZodError || error.name === 'ZodError') {
      const validation = error instanceof ZodError ? validationError(error) : undefined;
      send(reply, 400, 'VALIDATION', 'Request validation failed.', validation?.details ?? null);
      return;
    }
    if (isUniqueViolation(error)) {
      send(reply, 409, 'CONFLICT', 'The request conflicts with existing data.', null);
      return;
    }
    const code = fastifyCode(error);
    if (
      code === 'FST_ERR_CTP_INVALID_JSON' ||
      code === 'FST_ERR_CTP_EMPTY_JSON_BODY' ||
      code === 'FST_ERR_CTP_BODY_TOO_LARGE'
    ) {
      send(reply, 400, 'VALIDATION', 'Request validation failed.', null);
      return;
    }
    request.log.error({ name: error.name, code }, 'request_failed');
    send(reply, 500, 'INTERNAL', 'Internal server error.', null);
  });

  app.setNotFoundHandler((_request, reply) => {
    send(reply, 404, 'NOT_FOUND', 'Route not found.', null);
  });
}
