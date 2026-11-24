import { randomBytes } from 'node:crypto';
import { and, eq, gt, isNull, lt } from 'drizzle-orm';
import type { FastifyBaseLogger, FastifyRequest } from 'fastify';
import { createRemoteJWKSet, decodeProtectedHeader, errors, jwtVerify, type JWTPayload } from 'jose';
import { config } from '../config.js';
import { db } from '../db/index.js';
import { oidcHandoffs, oidcIdentities, oidcTransactions, users, type UserRow } from '../db/schema.js';
import { AppError } from '../errors.js';
import type { LoginResponse } from '../http/schemas.js';
import { issueSession } from './auth.service.js';
import {
  allowedAlgs,
  appCallback,
  audienceIncludes,
  authorizeRequest,
  displayNameCandidates,
  endpointAllowed,
  idTokenAccepts,
  resolveOidcConfig,
  type OidcConfig,
  type OidcErrorCode,
} from './oidc-logic.js';
import { hashPassword } from './password.js';
import { hashSecret } from './token-logic.js';

const DISCOVERY_TTL_MS = 60 * 60 * 1000;
const TRANSACTION_TTL_SECONDS = 600;
const HANDOFF_TTL_MS = 120_000;

type Discovery = {
  issuer: string;
  authorization_endpoint: string;
  token_endpoint: string;
  jwks_uri: string;
  id_token_signing_alg_values_supported?: string[];
};

let discoveryCache: { issuer: string; doc: Discovery; at: number } | undefined;
const jwksByUri = new Map<string, ReturnType<typeof createRemoteJWKSet>>();
const startBuckets = new Map<string, { count: number; resetAt: number }>();

export function resetOidcCaches(): void {
  discoveryCache = undefined;
  jwksByUri.clear();
  startBuckets.clear();
}

function enabledConfig(): OidcConfig | null {
  const resolved = resolveOidcConfig(config);
  return resolved.enabled ? resolved.config : null;
}

function logEnd(log: FastifyBaseLogger, fields: Record<string, unknown>): void {
  log.info(fields);
}

function allowStart(ip: string): boolean {
  if (config.NODE_ENV === 'test') return true;
  const now = Date.now();
  const current = startBuckets.get(ip);
  if (!current || current.resetAt <= now) {
    startBuckets.set(ip, { count: 1, resetAt: now + 10 * 60 * 1000 });
    return true;
  }
  if (current.count >= 30) return false;
  current.count += 1;
  return true;
}

async function fetchJson(url: string, init: RequestInit, timeoutMs: number): Promise<Response> {
  return fetch(url, { ...init, redirect: 'error', signal: AbortSignal.timeout(timeoutMs) });
}

async function discovery(cfg: OidcConfig): Promise<Discovery> {
  if (discoveryCache && discoveryCache.issuer === cfg.issuer && Date.now() - discoveryCache.at < DISCOVERY_TTL_MS) {
    return discoveryCache.doc;
  }
  const response = await fetchJson(`${cfg.issuer}/.well-known/openid-configuration`, { headers: { accept: 'application/json' } }, 5000);
  if (!response.ok) throw new Error('discovery');
  const doc = (await response.json()) as Discovery;
  if (doc.issuer !== cfg.issuer) throw new Error('issuer_mismatch');
  for (const endpoint of [doc.authorization_endpoint, doc.token_endpoint, doc.jwks_uri]) {
    if (!endpointAllowed(endpoint, cfg.issuer)) throw new Error('endpoint');
  }
  discoveryCache = { issuer: cfg.issuer, doc, at: Date.now() };
  return doc;
}

function jwks(doc: Discovery) {
  const cached = jwksByUri.get(doc.jwks_uri);
  if (cached) return cached;
  const set = createRemoteJWKSet(new URL(doc.jwks_uri), {
    timeoutDuration: 5000,
    cooldownDuration: 30_000,
    cacheMaxAge: 600_000,
  });
  jwksByUri.set(doc.jwks_uri, set);
  return set;
}

function mapVerifyError(err: unknown): OidcErrorCode {
  if (err instanceof errors.JWTExpired) return 'OIDC_STATE';
  if (err instanceof errors.JWTClaimValidationFailed) {
    if (err.claim === 'aud') return 'OIDC_AUDIENCE';
    if (err.claim === 'exp' || err.claim === 'nbf') return 'OIDC_STATE';
    if (err.claim === 'iss') return 'OIDC_UNAVAILABLE';
  }
  return 'OIDC_AUDIENCE';
}

async function verifyToken(
  token: string,
  doc: Discovery,
  cfg: OidcConfig,
  audience: string,
): Promise<{ payload: JWTPayload } | { error: OidcErrorCode }> {
  let alg: string | undefined;
  try {
    alg = decodeProtectedHeader(token).alg;
  } catch {
    return { error: 'OIDC_AUDIENCE' };
  }
  const algorithms = allowedAlgs(doc.id_token_signing_alg_values_supported);
  if (!alg || !algorithms.includes(alg)) return { error: 'OIDC_AUDIENCE' };
  try {
    const verified = await jwtVerify(token, jwks(doc), {
      issuer: cfg.issuer,
      audience,
      algorithms,
      clockTolerance: 60,
    });
    return { payload: verified.payload };
  } catch (err) {
    return { error: mapVerifyError(err) };
  }
}

async function exchangeCode(
  doc: Discovery,
  cfg: OidcConfig,
  code: string,
  verifier: string,
): Promise<{ access: string; id: string } | { error: OidcErrorCode }> {
  const body = new URLSearchParams({
    grant_type: 'authorization_code',
    code,
    redirect_uri: cfg.redirectUri,
    client_id: cfg.clientId,
    code_verifier: verifier,
    client_secret: cfg.clientSecret,
  });
  let response: Response;
  try {
    response = await fetchJson(
      doc.token_endpoint,
      {
        method: 'POST',
        headers: { 'content-type': 'application/x-www-form-urlencoded', accept: 'application/json' },
        body,
      },
      10_000,
    );
  } catch {
    return { error: 'OIDC_UNAVAILABLE' };
  }
  if (!response.ok) {
    let error = '';
    try {
      error = String(((await response.json()) as { error?: string }).error ?? '');
    } catch {
      error = '';
    }
    if (error === 'invalid_grant' || error === 'access_denied') return { error: 'OIDC_DENIED' };
    return { error: 'OIDC_UNAVAILABLE' };
  }
  const tokens = (await response.json()) as { access_token?: string; id_token?: string };
  if (!tokens.access_token || !tokens.id_token) return { error: 'OIDC_DENIED' };
  return { access: tokens.access_token, id: tokens.id_token };
}

function constraintName(error: unknown): string | undefined {
  let current: unknown = error;
  for (let depth = 0; depth < 5 && current && typeof current === 'object'; depth += 1) {
    if ('code' in current && (current as { code: unknown }).code === '23505' && 'constraint' in current) {
      const name = (current as { constraint: unknown }).constraint;
      if (typeof name === 'string') return name;
    }
    if (!('cause' in current)) return undefined;
    current = (current as { cause: unknown }).cause;
  }
  return undefined;
}

async function userById(id: string): Promise<UserRow | undefined> {
  const [row] = await db.select().from(users).where(eq(users.id, id)).limit(1);
  return row;
}

async function loginIdentity(
  cfg: OidcConfig,
  sub: string,
  claims: JWTPayload,
): Promise<{ user: UserRow } | { error: OidcErrorCode }> {
  const [existing] = await db
    .select()
    .from(oidcIdentities)
    .where(and(eq(oidcIdentities.issuer, cfg.issuer), eq(oidcIdentities.subject, sub)))
    .limit(1);
  if (existing) {
    const user = await userById(existing.userId);
    return user ? { user } : { error: 'OIDC_UNAVAILABLE' };
  }

  const passwordHash = await hashPassword(randomBytes(32).toString('base64url'));
  for (const displayName of displayNameCandidates(
    {
      preferred_username: claims.preferred_username,
      name: claims.name,
      email: claims.email,
    },
    sub,
  )) {
    try {
      const created = await db.transaction(async (tx) => {
        const [again] = await tx
          .select()
          .from(oidcIdentities)
          .where(and(eq(oidcIdentities.issuer, cfg.issuer), eq(oidcIdentities.subject, sub)))
          .limit(1);
        if (again) return { userId: again.userId };
        const [user] = await tx.insert(users).values({ displayName, passwordHash }).returning();
        if (!user) throw new Error('insert user');
        await tx.insert(oidcIdentities).values({ userId: user.id, issuer: cfg.issuer, subject: sub });
        return { user };
      });
      if ('user' in created && created.user) return { user: created.user };
      const user = await userById(created.userId);
      return user ? { user } : { error: 'OIDC_UNAVAILABLE' };
    } catch (error) {
      const constraint = constraintName(error);
      if (constraint === 'users_display_name_uidx') continue;
      if (constraint === 'oidc_identities_issuer_subject_uidx') {
        const [raced] = await db
          .select()
          .from(oidcIdentities)
          .where(and(eq(oidcIdentities.issuer, cfg.issuer), eq(oidcIdentities.subject, sub)))
          .limit(1);
        if (raced) {
          const user = await userById(raced.userId);
          if (user) return { user };
        }
      }
      if (constraint) return { error: 'OIDC_UNAVAILABLE' };
      throw error;
    }
  }
  return { error: 'OIDC_UNAVAILABLE' };
}

async function handoff(user: UserRow): Promise<string> {
  const code = randomBytes(32).toString('base64url');
  await db.insert(oidcHandoffs).values({
    codeHash: hashSecret(code),
    userId: user.id,
    expiresAt: new Date(Date.now() + HANDOFF_TTL_MS),
  });
  return appCallback({ code });
}

export function oidcStatus(): { enabled: boolean } {
  return { enabled: enabledConfig() !== null };
}

export function logOidcStartup(log: FastifyBaseLogger): void {
  const resolved = resolveOidcConfig(config);
  if (resolved.enabled) {
    log.info({ oidc: 'enabled', issuerHost: resolved.config.issuerHost, clientId: resolved.config.clientId });
    return;
  }
  if (resolved.error) log.error({ oidc: 'disabled', missing: resolved.missing });
}

export async function beginOidc(request: FastifyRequest): Promise<string> {
  const cfg = enabledConfig();
  if (!cfg) return appCallback({ error: 'OIDC_UNAVAILABLE' });
  if (!allowStart(request.ip)) return appCallback({ error: 'OIDC_UNAVAILABLE' });
  let doc: Discovery;
  try {
    doc = await discovery(cfg);
  } catch (error) {
    logEnd(request.log, {
      oidcError: 'OIDC_UNAVAILABLE',
      issuerHost: cfg.issuerHost,
      reason: error instanceof Error && error.message === 'issuer_mismatch' ? 'issuer_mismatch' : 'discovery',
    });
    return appCallback({ error: 'OIDC_UNAVAILABLE' });
  }
  const state = randomBytes(32).toString('base64url');
  const nonce = randomBytes(32).toString('base64url');
  const verifier = randomBytes(32).toString('base64url');
  await db.delete(oidcTransactions).where(lt(oidcTransactions.expiresAt, new Date()));
  await db.insert(oidcTransactions).values({
    stateHash: hashSecret(state),
    nonce,
    verifier,
    expiresAt: new Date(Date.now() + TRANSACTION_TTL_SECONDS * 1000),
  });
  return authorizeRequest({
    authorizationEndpoint: doc.authorization_endpoint,
    clientId: cfg.clientId,
    redirectUri: cfg.redirectUri,
    scopes: cfg.scopes,
    state,
    nonce,
    verifier,
  });
}

export async function completeOidc(request: FastifyRequest): Promise<string> {
  const cfg = enabledConfig();
  if (!cfg) return appCallback({ error: 'OIDC_UNAVAILABLE' });
  const query = request.query as { code?: unknown; state?: unknown; error?: unknown };
  const state = typeof query.state === 'string' ? query.state : undefined;
  const [tx] = state
    ? await db
        .delete(oidcTransactions)
        .where(and(eq(oidcTransactions.stateHash, hashSecret(state)), gt(oidcTransactions.expiresAt, new Date())))
        .returning()
    : [];
  const fail = (code: OidcErrorCode) => {
    logEnd(request.log, { oidcError: code, issuerHost: cfg.issuerHost });
    return appCallback({ error: code });
  };
  if (!tx) return fail('OIDC_STATE');
  if (typeof query.error === 'string') return fail('OIDC_DENIED');
  if (typeof query.code !== 'string' || query.code.length === 0 || query.code.length > 2048) return fail('OIDC_DENIED');

  let doc: Discovery;
  try {
    doc = await discovery(cfg);
  } catch {
    return fail('OIDC_UNAVAILABLE');
  }
  const tokens = await exchangeCode(doc, cfg, query.code, tx.verifier);
  if ('error' in tokens) return fail(tokens.error);
  const access = await verifyToken(tokens.access, doc, cfg, cfg.audience);
  if ('error' in access) return fail(access.error);
  const sub = access.payload.sub;
  if (typeof sub !== 'string' || sub.length === 0) return fail('OIDC_SUBJECT');
  if (!audienceIncludes(access.payload.aud, cfg.audience)) return fail('OIDC_AUDIENCE');
  const id = await verifyToken(tokens.id, doc, cfg, cfg.clientId);
  if ('error' in id) return fail(id.error);
  const idError = idTokenAccepts({
    aud: id.payload.aud,
    clientId: cfg.clientId,
    nonce: id.payload.nonce,
    expectedNonce: tx.nonce,
    sub: id.payload.sub,
    accessSub: sub,
  });
  if (idError) return fail(idError);
  const logged = await loginIdentity(cfg, sub, id.payload);
  if ('error' in logged) return fail(logged.error);
  logEnd(request.log, { oidcError: null, issuerHost: cfg.issuerHost });
  return handoff(logged.user);
}

export async function exchangeOidcHandoff(code: string): Promise<LoginResponse> {
  if (!enabledConfig()) throw new AppError(404, 'NOT_FOUND', 'Unified login is not enabled.', null);
  const now = new Date();
  const [row] = await db
    .update(oidcHandoffs)
    .set({ usedAt: now })
    .where(and(eq(oidcHandoffs.codeHash, hashSecret(code)), isNull(oidcHandoffs.usedAt), gt(oidcHandoffs.expiresAt, now)))
    .returning();
  if (!row) throw new AppError(401, 'UNAUTHENTICATED', 'Unified login expired.', null);
  const user = await userById(row.userId);
  if (!user) throw new AppError(401, 'UNAUTHENTICATED', 'Unified login expired.', null);
  return issueSession(user);
}
