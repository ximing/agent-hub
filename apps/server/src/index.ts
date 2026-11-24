import { buildApp } from './app.js';
import { logOidcStartup } from './auth/oidc.service.js';
import { config } from './config.js';

const app = await buildApp();
logOidcStartup(app.log);
await app.listen({ host: config.HOST, port: config.PORT });
