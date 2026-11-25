import { installationReadinessSchema } from './installation.js';
import { bindingManagementItemSchema, bindingManagementPageSchema } from './binding-management.js';
import { z } from 'zod';
import { artifactDownloadTicketSchema } from './artifact-download.js';
import {
  beginDeploymentRequestSchema,
  beginDeploymentResponseSchema,
  deploymentPlanSchema,
  deploymentReceiptSchema,
  desiredStateSchema,
  ownershipBaselineSummarySchema,
  semanticGapDiagnosticSchema,
  syncPageSchema,
  transactionPreimageSummarySchema,
} from './deployment.js';
import { cliEnvelopeSchema, httpErrorBodySchema } from './errors.js';
import { cursorSchema, generationSchema, idSchema, isoDateTimeSchema, sha256HexSchema } from './primitives.js';
import {
  accessTokenSchema,
  accountSchema,
  agentProfileSchema,
  artifactSchema,
  assetPageSchema,
  assetSchema,
  bindingRequestSchema,
  bindingSchema,
  deviceProjectSchema,
  deviceSchema,
  deviceSubscriptionSchema,
  issueAccessTokenRequestSchema,
  issueAccessTokenResponseSchema,
  jobSchema,
  meSchema,
  projectPageSchema,
  projectSchema,
  revokeAccessTokenResponseSchema,
  revisionSchema,
  uploadSessionSchema,
} from './resources.js';
import {
  commandContentRequestSchema,
  commandContentSchema,
  promptContentSchema,
  ruleContentRequestSchema,
  ruleContentSchema,
  skillContentRequestSchema,
  skillContentSchema,
} from './content.js';

export const contractSchemas = {
  Id: idSchema,
  Generation: generationSchema,
  Cursor: cursorSchema,
  IsoDateTime: isoDateTimeSchema,
  Sha256Hex: sha256HexSchema,
  AssetPage: assetPageSchema,
  HttpErrorBody: httpErrorBodySchema,
  CliEnvelope: cliEnvelopeSchema,
  Account: accountSchema,
  Me: meSchema,
  AccessToken: accessTokenSchema,
  IssueAccessTokenRequest: issueAccessTokenRequestSchema,
  IssueAccessTokenResponse: issueAccessTokenResponseSchema,
  RevokeAccessTokenResponse: revokeAccessTokenResponseSchema,
  Asset: assetSchema,
  CommandContent: commandContentSchema,
  CommandContentRequest: commandContentRequestSchema,
  SkillContent: skillContentSchema,
  SkillContentRequest: skillContentRequestSchema,
  PromptContent: promptContentSchema,
  RuleContent: ruleContentSchema,
  RuleContentRequest: ruleContentRequestSchema,
  Revision: revisionSchema,
  UploadSession: uploadSessionSchema,
  Project: projectSchema,
  ProjectPage: projectPageSchema,
  Device: deviceSchema,
  DeviceProject: deviceProjectSchema,
  Binding: bindingSchema,
  BindingManagementItem: bindingManagementItemSchema,
  BindingManagementPage: bindingManagementPageSchema,
  BindingRequest: bindingRequestSchema,
  DeviceSubscription: deviceSubscriptionSchema,
  AgentProfile: agentProfileSchema,
  Artifact: artifactSchema,
  ArtifactDownloadTicket: artifactDownloadTicketSchema,
  InstallationReadiness: installationReadinessSchema,
  DeploymentPlan: deploymentPlanSchema,
  BeginDeploymentRequest: beginDeploymentRequestSchema,
  BeginDeploymentResponse: beginDeploymentResponseSchema,
  DeploymentReceipt: deploymentReceiptSchema,
  DesiredState: desiredStateSchema,
  SyncPage: syncPageSchema,
  Job: jobSchema,
  SemanticGapDiagnostic: semanticGapDiagnosticSchema,
  OwnershipBaselineSummary: ownershipBaselineSummarySchema,
  TransactionPreimageSummary: transactionPreimageSummarySchema,
} as const;

export type ContractSchemaName = keyof typeof contractSchemas;

export function contractSchema(name: string): z.ZodTypeAny | undefined {
  if (Object.prototype.hasOwnProperty.call(contractSchemas, name)) {
    return contractSchemas[name as ContractSchemaName];
  }
  return undefined;
}

export function parseContract(name: string, value: unknown): z.SafeParseReturnType<unknown, unknown> {
  const schema = contractSchema(name);
  if (!schema) {
    throw new Error(`Unknown contract schema: ${name}`);
  }
  return schema.safeParse(value);
}
