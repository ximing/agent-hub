import { installationReadinessSchema } from '@agent-hub/dto';
import { installationReadiness } from './installation-readiness.js';
import { listBindings } from './binding-list.service.js';
import { bindingDeleteGeneration } from './binding-list-logic.js';
import {
  agentProfileSchema,
  beginDeploymentRequestSchema,
  beginDeploymentResponseSchema,
  bindingRequestSchema,
  bindingListQuerySchema,
  bindingManagementPageSchema,
  bindingSchema,
  deploymentPlanSchema,
  deploymentReceiptSchema,
  desiredStateSchema,
  deviceProjectSchema,
  deviceSubscriptionSchema,
  projectPageSchema,
  projectSchema,
  syncPageSchema,
} from '@agent-hub/dto';
import type { FastifyInstance } from 'fastify';
import type { ZodType } from 'zod';
import { requireAuth } from '../auth/authenticate.js';
import { getPrincipal } from '../auth/principal.js';
import { AppError } from '../errors.js';
import { pageWindow, parseBody } from '../http/parse.js';
import { idParamSchema, pageQuerySchema } from '../http/schemas.js';
import { sendDto } from '../http/send.js';
import { hasUnknownKeys } from '../revisions/content.js';
import { readIdempotencyKey } from '../uploads/idempotency.js';
import {
  beginDeployment,
  createBinding,
  createDeploymentPlan,
  createProject,
  listProjects,
  executionProfilesForPlan,
  getBinding,
  getDeploymentPlan,
  getDesiredState,
  getSyncPage,
  patchBinding,
  putAgentProfile,
  putDeviceProject,
  putSubscription,
  recordDeploymentReceipt,
  tombstoneBinding,
} from './deploy.service.js';
import { assertDeploymentExecutable } from './gate.js';
import {
  createDeploymentPlanRequestSchema,
  createProjectRequestSchema,
  patchBindingRequestSchema,
  putAgentProfileRequestSchema,
  putDeviceProjectRequestSchema,
  putSubscriptionRequestSchema,
  syncQuerySchema,
} from './requests.js';

const deviceBindingParams = idParamSchema.extend({ bindingId: idParamSchema.shape.id });
const deviceProfileParams = idParamSchema.extend({ profileId: idParamSchema.shape.id });

export function registerDeployRoutes(app: FastifyInstance): void {
  const pat = requireAuth('pat');

  app.get('/api/v1/projects', { preHandler: pat }, async (request, reply) => {
    const query = parseBody(pageQuerySchema, request.query);
    sendDto(reply, 200, projectPageSchema, await listProjects(getPrincipal(request).userId, pageWindow(query)));
  });

  app.get('/api/v1/installation-readiness', { preHandler: pat }, async (_request, reply) => {
    reply.header('Cache-Control', 'no-store');
    sendDto(reply, 200, installationReadinessSchema, installationReadiness());
  });

  app.post('/api/v1/projects', { preHandler: pat }, async (request, reply) => {
    const body = parseRequest(createProjectRequestSchema, request.body);
    sendDto(reply, 201, projectSchema, await createProject(getPrincipal(request).userId, body));
  });

  app.put('/api/v1/device-projects/:id', { preHandler: pat }, async (request, reply) => {
    const params = parseBody(idParamSchema, request.params);
    const body = parseRequest(putDeviceProjectRequestSchema, request.body);
    sendDto(reply, 200, deviceProjectSchema, await putDeviceProject(getPrincipal(request).userId, params.id, body));
  });

  app.get('/api/v1/bindings', { preHandler: pat }, async (request, reply) => {
    const query = parseBody(bindingListQuerySchema, request.query);
    sendDto(reply, 200, bindingManagementPageSchema, await listBindings(getPrincipal(request).userId, query));
  });

  app.post('/api/v1/bindings', { preHandler: pat }, async (request, reply) => {
    const body = parseRequest(bindingRequestSchema, request.body);
    sendDto(reply, 201, bindingSchema, await createBinding(getPrincipal(request).userId, body, readIdempotencyKey(request.headers['idempotency-key'])));
  });

  app.get('/api/v1/bindings/:id', { preHandler: pat }, async (request, reply) => {
    const params = parseBody(idParamSchema, request.params);
    sendDto(reply, 200, bindingSchema, await getBinding(getPrincipal(request).userId, params.id));
  });

  app.patch('/api/v1/bindings/:id', { preHandler: pat }, async (request, reply) => {
    const params = parseBody(idParamSchema, request.params);
    const body = parseRequest(patchBindingRequestSchema, request.body);
    sendDto(reply, 200, bindingSchema, await patchBinding(getPrincipal(request).userId, params.id, body));
  });

  app.delete('/api/v1/bindings/:id', { preHandler: pat }, async (request, reply) => {
    const params = parseBody(idParamSchema, request.params);
    sendDto(reply, 200, bindingSchema, await tombstoneBinding(getPrincipal(request).userId, params.id, bindingDeleteGeneration(request.headers['if-match'])));
  });

  app.put('/api/v1/devices/:id/subscriptions/:bindingId', { preHandler: pat }, async (request, reply) => {
    const params = parseBody(deviceBindingParams, request.params);
    const body = parseRequest(putSubscriptionRequestSchema, request.body);
    sendDto(
      reply,
      200,
      deviceSubscriptionSchema,
      await putSubscription(getPrincipal(request).userId, params.id, params.bindingId, body),
    );
  });

  app.put('/api/v1/devices/:id/agent-profiles/:profileId', { preHandler: pat }, async (request, reply) => {
    const params = parseBody(deviceProfileParams, request.params);
    const body = parseRequest(putAgentProfileRequestSchema, request.body);
    sendDto(
      reply,
      200,
      agentProfileSchema,
      await putAgentProfile(getPrincipal(request).userId, params.id, params.profileId, body),
    );
  });

  app.post('/api/v1/deployment-plans', { preHandler: pat }, async (request, reply) => {
    const body = parseRequest(createDeploymentPlanRequestSchema, request.body);
    sendDto(reply, 201, deploymentPlanSchema, await createDeploymentPlan(getPrincipal(request).userId, body));
  });

  app.get('/api/v1/deployment-plans/:id', { preHandler: pat }, async (request, reply) => {
    const params = parseBody(idParamSchema, request.params);
    sendDto(reply, 200, deploymentPlanSchema, await getDeploymentPlan(getPrincipal(request).userId, params.id));
  });

  app.post('/api/v1/deployment-plans/:id/begin', { preHandler: pat }, async (request, reply) => {
    const params = parseBody(idParamSchema, request.params);
    const body = parseRequest(beginDeploymentRequestSchema, request.body);
    const idempotencyKey = requiredIdempotencyKey(request.headers['idempotency-key']);
    const profiles = await executionProfilesForPlan(getPrincipal(request).userId, params.id);
    // Closed compiler profiles never receive an attempt that would authorize a disk write.
    assertDeploymentExecutable(profiles);
    sendDto(
      reply,
      200,
      beginDeploymentResponseSchema,
      await beginDeployment(getPrincipal(request).userId, params.id, body, idempotencyKey),
    );
  });

  app.post('/api/v1/deployments/:id/receipts', { preHandler: pat }, async (request, reply) => {
    const params = parseBody(idParamSchema, request.params);
    const body = parseRequest(deploymentReceiptSchema, request.body);
    const idempotencyKey = requiredIdempotencyKey(request.headers['idempotency-key']);
    sendDto(
      reply,
      201,
      deploymentReceiptSchema,
      await recordDeploymentReceipt(getPrincipal(request).userId, params.id, body, idempotencyKey),
    );
  });

  app.get('/api/v1/devices/:id/desired-state', { preHandler: pat }, async (request, reply) => {
    const params = parseBody(idParamSchema, request.params);
    sendDto(reply, 200, desiredStateSchema, await getDesiredState(getPrincipal(request).userId, params.id));
  });

  app.get('/api/v1/sync', { preHandler: pat }, async (request, reply) => {
    const query = parseRequest(syncQuerySchema, request.query);
    sendDto(reply, 200, syncPageSchema, await getSyncPage(getPrincipal(request).userId, query.since));
  });
}

function requiredIdempotencyKey(value: string | string[] | undefined): string {
  const key = readIdempotencyKey(value);
  if (key === null) {
    throw new AppError(400, 'VALIDATION', 'Request validation failed.', [
      { path: ['Idempotency-Key'], message: 'Idempotency-Key is required' },
    ]);
  }
  return key;
}

function parseRequest<T>(schema: ZodType<T>, value: unknown): T {
  const parsed = parseBody(schema, value);
  if (hasUnknownKeys(value, parsed)) {
    throw new AppError(400, 'VALIDATION', 'Request validation failed.', [{ path: [], message: 'Unrecognized key' }]);
  }
  return parsed;
}
