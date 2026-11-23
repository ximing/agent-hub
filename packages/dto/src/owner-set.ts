import { createHash } from 'node:crypto';
import { z } from 'zod';
import { generationSchema, idSchema, sha256HexSchema } from './primitives.js';

export const ownerSetMemberSchema = z.object({
  ownerId: idSchema,
  generation: generationSchema,
  resolvedRevisionId: idSchema,
  digest: sha256HexSchema,
  semantics: z.string().min(1),
});
export type OwnerSetMember = z.infer<typeof ownerSetMemberSchema>;

/**
 * Canonical line is a JSON array:
 * [ownerId, generation, resolvedRevisionId, digest, semantics].
 * Lines are sorted as UTF-16 strings and joined with LF. The digest is lowercase SHA-256.
 */
export function canonicalOwnerSetDocument(members: readonly OwnerSetMember[]): string {
  const lines = members.map((member) =>
    JSON.stringify([
      member.ownerId,
      member.generation,
      member.resolvedRevisionId,
      member.digest,
      member.semantics,
    ]),
  );
  lines.sort();
  return lines.join('\n');
}

export function canonicalOwnerSetDigest(members: readonly OwnerSetMember[]): string {
  return createHash('sha256').update(canonicalOwnerSetDocument(members), 'utf8').digest('hex');
}
