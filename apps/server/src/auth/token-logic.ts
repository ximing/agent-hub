import { createHash, randomBytes } from 'node:crypto';

export const ACCESS_TOKEN_PREFIX = 'ah_pat_';
export const SESSION_PREFIX = 'ah_ses_';

export function generateSecret(prefix: string): string {
  return `${prefix}${randomBytes(32).toString('base64url')}`;
}

export function hashSecret(token: string): string {
  return createHash('sha256').update(token, 'utf8').digest('hex');
}

export function previewAccessToken(token: string): string {
  const preview = token.slice(0, ACCESS_TOKEN_PREFIX.length + 4);
  if (preview.length < 4) throw new Error('access token preview is too short');
  return preview;
}

export function readBearerToken(authorization: string | undefined): string | undefined {
  if (!authorization) return undefined;
  const match = /^Bearer\s+(\S+)\s*$/i.exec(authorization.trim());
  return match?.[1];
}
