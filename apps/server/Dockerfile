# Node 22.22.1 matches .node-version. pnpm is pinned to the workspace packageManager.
FROM node:22.22.1-bookworm-slim AS base
RUN corepack enable && corepack prepare pnpm@10.30.3 --activate
WORKDIR /app

FROM base AS deps
RUN apt-get update && apt-get install -y --no-install-recommends python3 make g++ \
  && rm -rf /var/lib/apt/lists/*
COPY package.json pnpm-workspace.yaml pnpm-lock.yaml ./
COPY packages/dto/package.json packages/dto/
COPY packages/compiler/package.json packages/compiler/
COPY apps/server/package.json apps/server/
RUN pnpm install --frozen-lockfile --filter=@agent-hub/server...

FROM deps AS build
COPY tsconfig.base.json ./
COPY packages/dto packages/dto
COPY packages/compiler packages/compiler
COPY apps/server apps/server
RUN pnpm --filter @agent-hub/dto build \
 && pnpm --filter @agent-hub/compiler build \
 && pnpm --filter @agent-hub/server build

FROM base AS prod-deps
RUN apt-get update && apt-get install -y --no-install-recommends python3 make g++ \
  && rm -rf /var/lib/apt/lists/*
COPY package.json pnpm-workspace.yaml pnpm-lock.yaml ./
COPY packages/dto/package.json packages/dto/
COPY packages/compiler/package.json packages/compiler/
COPY apps/server/package.json apps/server/
RUN pnpm install --frozen-lockfile --prod --filter=@agent-hub/server...

FROM base AS runtime
ENV NODE_ENV=production
WORKDIR /app
COPY --from=prod-deps /app/package.json /app/pnpm-workspace.yaml ./
COPY --from=prod-deps /app/node_modules ./node_modules
COPY --from=prod-deps /app/packages/dto ./packages/dto
COPY --from=prod-deps /app/packages/compiler ./packages/compiler
COPY --from=prod-deps /app/apps/server/package.json ./apps/server/package.json
COPY --from=prod-deps /app/apps/server/node_modules ./apps/server/node_modules
COPY --from=build /app/packages/dto/dist ./packages/dto/dist
COPY --from=build /app/packages/compiler/dist ./packages/compiler/dist
COPY --from=build /app/apps/server/dist ./apps/server/dist
COPY --from=build /app/apps/server/drizzle ./apps/server/drizzle
WORKDIR /app/apps/server
EXPOSE 3040
# Same image. migrate: node dist/db/migrate.js. worker: node dist/worker.js.
CMD ["node", "dist/index.js"]
