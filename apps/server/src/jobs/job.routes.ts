import { jobSchema } from '@agent-hub/dto';
import type { FastifyInstance } from 'fastify';
import { requireAuth } from '../auth/authenticate.js';
import { getPrincipal } from '../auth/principal.js';
import { parseBody } from '../http/parse.js';
import { idParamSchema } from '../http/schemas.js';
import { sendDto } from '../http/send.js';
import { getJob } from './job.service.js';

export function registerJobRoutes(app: FastifyInstance): void {
  const pat = requireAuth('pat');
  app.get('/api/v1/jobs/:id', { preHandler: pat }, async (request, reply) => {
    const params = parseBody(idParamSchema, request.params);
    sendDto(reply, 200, jobSchema, await getJob(getPrincipal(request).userId, params.id));
  });
}
