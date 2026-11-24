import { config as loadEnv } from 'dotenv';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { z } from 'zod';
import { assertDatabaseAllowed, assertStorageBucket } from './db/guard.js';

const serverRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');

// Test runs load only .env.test. Falling back to .env would mix environments.
loadEnv({
  path:
    process.env.NODE_ENV === 'test'
      ? [path.join(serverRoot, '.env.test')]
      : [path.join(serverRoot, `.env.${process.env.NODE_ENV ?? 'development'}`), path.join(serverRoot, '.env')],
});

process.env.PGGSSENCMODE ??= 'disable';

const boolEnum = z.enum(['true', 'false']).transform((value) => value === 'true');
const blankToUndef = (value: unknown) => (typeof value === 'string' && value.trim() === '' ? undefined : value);

const envSchema = z.object({
  NODE_ENV: z.enum(['development', 'test', 'production']).default('development'),
  HOST: z.string().min(1).default('127.0.0.1'),
  PORT: z.coerce.number().int().positive().default(3040),
  LOG_LEVEL: z.enum(['fatal', 'error', 'warn', 'info', 'debug', 'trace', 'silent']).default('info'),
  PG_HOST: z.string().min(1),
  PG_PORT: z.coerce.number().int().positive().default(5432),
  PG_USER: z.string().min(1),
  PG_PASSWORD: z.string().min(1),
  PG_DATABASE: z.string().min(1),
  PG_SSL: z.preprocess(blankToUndef, boolEnum.default('false')),
  SESSION_TTL_SECONDS: z.coerce.number().int().positive().max(3600).default(900),
  ATTACHMENT_S3_ENDPOINT: z.string().url(),
  ATTACHMENT_S3_REGION: z.string().min(1),
  ATTACHMENT_S3_BUCKET: z.string().min(1),
  ATTACHMENT_S3_ACCESS_KEY_ID: z.string().min(1),
  ATTACHMENT_S3_SECRET_ACCESS_KEY: z.string().min(1),
  ATTACHMENT_S3_FORCE_PATH_STYLE: z.preprocess(blankToUndef, boolEnum.optional()),
  // Development only. Production ignores this and keeps every profile closed.
  LOCAL_DEBUG: z.preprocess(blankToUndef, boolEnum.default('false')),
  PUBLIC_ORIGIN: z.preprocess(blankToUndef, z.string().optional()),
  OIDC_ISSUER: z.preprocess(blankToUndef, z.string().optional()),
  OIDC_CLIENT_ID: z.preprocess(blankToUndef, z.string().optional()),
  OIDC_CLIENT_SECRET: z.preprocess(blankToUndef, z.string().optional()),
  OIDC_REDIRECT_URI: z.preprocess(blankToUndef, z.string().optional()),
  OIDC_AUDIENCE: z.preprocess(blankToUndef, z.string().optional()),
  OIDC_SCOPES: z.preprocess(blankToUndef, z.string().optional()),
});

const parsed = envSchema.parse(process.env);
assertDatabaseAllowed(
  {
    host: parsed.PG_HOST,
    port: parsed.PG_PORT,
    user: parsed.PG_USER,
    database: parsed.PG_DATABASE,
  },
  parsed.NODE_ENV,
);
assertStorageBucket(parsed.ATTACHMENT_S3_BUCKET, parsed.NODE_ENV);

export const config = parsed;
export type Config = typeof config;
