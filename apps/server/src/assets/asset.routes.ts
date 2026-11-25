import { assetPageSchema, assetSchema } from '@agent-hub/dto';
import type { FastifyInstance } from 'fastify';
import { requireAuth } from '../auth/authenticate.js';
import { getPrincipal } from '../auth/principal.js';
import { pageWindow, parseBody } from '../http/parse.js';
import {
  createAssetRequestSchema,
  idParamSchema,
  listAssetsQuerySchema,
  updateAssetRequestSchema,
} from '../http/schemas.js';
import { sendDto } from '../http/send.js';
import { jobSchema } from '@agent-hub/dto';
import { enqueueCompile } from '../jobs/compile-artifact.js';
import { getJob } from '../jobs/job.service.js';
import { createAsset, deleteAsset, getAsset, listAssets, updateAsset } from './asset.service.js';
import { assertServerInstallable } from './storage-mode-logic.js';

export function registerAssetRoutes(app: FastifyInstance): void {
  const pat = requireAuth('pat');

  app.get('/api/v1/assets', { preHandler: pat }, async (request, reply) => {
    const query = parseBody(listAssetsQuerySchema, request.query);
    const page = await listAssets(getPrincipal(request).userId, query, pageWindow(query));
    sendDto(reply, 200, assetPageSchema, page);
  });

  app.post('/api/v1/assets', { preHandler: pat }, async (request, reply) => {
    const body = parseBody(createAssetRequestSchema, request.body);
    sendDto(reply, 201, assetSchema, await createAsset(getPrincipal(request).userId, body));
  });

  app.get('/api/v1/assets/:id', { preHandler: pat }, async (request, reply) => {
    const params = parseBody(idParamSchema, request.params);
    sendDto(reply, 200, assetSchema, await getAsset(getPrincipal(request).userId, params.id));
  });

  app.patch('/api/v1/assets/:id', { preHandler: pat }, async (request, reply) => {
    const params = parseBody(idParamSchema, request.params);
    const body = parseBody(updateAssetRequestSchema, request.body);
    sendDto(reply, 200, assetSchema, await updateAsset(getPrincipal(request).userId, params.id, body));
  });

  app.post('/api/v1/assets/:id/compile', { preHandler: pat }, async (request, reply) => {
    const params = parseBody(idParamSchema, request.params);
    const userId = getPrincipal(request).userId;
    const asset = await getAsset(userId, params.id);
    assertServerInstallable(asset);
    if (!asset.headRevisionId) {
      reply.status(409);
      return { error: { code: 'PENDING_COMPILATION', message: 'Asset has no revision to compile.', details: null } };
    }
    const jobId = await enqueueCompile(userId, asset.headRevisionId);
    sendDto(reply, 202, jobSchema, await getJob(userId, jobId));
  });

  app.delete('/api/v1/assets/:id', { preHandler: pat }, async (request, reply) => {
    const params = parseBody(idParamSchema, request.params);
    await deleteAsset(getPrincipal(request).userId, params.id);
    return reply.status(204).send();
  });
}
