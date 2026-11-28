import type { ErrorCode, LogicalRoot, SupportStatus } from '@agent-hub/dto';

/** Capability gate. `enabled` is true for a runtime-verified native skill, or a directory-adopted skill whose client was not run. */
export interface DeploymentDecision {
  readonly product: string;
  readonly assetKind: string;
  readonly enabled: boolean;
  readonly support: SupportStatus;
  readonly runtimeVerified: boolean;
  readonly profileVersion: string | null;
  readonly reason: string;
}

export interface CompileRequest {
  readonly product: string;
  readonly assetKind: string;
  readonly scope: string;
  readonly slug: string;
  readonly content: unknown;
}

export interface Diagnostic {
  readonly code: ErrorCode;
  readonly support: SupportStatus;
  readonly message: string;
}

/** Regular file bytes. Symlinks and skills.json are not compiler outputs. */
export interface CompiledFile {
  readonly nodeKind: 'file';
  readonly logicalRoot: LogicalRoot;
  readonly relativePath: string;
  readonly packagePath: string;
  readonly mediaType: string;
  readonly executable: boolean;
  readonly byteLength: number;
  readonly text: string;
}

export interface CompileResult {
  readonly purpose: 'deployment' | 'fixture-shape';
  readonly adapterVersion: '2026-11-22';
  /** Mirrors `deploymentEnabled`. Fixture-shaped output does not enable deployment by itself. */
  readonly gateEnabled: boolean;
  /** True only for an enabled native or native_limited deployment that produced files and no diagnostics. */
  readonly deployable: boolean;
  readonly files: readonly CompiledFile[];
  readonly diagnostics: readonly Diagnostic[];
}
