import { stagingObjectKey } from '../storage/keys.js';

/** Only an open session whose deadline has passed is eligible for cleanup. */
export function shouldExpireOpenUpload(state: string, expiresAt: Date, now: Date): boolean {
  return state === 'open' && expiresAt.getTime() <= now.getTime();
}

/**
 * Delete only the canonical staging object for this upload.
 * A mismatched stored key is refused so a published or foreign key cannot be removed.
 */
export function deletableStagingKey(userId: string, uploadId: string, storedKey: string): string | null {
  let expected: string;
  try {
    expected = stagingObjectKey(userId, uploadId);
  } catch {
    return null;
  }
  if (storedKey !== expected || !storedKey.startsWith('staging/')) return null;
  return storedKey;
}
