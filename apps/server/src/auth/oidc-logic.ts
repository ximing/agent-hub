import { createHash, timingSafeEqual } from 'node:crypto';

const REQUIRED = [
  'OIDC_ISSUER',
  'OIDC_CLIENT_ID',
  'OIDC_CLIENT_SECRET',
  'OIDC_REDIRECT_URI',
  'OIDC_AUDIENCE',
  'PUBLIC_ORIGIN',
] as const;

const ASYMMETRIC = [
  'RS256',
  'RS384',
  'RS512',
  'PS256',
  'PS384',
  'PS512',
  'ES256',
  'ES384',
  'ES512',
  'EdDSA',
] as const;

const FORBIDDEN_CLIENTS = new Set(['super-agent-native', 'inwit']);
const FORBIDDEN_AUDIENCES = new Set(['super-agent-api', 'inwit-api']);

export const OIDC_CALLBACK_PATH = '/api/v1/auth/oidc/callback';
export const OIDC_APP_CALLBACK = 'agenthub://oidc/callback';

export const OIDC_ERROR_CODES = [
  'OIDC_STATE',
  'OIDC_DENIED',
  'OIDC_UNAVAILABLE',
  'OIDC_SUBJECT',
  'OIDC_AUDIENCE',
] as const;

export type OidcErrorCode = (typeof OIDC_ERROR_CODES)[number];

export type OidcEnv = {
  NODE_ENV: 'development' | 'test' | 'production';
  PUBLIC_ORIGIN?: string | undefined;
  OIDC_ISSUER?: string | undefined;
  OIDC_CLIENT_ID?: string | undefined;
  OIDC_CLIENT_SECRET?: string | undefined;
  OIDC_REDIRECT_URI?: string | undefined;
  OIDC_AUDIENCE?: string | undefined;
  OIDC_SCOPES?: string | undefined;
};

export type OidcConfig = {
  issuer: string;
  clientId: string;
  clientSecret: string;
  redirectUri: string;
  audience: string;
  scopes: string;
  issuerHost: string;
  publicOrigin: string;
};

export type OidcResolution =
  | { enabled: true; config: OidcConfig }
  | { enabled: false; error: boolean; missing: string[] };

export type OidcNameClaims = {
  preferred_username?: unknown;
  name?: unknown;
  email?: unknown;
};

function filled(value: string | undefined): value is string {
  return typeof value === 'string' && value.trim().length > 0;
}

function httpsUrl(raw: string): URL | null {
  try {
    const url = new URL(raw);
    if (url.protocol !== 'https:' || url.username || url.password || url.search || url.hash) return null;
    return url;
  } catch {
    return null;
  }
}

export function resolveOidcConfig(env: OidcEnv): OidcResolution {
  const values: Record<(typeof REQUIRED)[number], string | undefined> = {
    OIDC_ISSUER: env.OIDC_ISSUER,
    OIDC_CLIENT_ID: env.OIDC_CLIENT_ID,
    OIDC_CLIENT_SECRET: env.OIDC_CLIENT_SECRET,
    OIDC_REDIRECT_URI: env.OIDC_REDIRECT_URI,
    OIDC_AUDIENCE: env.OIDC_AUDIENCE,
    PUBLIC_ORIGIN: env.PUBLIC_ORIGIN,
  };
  const missing = REQUIRED.filter((name) => !filled(values[name]));
  if (missing.length === REQUIRED.length && !filled(env.OIDC_SCOPES)) {
    return { enabled: false, error: false, missing: [] };
  }
  if (missing.length > 0) return { enabled: false, error: true, missing: [...missing] };

  const problems: string[] = [];
  const issuerRaw = values.OIDC_ISSUER!.replace(/\/$/, '');
  const issuerUrl = httpsUrl(issuerRaw);
  if (!issuerUrl) problems.push('OIDC_ISSUER');

  if (FORBIDDEN_CLIENTS.has(values.OIDC_CLIENT_ID ?? '')) problems.push('OIDC_CLIENT_ID');
  if ((values.OIDC_CLIENT_SECRET ?? '').length < 16) problems.push('OIDC_CLIENT_SECRET');
  if (FORBIDDEN_AUDIENCES.has(values.OIDC_AUDIENCE ?? '')) problems.push('OIDC_AUDIENCE');

  let origin: URL | null = null;
  try {
    origin = new URL(values.PUBLIC_ORIGIN!);
  } catch {
    origin = null;
  }
  if (!origin || origin.username || origin.password || origin.search || origin.hash || origin.pathname !== '/') {
    problems.push('PUBLIC_ORIGIN');
  }
  if (env.NODE_ENV === 'production' && origin?.protocol !== 'https:') problems.push('PUBLIC_ORIGIN');

  let redirect: URL | null = null;
  try {
    redirect = new URL(values.OIDC_REDIRECT_URI!);
  } catch {
    redirect = null;
  }
  if (
    !redirect ||
    !origin ||
    redirect.origin !== origin.origin ||
    redirect.pathname !== OIDC_CALLBACK_PATH ||
    redirect.search ||
    redirect.hash ||
    (env.NODE_ENV === 'production' && redirect.protocol !== 'https:')
  ) {
    problems.push('OIDC_REDIRECT_URI');
  }

  let scopes = 'openid profile email';
  if (filled(env.OIDC_SCOPES)) {
    const parts = env.OIDC_SCOPES.trim().split(/\s+/);
    if (
      !parts.includes('openid') ||
      !parts.includes('profile') ||
      !parts.includes('email') ||
      parts.includes('offline_access')
    ) {
      problems.push('OIDC_SCOPES');
    } else {
      scopes = parts.join(' ');
    }
  }

  if (problems.length > 0 || !issuerUrl || !redirect || !origin) {
    return { enabled: false, error: true, missing: [...new Set(problems)] };
  }
  return {
    enabled: true,
    config: {
      issuer: issuerUrl.toString().replace(/\/$/, ''),
      clientId: values.OIDC_CLIENT_ID!,
      clientSecret: values.OIDC_CLIENT_SECRET!,
      redirectUri: redirect.toString(),
      audience: values.OIDC_AUDIENCE!,
      scopes,
      issuerHost: issuerUrl.host,
      publicOrigin: origin.origin,
    },
  };
}

export function allowedAlgs(listed: readonly string[] | undefined): string[] {
  if (!listed || listed.length === 0) return ['RS256'];
  return listed.filter((alg): alg is (typeof ASYMMETRIC)[number] =>
    (ASYMMETRIC as readonly string[]).includes(alg),
  );
}

export function audienceIncludes(aud: unknown, expected: string): boolean {
  if (typeof aud === 'string') return aud === expected;
  return Array.isArray(aud) && aud.some((item) => item === expected);
}

export function stateMatches(expected: string, actual: string | undefined): boolean {
  if (!actual) return false;
  const left = Buffer.from(expected);
  const right = Buffer.from(actual);
  if (left.length !== right.length) return false;
  return timingSafeEqual(left, right);
}

export function codeChallengeS256(verifier: string): string {
  return createHash('sha256').update(verifier).digest('base64url');
}

export function endpointAllowed(endpoint: string, issuer: string): boolean {
  let target: URL;
  let root: URL;
  try {
    target = new URL(endpoint);
    root = new URL(issuer);
  } catch {
    return false;
  }
  if (target.protocol !== 'https:' || target.host !== root.host) return false;
  const base = root.pathname.endsWith('/') ? root.pathname : `${root.pathname}/`;
  return target.pathname === root.pathname || target.pathname.startsWith(base);
}

export function idTokenAccepts(input: {
  aud: unknown;
  clientId: string;
  nonce: unknown;
  expectedNonce: string;
  sub: unknown;
  accessSub: string;
}): OidcErrorCode | null {
  if (!audienceIncludes(input.aud, input.clientId)) return 'OIDC_AUDIENCE';
  if (typeof input.nonce !== 'string' || !stateMatches(input.expectedNonce, input.nonce)) return 'OIDC_STATE';
  if (typeof input.sub !== 'string' || input.sub.length === 0 || input.sub !== input.accessSub) return 'OIDC_SUBJECT';
  return null;
}

export function authorizeRequest(input: {
  authorizationEndpoint: string;
  clientId: string;
  redirectUri: string;
  scopes: string;
  state: string;
  nonce: string;
  verifier: string;
}): string {
  const url = new URL(input.authorizationEndpoint);
  url.searchParams.set('response_type', 'code');
  url.searchParams.set('client_id', input.clientId);
  url.searchParams.set('redirect_uri', input.redirectUri);
  url.searchParams.set('scope', input.scopes);
  url.searchParams.set('state', input.state);
  url.searchParams.set('nonce', input.nonce);
  url.searchParams.set('code_challenge', codeChallengeS256(input.verifier));
  url.searchParams.set('code_challenge_method', 'S256');
  return url.toString();
}

export function appCallback(query: { code?: string; error?: string }): string {
  const url = new URL(OIDC_APP_CALLBACK);
  if (query.code) url.searchParams.set('code', query.code);
  if (query.error) url.searchParams.set('error', callbackError(query.error));
  return url.toString();
}

export function callbackError(code: string): OidcErrorCode {
  return (OIDC_ERROR_CODES as readonly string[]).includes(code) ? (code as OidcErrorCode) : 'OIDC_UNAVAILABLE';
}

function sanitizeDisplayName(value: unknown): string | null {
  if (typeof value !== 'string') return null;
  const cleaned = value.replace(/[\u0000-\u001f]/g, ' ').trim().replace(/\s+/g, ' ');
  if (!cleaned) return null;
  return [...cleaned].slice(0, 200).join('');
}

function emailLocal(value: unknown): string | null {
  if (typeof value !== 'string') return null;
  const local = value.split('@')[0] ?? '';
  return sanitizeDisplayName(local);
}

function withSuffix(name: string, suffix: string): string {
  const extra = `-${suffix}`;
  const room = 200 - extra.length;
  return `${[...name].slice(0, Math.max(room, 1)).join('')}${extra}`;
}

/** Names to try for a new Hub account. Never used to attach an existing password account. */
export function displayNameCandidates(claims: OidcNameClaims, sub: string): string[] {
  const names: string[] = [];
  const push = (value: string | null) => {
    if (value && !names.includes(value)) names.push(value);
  };
  push(sanitizeDisplayName(claims.preferred_username));
  push(sanitizeDisplayName(claims.name));
  push(emailLocal(claims.email));
  push(`user-${createHash('sha256').update(sub).digest('hex').slice(0, 8)}`);
  const suffix = createHash('sha256').update(sub).digest('hex').slice(0, 6);
  for (const name of [...names]) push(withSuffix(name, suffix));
  return names;
}
