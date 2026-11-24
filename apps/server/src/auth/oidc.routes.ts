import type { FastifyInstance } from 'fastify';
import { parseBody } from '../http/parse.js';
import { loginResponseSchema, oidcExchangeRequestSchema, oidcStatusSchema } from '../http/schemas.js';
import { sendDto } from '../http/send.js';
import { beginOidc, completeOidc, exchangeOidcHandoff, oidcStatus } from './oidc.service.js';

export function registerOidcRoutes(app: FastifyInstance): void {
  app.get('/api/v1/auth/oidc/status', async (_request, reply) => {
    sendDto(reply, 200, oidcStatusSchema, oidcStatus());
  });

  app.get('/api/v1/auth/oidc/start', async (request, reply) => {
    const location = await beginOidc(request);
    return reply.redirect(location);
  });

  app.get('/api/v1/auth/oidc/callback', async (request, reply) => {
    const location = await completeOidc(request);
    return reply.redirect(location);
  });

  app.post('/api/v1/auth/oidc/exchange', async (request, reply) => {
    const body = parseBody(oidcExchangeRequestSchema, request.body);
    sendDto(reply, 200, loginResponseSchema, await exchangeOidcHandoff(body.code));
  });
}
