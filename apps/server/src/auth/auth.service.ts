import {
  accessTokenSchema,
  accountSchema,
  issueAccessTokenResponseSchema,
  meSchema,
  revokeAccessTokenResponseSchema,
  type AccessToken,
  type Account,
  type IssueAccessTokenRequest,
  type IssueAccessTokenResponse,
  type Me,
  type RevokeAccessTokenResponse,
} from '@agent-hub/dto';
import { and, eq, gt, isNull } from 'drizzle-orm';
import { config } from '../config.js';
import { db } from '../db/index.js';
import { isUniqueViolation } from '../db/pg-error.js';
import { accessTokens, sessions, users, type AccessTokenRow, type UserRow } from '../db/schema.js';
import { clearDeviceCredential, getOwnedDevice, listDevices, setDeviceCredential } from '../devices/device.service.js';
import { AppError, notFound } from '../errors.js';
import { toIso } from '../http/parse.js';
import type { LoginResponse } from '../http/schemas.js';
import { loginResponseSchema } from '../http/schemas.js';
import { hashPassword, verifyPassword } from './password.js';
import type { Principal } from './principal.js';
import { ACCESS_TOKEN_PREFIX, SESSION_PREFIX, generateSecret, hashSecret, previewAccessToken } from './token-logic.js';

let dummyHash: Promise<string> | undefined;

function dummyPasswordHash(): Promise<string> {
  dummyHash ??= hashPassword('not-a-real-password');
  return dummyHash;
}

export async function createAccount(input: { displayName: string; password: string }): Promise<Account> {
  const displayName = input.displayName.trim();
  if (displayName.length === 0 || input.password.length < 8) {
    throw new AppError(400, 'VALIDATION', 'Request validation failed.', null);
  }
  const passwordHash = await hashPassword(input.password);
  try {
    const [row] = await db.insert(users).values({ displayName, passwordHash }).returning();
    if (!row) throw new AppError(500, 'INTERNAL', 'Could not create account.', null);
    return toAccount(row);
  } catch (error) {
    if (error instanceof AppError) throw error;
    if (isUniqueViolation(error)) throw new AppError(409, 'CONFLICT', 'Account already exists.', null);
    throw error;
  }
}

export async function login(input: { displayName: string; password: string }): Promise<LoginResponse> {
  const user = await findUserByDisplayName(input.displayName);
  const passwordHash = user?.passwordHash ?? (await dummyPasswordHash());
  const matches = await verifyPassword(input.password, passwordHash);
  if (!user || !matches) {
    throw new AppError(401, 'UNAUTHENTICATED', 'Invalid display name or password.', null);
  }
  return issueSession(user);
}

export async function issueSession(user: UserRow): Promise<LoginResponse> {
  const token = generateSecret(SESSION_PREFIX);
  const expiresAt = new Date(Date.now() + config.SESSION_TTL_SECONDS * 1000);
  await db.insert(sessions).values({
    userId: user.id,
    tokenHash: hashSecret(token),
    expiresAt,
  });
  return loginResponseSchema.parse({
    account: toAccount(user),
    token,
    expiresAt: toIso(expiresAt),
  });
}

export async function issueAccessToken(
  userId: string,
  input: IssueAccessTokenRequest,
): Promise<IssueAccessTokenResponse> {
  if (input.deviceId !== null) {
    const device = await getOwnedDevice(userId, input.deviceId);
    if (!device) throw notFound('Device not found.');
    if (device.credentialId) {
      try {
        await revokeAccessToken(userId, device.credentialId);
      } catch (error) {
        if (!(error instanceof AppError) || error.status !== 404) throw error;
      }
    }
  }
  const token = generateSecret(ACCESS_TOKEN_PREFIX);
  const preview = previewAccessToken(token);
  const [row] = await db
    .insert(accessTokens)
    .values({
      userId,
      deviceId: input.deviceId,
      label: input.label,
      tokenHash: hashSecret(token),
      preview,
    })
    .returning();
  if (!row) throw new AppError(500, 'INTERNAL', 'Could not issue access token.', null);
  if (input.deviceId !== null) await setDeviceCredential(userId, input.deviceId, row.id);
  return issueAccessTokenResponseSchema.parse({
    accessToken: toAccessToken(row),
    token,
  });
}

export async function revokeDeviceCredential(userId: string, deviceId: string): Promise<RevokeAccessTokenResponse> {
  const device = await getOwnedDevice(userId, deviceId);
  if (!device) throw notFound('Device not found.');
  if (!device.credentialId) throw notFound('Device has no credential.');
  const revoked = await revokeAccessToken(userId, device.credentialId);
  await clearDeviceCredential(userId, deviceId);
  return revoked;
}

export async function revokeAccessToken(userId: string, id: string): Promise<RevokeAccessTokenResponse> {
  const [row] = await db
    .select()
    .from(accessTokens)
    .where(and(eq(accessTokens.id, id), eq(accessTokens.userId, userId)))
    .limit(1);
  if (!row) throw notFound('Access token not found.');
  if (row.revokedAt) {
    return revokeAccessTokenResponseSchema.parse({ id: row.id, revokedAt: toIso(row.revokedAt) });
  }
  const revokedAt = new Date();
  const [updated] = await db
    .update(accessTokens)
    .set({ revokedAt })
    .where(and(eq(accessTokens.id, id), eq(accessTokens.userId, userId), isNull(accessTokens.revokedAt)))
    .returning();
  return revokeAccessTokenResponseSchema.parse({
    id,
    revokedAt: toIso(updated?.revokedAt ?? revokedAt),
  });
}

export async function getMe(userId: string): Promise<Me> {
  const user = await findUserById(userId);
  if (!user) throw new AppError(401, 'UNAUTHENTICATED', 'Authentication is required.', null);
  return meSchema.parse({
    account: toAccount(user),
    devices: await listDevices(userId),
  });
}

export async function principalFromToken(
  token: string,
  mode: 'session' | 'pat' | 'either',
): Promise<Principal | undefined> {
  if (token.startsWith(ACCESS_TOKEN_PREFIX)) {
    if (mode === 'session') return undefined;
    return findPatPrincipal(token);
  }
  if (token.startsWith(SESSION_PREFIX)) {
    if (mode === 'pat') return undefined;
    return findSessionPrincipal(token);
  }
  return undefined;
}

async function findPatPrincipal(token: string): Promise<Principal | undefined> {
  const [row] = await db
    .select({
      id: accessTokens.id,
      userId: accessTokens.userId,
      deviceId: accessTokens.deviceId,
    })
    .from(accessTokens)
    .where(and(eq(accessTokens.tokenHash, hashSecret(token)), isNull(accessTokens.revokedAt)))
    .limit(1);
  if (!row) return undefined;
  return {
    userId: row.userId,
    kind: 'pat',
    accessTokenId: row.id,
    deviceId: row.deviceId,
  };
}

async function findSessionPrincipal(token: string): Promise<Principal | undefined> {
  const [row] = await db
    .select({ userId: sessions.userId })
    .from(sessions)
    .where(and(eq(sessions.tokenHash, hashSecret(token)), gt(sessions.expiresAt, new Date())))
    .limit(1);
  if (!row) return undefined;
  return {
    userId: row.userId,
    kind: 'session',
    accessTokenId: null,
    deviceId: null,
  };
}

async function findUserByDisplayName(displayName: string): Promise<UserRow | undefined> {
  const [row] = await db.select().from(users).where(eq(users.displayName, displayName)).limit(1);
  return row;
}

async function findUserById(id: string): Promise<UserRow | undefined> {
  const [row] = await db.select().from(users).where(eq(users.id, id)).limit(1);
  return row;
}

function toAccount(row: UserRow): Account {
  return accountSchema.parse({
    id: row.id,
    displayName: row.displayName,
    createdAt: toIso(row.createdAt),
  });
}

function toAccessToken(row: AccessTokenRow): AccessToken {
  return accessTokenSchema.parse({
    id: row.id,
    userId: row.userId,
    deviceId: row.deviceId,
    preview: row.preview,
    createdAt: toIso(row.createdAt),
    revokedAt: row.revokedAt ? toIso(row.revokedAt) : null,
  });
}
