import { AppError } from '../errors.js';

export function assertHostedContent(asset: { storageMode: string }): void {
  if (asset.storageMode === 'externalReference') {
    throw new AppError(400, 'EXTERNAL_REFERENCE_NO_CONTENT', 'External references cannot store content on the server.');
  }
}

export function assertServerInstallable(asset: { storageMode: string }): void {
  if (asset.storageMode === 'externalReference') {
    throw new AppError(400, 'EXTERNAL_REFERENCE_LOCAL_INSTALL_ONLY', 'External references can only be installed locally.');
  }
}
