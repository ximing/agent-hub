import { z } from 'zod';
import { idSchema, isoDateTimeSchema, sha256HexSchema } from './primitives.js';

/** Exact immutable artifact identity; this is a content digest, not an envelope wire hash. */
export const artifactDownloadTicketSchema = z.object({
  artifactId: idSchema,
  revisionId: idSchema,
  url: z.string().url().regex(/^https?:\/\/[^/?#@\s]+(?:[/?][^#]*)?$/i),
  digest: sha256HexSchema,
  expiresAt: isoDateTimeSchema,
}).strict();

export type ArtifactDownloadTicket = z.infer<typeof artifactDownloadTicketSchema>;
