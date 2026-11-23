import { deploymentEnabled } from '@agent-hub/compiler';
import type { JsonValue } from '@agent-hub/dto';
import { config } from '../config.js';
import { AppError } from '../errors.js';

export function localDebugDeployment(): boolean {
  return config.NODE_ENV === 'development' && config.LOCAL_DEBUG;
}

export interface ExecutionProfile {
  product: string;
  assetKind: string;
}

/**
 * HTTP begin calls this before inserting an attempt.
 * A closed profile returns PRECONDITION_FAILED and does not authorize a disk write.
 * Pure planning does not call deploymentEnabled.
 */
export function assertDeploymentExecutable(profiles: readonly ExecutionProfile[]): void {
  if (localDebugDeployment()) return;
  if (profiles.length === 0) {
    throw new AppError(409, 'PRECONDITION_FAILED', 'Deployment is disabled for this profile.', null);
  }
  for (const profile of profiles) {
    const decision = deploymentEnabled(profile.product, profile.assetKind);
    if (!decision.enabled) {
      const details: JsonValue = {
        product: decision.product,
        assetKind: decision.assetKind,
        enabled: false,
      };
      throw new AppError(409, 'PRECONDITION_FAILED', 'Deployment is disabled for this profile.', details);
    }
  }
}

export function readExecutionProfiles(value: unknown): ExecutionProfile[] {
  if (!Array.isArray(value)) return [];
  const profiles: ExecutionProfile[] = [];
  for (const item of value) {
    if (item === null || typeof item !== 'object') continue;
    const product = 'product' in item && typeof item.product === 'string' ? item.product : '';
    const assetKind = 'assetKind' in item && typeof item.assetKind === 'string' ? item.assetKind : '';
    if (product.length > 0 && assetKind.length > 0) profiles.push({ product, assetKind });
  }
  return profiles;
}
