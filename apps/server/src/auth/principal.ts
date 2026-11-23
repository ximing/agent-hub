import type { FastifyRequest } from 'fastify';
import { AppError } from '../errors.js';

export type Principal = {
  userId: string;
  kind: 'session' | 'pat';
  accessTokenId: string | null;
  deviceId: string | null;
};

const principals = new WeakMap<FastifyRequest, Principal>();

export function setPrincipal(request: FastifyRequest, principal: Principal): void {
  principals.set(request, principal);
}

export function getPrincipal(request: FastifyRequest): Principal {
  const principal = principals.get(request);
  if (!principal) throw new AppError(401, 'UNAUTHENTICATED', 'Authentication is required.', null);
  return principal;
}
