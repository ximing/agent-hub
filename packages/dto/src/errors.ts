import { z } from 'zod';
import { errorCodeResponseSchema } from './enums.js';
import { fail, jsonValueSchema } from './primitives.js';

export const httpErrorObjectSchema = z.object({
  code: errorCodeResponseSchema,
  message: z.string().min(1),
  details: jsonValueSchema,
});

export const httpErrorBodySchema = z.object({
  error: httpErrorObjectSchema,
});
export type HttpErrorBody = z.infer<typeof httpErrorBodySchema>;

export const cliEnvelopeSchema = z
  .object({
    ok: z.boolean(),
    data: jsonValueSchema,
    error: httpErrorObjectSchema.nullable(),
    requestId: z.string().min(1),
  })
  .superRefine((value, ctx) => {
    if (value.ok && value.error !== null) fail(ctx, 'successful CLI envelope must have null error', ['error']);
    if (!value.ok && value.error === null) fail(ctx, 'failed CLI envelope requires error', ['error']);
    if (!value.ok && value.data !== null) fail(ctx, 'failed CLI envelope must have null data', ['data']);
  });
export type CliEnvelope = z.infer<typeof cliEnvelopeSchema>;
