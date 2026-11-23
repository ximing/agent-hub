import { jobSchema, uploadSessionSchema } from '@agent-hub/dto';
import type { FastifyInstance } from 'fastify';
import { requireAuth } from '../auth/authenticate.js';
import { getPrincipal } from '../auth/principal.js';
import { parseBody } from '../http/parse.js';
import { createUploadRequestSchema, createUploadResponseSchema, idParamSchema } from '../http/schemas.js';
import { sendDto } from '../http/send.js';
import { readIdempotencyKey } from './idempotency.js';
import { createUpload, finalizeUpload, getUpload } from './upload.service.js';

export function registerUploadRoutes(app: FastifyInstance): void {
  const pat = requireAuth('pat');

  app.post('/api/v1/uploads', { preHandler: pat }, async (request, reply) => {
    const body = parseBody(createUploadRequestSchema, request.body);
    sendDto(reply, 201, createUploadResponseSchema, await createUpload(getPrincipal(request).userId, body));
  });

  app.get('/api/v1/uploads/:id', { preHandler: pat }, async (request, reply) => {
    const params = parseBody(idParamSchema, request.params);
    sendDto(reply, 200, uploadSessionSchema, await getUpload(getPrincipal(request).userId, params.id));
  });

  app.post('/api/v1/uploads/:id/finalize', { preHandler: pat }, async (request, reply) => {
    const params = parseBody(idParamSchema, request.params);
    const idempotencyKey = readIdempotencyKey(request.headers['idempotency-key']);
    sendDto(
      reply,
      202,
      jobSchema,
      await finalizeUpload(getPrincipal(request).userId, params.id, idempotencyKey),
    );
  });
}
