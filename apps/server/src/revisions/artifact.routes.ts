import { artifactDownloadTicketSchema, idSchema } from '@agent-hub/dto';
import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import { requireAuth } from '../auth/authenticate.js';
import { getPrincipal } from '../auth/principal.js';
import { parseBody } from '../http/parse.js';
import { sendDto } from '../http/send.js';
import { createExactArtifactDownload } from './artifact.service.js';

const paramsSchema = z.object({ artifactId: idSchema }).strict();

export function registerArtifactRoutes(app: FastifyInstance, download = createExactArtifactDownload): void {
  app.get('/api/v1/artifacts/:artifactId/download', {
    onRequest: async (_request, reply) => { reply.header('Cache-Control', 'no-store'); },
    preHandler: requireAuth('pat'),
  }, async (request, reply) => {
    const { artifactId } = parseBody(paramsSchema, request.params);
    sendDto(reply, 200, artifactDownloadTicketSchema, await download(getPrincipal(request).userId, artifactId));
  });
}
