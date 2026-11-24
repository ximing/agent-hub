import Fastify, { type FastifyInstance, type FastifyServerOptions } from 'fastify';
import { registerAssetRoutes } from './assets/asset.routes.js';
import { registerAuthRoutes } from './auth/auth.routes.js';
import { registerOidcRoutes } from './auth/oidc.routes.js';
import { config } from './config.js';
import { databaseReady } from './db/ready.js';
import { registerDeployRoutes } from './deploy/deploy.routes.js';
import { registerDeviceRoutes } from './devices/device.routes.js';
import { registerJobRoutes } from './jobs/job.routes.js';
import { registerErrorHandler } from './plugins/error-handler.js';
import { registerArtifactRoutes } from './revisions/artifact.routes.js';
import { registerRevisionRoutes } from './revisions/revision.routes.js';
import { registerUploadRoutes } from './uploads/upload.routes.js';

export interface BuildAppOptions {
  logger?: FastifyServerOptions['logger'];
}

export function loggerOptions(level: string, stream?: NodeJS.WritableStream): NonNullable<FastifyServerOptions['logger']> {
  const url = (value: string): string => value.split('?')[0] ?? value;
  const base = {
    level,
    serializers: {
      req(request: { method: string; url: string }) {
        return { method: request.method, url: url(request.url) };
      },
    },
    redact: ['req.headers.authorization', 'req.headers.cookie'],
  };
  if (!stream) return base as NonNullable<FastifyServerOptions['logger']>;
  return { ...base, stream } as NonNullable<FastifyServerOptions['logger']>;
}

export async function buildApp(options: BuildAppOptions = {}): Promise<FastifyInstance> {
  const logger =
    options.logger !== undefined
      ? options.logger
      : config.LOG_LEVEL === 'silent'
        ? false
        : loggerOptions(config.LOG_LEVEL);
  const app: FastifyInstance = Fastify({
    logger,
    requestIdHeader: 'x-request-id',
    bodyLimit: 1_048_576,
  });

  registerErrorHandler(app);

  app.get('/health', async () => ({ ok: true }));

  app.get('/health/ready', async (_request, reply) => {
    try {
      const ready = await databaseReady();
      if (!ready) return reply.status(503).send({ ok: false });
      return { ok: true };
    } catch {
      return reply.status(503).send({ ok: false });
    }
  });

  registerAuthRoutes(app);
  registerOidcRoutes(app);
  registerDeviceRoutes(app);
  registerDeployRoutes(app);
  registerAssetRoutes(app);
  registerRevisionRoutes(app);
  registerArtifactRoutes(app);
  registerUploadRoutes(app);
  registerJobRoutes(app);
  return app;
}
