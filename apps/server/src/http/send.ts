import type { FastifyReply } from 'fastify';
import type { ZodType } from 'zod';
import { AppError } from '../errors.js';

export function sendDto<T>(reply: FastifyReply, status: number, schema: ZodType<T>, value: unknown): void {
  const parsed = schema.safeParse(value);
  if (!parsed.success) {
    reply.log.error({ messages: parsed.error.issues.map((issue) => issue.message) }, 'response_contract_failed');
    throw new AppError(500, 'INTERNAL', 'Response did not match the contract.', null);
  }
  void reply.status(status).send(parsed.data);
}
