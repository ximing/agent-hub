const UUID = '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}';
const STAGING_KEY = new RegExp(`^staging/${UUID}/${UUID}/source\\.bundle$`);
const PUBLISHED_KEY = new RegExp(`^accounts/${UUID}/revisions/${UUID}/source\\.bundle$`);
const ARTIFACT_KEY = new RegExp(`^accounts/${UUID}/revisions/${UUID}/artifacts/[0-9a-f]{64}\\.bundle$`);

export function stagingObjectKey(userId: string, uploadId: string): string {
  return assertStagingKey(`staging/${userId}/${uploadId}/source.bundle`);
}

export function publishedObjectKey(userId: string, revisionId: string): string {
  return assertPublishedKey(`accounts/${userId}/revisions/${revisionId}/source.bundle`);
}

export function assertStagingKey(key: string): string {
  if (!STAGING_KEY.test(key)) throw new Error('Refusing a staging key outside staging/<account>/<upload-id>/');
  return key;
}

export function assertPublishedKey(key: string): string {
  if (!PUBLISHED_KEY.test(key)) throw new Error('Refusing an object key outside accounts/<id>/revisions/<revision-id>/');
  return key;
}

export function assertImmutableAccountKey(key: string): string {
  if (PUBLISHED_KEY.test(key) || ARTIFACT_KEY.test(key)) return key;
  throw new Error('Refusing an object key outside a published source or artifact bundle');
}

export function assertReadableKey(key: string): string {
  if (STAGING_KEY.test(key)) return key;
  if (PUBLISHED_KEY.test(key) || ARTIFACT_KEY.test(key)) return key;
  throw new Error('Refusing an object key outside staging or published revisions');
}
