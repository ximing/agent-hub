import { describe, expect, it } from 'vitest';
import {
  appCallback,
  authorizeRequest,
  displayNameCandidates,
  idTokenAccepts,
  resolveOidcConfig,
  type OidcEnv,
} from './oidc-logic.js';

const ready: OidcEnv = {
  NODE_ENV: 'production',
  PUBLIC_ORIGIN: 'https://hub.aimo.plus',
  OIDC_ISSUER: 'https://super-agent-auth.aimo.plus/realms/aimo-plus-prod',
  OIDC_CLIENT_ID: 'agent-hub',
  OIDC_CLIENT_SECRET: '0123456789abcdef',
  OIDC_REDIRECT_URI: 'https://hub.aimo.plus/api/v1/auth/oidc/callback',
  OIDC_AUDIENCE: 'agent-hub-api',
};

describe('resolveOidcConfig', () => {
  it('stays disabled when every oidc variable is empty', () => {
    expect(resolveOidcConfig({ NODE_ENV: 'test' })).toEqual({ enabled: false, error: false, missing: [] });
  });

  it('accepts the hub client on the public origin', () => {
    const resolved = resolveOidcConfig(ready);
    expect(resolved.enabled).toBe(true);
    if (!resolved.enabled) return;
    expect(resolved.config.clientId).toBe('agent-hub');
    expect(resolved.config.audience).toBe('agent-hub-api');
    expect(resolved.config.redirectUri).toBe(ready.OIDC_REDIRECT_URI);
  });

  it('rejects another product client, a partial config, and a mismatched redirect', () => {
    expect(resolveOidcConfig({ ...ready, OIDC_CLIENT_ID: 'inwit' }).enabled).toBe(false);
    expect(resolveOidcConfig({ ...ready, OIDC_AUDIENCE: 'inwit-api' }).enabled).toBe(false);
    expect(resolveOidcConfig({ ...ready, OIDC_CLIENT_ID: 'super-agent-native' }).enabled).toBe(false);
    expect(resolveOidcConfig({ NODE_ENV: 'production', OIDC_ISSUER: ready.OIDC_ISSUER }).enabled).toBe(false);
    expect(
      resolveOidcConfig({
        ...ready,
        OIDC_REDIRECT_URI: 'https://hub.aimo.plus/api/auth/oidc/callback',
      }).enabled,
    ).toBe(false);
  });
});

describe('oidc login helpers', () => {
  it('builds an authorization-code request with S256', () => {
    const url = new URL(
      authorizeRequest({
        authorizationEndpoint: 'https://super-agent-auth.aimo.plus/realms/aimo-plus-prod/protocol/openid-connect/auth',
        clientId: 'agent-hub',
        redirectUri: ready.OIDC_REDIRECT_URI ?? '',
        scopes: 'openid profile email',
        state: 'state',
        nonce: 'nonce',
        verifier: 'verifier',
      }),
    );
    expect(url.searchParams.get('response_type')).toBe('code');
    expect(url.searchParams.get('code_challenge_method')).toBe('S256');
    expect(url.searchParams.get('code_challenge')).toBeTruthy();
    expect(url.searchParams.get('client_id')).toBe('agent-hub');
  });

  it('returns the app scheme without copying an unknown error', () => {
    expect(appCallback({ code: 'abc' })).toBe('agenthub://oidc/callback?code=abc');
    expect(appCallback({ error: 'OIDC_DENIED' })).toBe('agenthub://oidc/callback?error=OIDC_DENIED');
    expect(appCallback({ error: 'access_denied' })).toBe('agenthub://oidc/callback?error=OIDC_UNAVAILABLE');
  });

  it('keeps a colliding display name from being the only candidate', () => {
    const names = displayNameCandidates({ preferred_username: 'agent-hub', email: 'person@example.com' }, 'subject-1');
    expect(names[0]).toBe('agent-hub');
    expect(names.some((name) => name !== 'agent-hub')).toBe(true);
  });

  it('rejects an id token whose nonce or subject does not match', () => {
    expect(
      idTokenAccepts({
        aud: 'agent-hub',
        clientId: 'agent-hub',
        nonce: 'nonce',
        expectedNonce: 'nonce',
        sub: 'user',
        accessSub: 'user',
      }),
    ).toBeNull();
    expect(
      idTokenAccepts({
        aud: 'agent-hub',
        clientId: 'agent-hub',
        nonce: 'other',
        expectedNonce: 'nonce',
        sub: 'user',
        accessSub: 'user',
      }),
    ).toBe('OIDC_STATE');
  });
});
