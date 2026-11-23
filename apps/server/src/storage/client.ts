import { DeleteObjectCommand, GetObjectCommand, ListObjectsV2Command, PutObjectCommand, S3Client } from '@aws-sdk/client-s3';
import { getSignedUrl } from '@aws-sdk/s3-request-presigner';
import { config } from '../config.js';
import { assertImmutableAccountKey, assertPublishedKey, assertReadableKey, assertStagingKey } from './keys.js';

const BUNDLE_CONTENT_TYPE = 'application/octet-stream';

type StorageConfig = {
  endpoint: string;
  region: string;
  bucket: string;
  accessKey: string;
  secretKey: string;
  forcePathStyle: boolean;
};

let cached: { cfg: StorageConfig; client: S3Client } | null = null;

function storageConfig(): StorageConfig {
  return {
    endpoint: config.ATTACHMENT_S3_ENDPOINT,
    region: config.ATTACHMENT_S3_REGION,
    bucket: config.ATTACHMENT_S3_BUCKET,
    accessKey: config.ATTACHMENT_S3_ACCESS_KEY_ID,
    secretKey: config.ATTACHMENT_S3_SECRET_ACCESS_KEY,
    forcePathStyle: config.ATTACHMENT_S3_FORCE_PATH_STYLE ?? true,
  };
}

function clientFor(): { cfg: StorageConfig; client: S3Client } {
  const cfg = storageConfig();
  if (
    cached &&
    cached.cfg.endpoint === cfg.endpoint &&
    cached.cfg.region === cfg.region &&
    cached.cfg.bucket === cfg.bucket &&
    cached.cfg.accessKey === cfg.accessKey &&
    cached.cfg.secretKey === cfg.secretKey &&
    cached.cfg.forcePathStyle === cfg.forcePathStyle
  ) {
    return cached;
  }
  const client = new S3Client({
    region: cfg.region,
    endpoint: cfg.endpoint,
    forcePathStyle: cfg.forcePathStyle,
    credentials: {
      accessKeyId: cfg.accessKey,
      secretAccessKey: cfg.secretKey,
    },
    requestChecksumCalculation: 'WHEN_REQUIRED',
    responseChecksumValidation: 'WHEN_REQUIRED',
  });
  cached = { cfg, client };
  return cached;
}

function missingObject(error: unknown): boolean {
  if (typeof error !== 'object' || error === null) return false;
  const name = 'name' in error ? String(error.name) : '';
  const metadata =
    '$metadata' in error ? (error as { $metadata?: { httpStatusCode?: number } }).$metadata : undefined;
  return name === 'NotFound' || name === 'NoSuchKey' || metadata?.httpStatusCode === 404;
}

export async function presignPut(key: string, ttlSec: number): Promise<string> {
  assertStagingKey(key);
  const { cfg, client } = clientFor();
  return getSignedUrl(
    client,
    new PutObjectCommand({
      Bucket: cfg.bucket,
      Key: key,
      ContentType: BUNDLE_CONTENT_TYPE,
    }),
    { expiresIn: ttlSec },
  );
}

export async function presignGet(key: string, ttlSec: number): Promise<string> {
  assertImmutableAccountKey(key);
  const { cfg, client } = clientFor();
  return getSignedUrl(client, new GetObjectCommand({ Bucket: cfg.bucket, Key: key }), { expiresIn: ttlSec });
}

export async function readObject(key: string): Promise<Buffer | null> {
  assertReadableKey(key);
  const { cfg, client } = clientFor();
  try {
    const response = await client.send(new GetObjectCommand({ Bucket: cfg.bucket, Key: key }));
    if (!response.Body) return null;
    return Buffer.from(await response.Body.transformToByteArray());
  } catch (error) {
    if (missingObject(error)) return null;
    throw error;
  }
}

/** Writes an already verified buffer. Callers must not copy a mutable staging key. */
export async function putVerifiedObject(key: string, body: Buffer): Promise<void> {
  assertImmutableAccountKey(key);
  const { cfg, client } = clientFor();
  await client.send(
    new PutObjectCommand({
      Bucket: cfg.bucket,
      Key: key,
      Body: body,
      ContentType: BUNDLE_CONTENT_TYPE,
    }),
  );
}

export async function deleteObject(key: string): Promise<void> {
  assertReadableKey(key);
  const { cfg, client } = clientFor();
  await client.send(new DeleteObjectCommand({ Bucket: cfg.bucket, Key: key }));
}

export async function listObjectKeys(prefix: string): Promise<string[]> {
  if (prefix.includes('..') || (!prefix.startsWith('staging/') && !prefix.startsWith('accounts/'))) {
    throw new Error('Refusing to list outside staging or account prefixes');
  }
  const { cfg, client } = clientFor();
  const keys: string[] = [];
  let token: string | undefined;
  do {
    const listed = await client.send(
      new ListObjectsV2Command({
        Bucket: cfg.bucket,
        Prefix: prefix,
        ...(token !== undefined ? { ContinuationToken: token } : {}),
      }),
    );
    for (const entry of listed.Contents ?? []) {
      if (entry.Key) keys.push(entry.Key);
    }
    token = listed.IsTruncated ? listed.NextContinuationToken : undefined;
  } while (token);
  return keys;
}
