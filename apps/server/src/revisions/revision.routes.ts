import { pageSchema, revisionSchema } from '@agent-hub/dto';
import type { FastifyInstance } from 'fastify';
import { requireAuth } from '../auth/authenticate.js';
import { getPrincipal } from '../auth/principal.js';
import { pageWindow, parseBody } from '../http/parse.js';
import {
  assetRevisionParamSchema,
  createRevisionRequestSchema,
  idParamSchema,
  pageQuerySchema,
  revisionDownloadResponseSchema,
} from '../http/schemas.js';
import { sendDto } from '../http/send.js';
import { createArtifactDownload, createRevision, createRevisionDownload, getRevision, listRevisions } from './revision.service.js';

const revisionPageSchema = pageSchema(revisionSchema);

export function registerRevisionRoutes(app: FastifyInstance): void {
  const pat = requireAuth('pat');

  app.post('/api/v1/assets/:id/revisions', { preHandler: pat }, async (request, reply) => {
    const params = parseBody(idParamSchema, request.params);
    const body = parseBody(createRevisionRequestSchema, request.body);
    sendDto(
      reply,
      201,
      revisionSchema,
      await createRevision(getPrincipal(request).userId, params.id, {
        baseRevisionId: body.baseRevisionId,
        content: body.content,
      }),
    );
  });

  app.get('/api/v1/assets/:id/revisions', { preHandler: pat }, async (request, reply) => {
    const params = parseBody(idParamSchema, request.params);
    const query = parseBody(pageQuerySchema, request.query);
    sendDto(
      reply,
      200,
      revisionPageSchema,
      await listRevisions(getPrincipal(request).userId, params.id, pageWindow(query)),
    );
  });

  app.get('/api/v1/assets/:id/revisions/:revisionId', { preHandler: pat }, async (request, reply) => {
    const params = parseBody(assetRevisionParamSchema, request.params);
    sendDto(
      reply,
      200,
      revisionSchema,
      await getRevision(getPrincipal(request).userId, params.id, params.revisionId),
    );
  });

  app.post('/api/v1/revisions/:id/artifact', { preHandler: pat }, async (request, reply) => {
    const params = parseBody(idParamSchema, request.params);
    const download = await createArtifactDownload(getPrincipal(request).userId, params.id);
    reply.status(200);
    return { url: download.url, digest: download.digest, expiresAt: download.expiresAt };
  });

  app.post('/api/v1/revisions/:id/download', { preHandler: pat }, async (request, reply) => {
    const params = parseBody(idParamSchema, request.params);
    sendDto(
      reply,
      200,
      revisionDownloadResponseSchema,
      await createRevisionDownload(getPrincipal(request).userId, params.id),
    );
  });
}
