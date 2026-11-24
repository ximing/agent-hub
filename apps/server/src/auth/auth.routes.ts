import { issueAccessTokenResponseSchema, meSchema, revokeAccessTokenResponseSchema } from '@agent-hub/dto';
import type { FastifyInstance } from 'fastify';
import { parseBody } from '../http/parse.js';
import { idParamSchema, issueAccessTokenRequestSchema, loginRequestSchema, loginResponseSchema, registerRequestSchema } from '../http/schemas.js';
import { sendDto } from '../http/send.js';
import { requireAuth } from './authenticate.js';
import { createAccount, getMe, issueAccessToken, login, revokeAccessToken } from './auth.service.js';
import { getPrincipal } from './principal.js';

export function registerAuthRoutes(app: FastifyInstance): void {
  app.post('/api/v1/auth/login', async (request, reply) => {
    const body = parseBody(loginRequestSchema, request.body);
    sendDto(reply, 200, loginResponseSchema, await login(body));
  });

  app.post('/api/v1/auth/register', async (request, reply) => {
    const body = parseBody(registerRequestSchema, request.body);
    await createAccount(body);
    sendDto(reply, 201, loginResponseSchema, await login(body));
  });

  app.post('/api/v1/auth/access-tokens', { preHandler: requireAuth('session') }, async (request, reply) => {
    const body = parseBody(issueAccessTokenRequestSchema, request.body);
    sendDto(reply, 201, issueAccessTokenResponseSchema, await issueAccessToken(getPrincipal(request).userId, body));
  });

  app.delete('/api/v1/auth/access-tokens/:id', { preHandler: requireAuth('either') }, async (request, reply) => {
    const params = parseBody(idParamSchema, request.params);
    sendDto(reply, 200, revokeAccessTokenResponseSchema, await revokeAccessToken(getPrincipal(request).userId, params.id));
  });

  app.get('/api/v1/me', { preHandler: requireAuth('either') }, async (request, reply) => {
    sendDto(reply, 200, meSchema, await getMe(getPrincipal(request).userId));
  });
}
