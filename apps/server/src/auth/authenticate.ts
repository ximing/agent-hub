import type { FastifyReply, FastifyRequest } from 'fastify';
import { touchDevice } from '../devices/device.service.js';
import { AppError } from '../errors.js';
import { principalFromToken } from './auth.service.js';
import { setPrincipal } from './principal.js';
import { readBearerToken } from './token-logic.js';

export function requireAuth(mode: 'session' | 'pat' | 'either') {
  return async function authenticate(request: FastifyRequest, _reply: FastifyReply): Promise<void> {
    const header = request.headers.authorization;
    const token = readBearerToken(typeof header === 'string' ? header : undefined);
    if (!token) throw new AppError(401, 'UNAUTHENTICATED', 'Authentication is required.', null);
    const principal = await principalFromToken(token, mode);
    if (!principal) throw new AppError(401, 'UNAUTHENTICATED', 'Authentication is required.', null);
    setPrincipal(request, principal);
    if (principal.kind === 'pat' && principal.deviceId !== null) {
      await touchDevice(principal.userId, principal.deviceId);
    }
  };
}
