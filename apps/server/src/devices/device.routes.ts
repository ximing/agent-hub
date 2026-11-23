import { deviceSchema } from '@agent-hub/dto';
import type { FastifyInstance } from 'fastify';
import { requireAuth } from '../auth/authenticate.js';
import { getPrincipal } from '../auth/principal.js';
import { parseBody } from '../http/parse.js';
import { createDeviceRequestSchema } from '../http/schemas.js';
import { sendDto } from '../http/send.js';
import { createDevice } from './device.service.js';

export function registerDeviceRoutes(app: FastifyInstance): void {
  app.post('/api/v1/devices', { preHandler: requireAuth('either') }, async (request, reply) => {
    const body = parseBody(createDeviceRequestSchema, request.body);
    sendDto(reply, 201, deviceSchema, await createDevice(getPrincipal(request).userId, body.name));
  });
}
