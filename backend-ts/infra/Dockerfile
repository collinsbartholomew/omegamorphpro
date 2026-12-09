# syntax=docker/dockerfile:1
#
# Production image for the LiveMorph TypeScript backend.
#
# `node dist/index.js` runs under Node in production (`start:dist`), so the final
# stage must NOT import anything from `bun:*` — `src/` never does, and this
# image enforces it by shipping only the compiled output.
#
# Multi-stage: the build stage has the toolchain, the runtime stage does not.
#
# The Rust image (`backend/Dockerfile`) is the reference; this matches its
# shape — a single healthcheck against /api/v1/health and no root user.

# ---------------------------------------------------------------------------
# Stage 1 — build
# ---------------------------------------------------------------------------
FROM oven/bun:1.4.5-alpine AS build

WORKDIR /app/backend-ts

# Install dependencies from the lockfile first, so a source-only change does not
# rebuild the whole dependency layer.
COPY package.json bun.lock ./
RUN bun install --frozen-lockfile

# Then the sources, and compile.
COPY tsconfig.json tsconfig.build.json ./
COPY src ./src
RUN bun run typecheck \
 && bun run lint \
 && bun test \
 && bun run build

# Drop devDependencies from the installed tree so the runtime stage copies a
# production-shaped node_modules.
RUN bun install --frozen-lockfile --production

# ---------------------------------------------------------------------------
# Stage 2 — runtime
#
# Node, not Bun: `start:dist` runs under Node, and the dist output is plain ESM.
# ---------------------------------------------------------------------------
FROM node:22-alpine AS runtime

ENV NODE_ENV=production \
    PORT=3874 \
    HOST=0.0.0.0

WORKDIR /app

COPY --from=build --chown=node:node /app/backend-ts/node_modules ./node_modules
COPY --from=build --chown=node:node /app/backend-ts/dist ./dist

# The Rust image ships a non-root user; so does this one.
USER node

EXPOSE 3874

# The Rust image's healthcheck hits /api/v1/health (unauthenticated). This one is
# equivalent and does not depend on curl being present in the runtime image.
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD node -e "require('http').get('http://127.0.0.1:' + (process.env.PORT || 3874) + '/api/v1/health', response => process.exit(response.statusCode === 200 ? 0 : 1)).on('error', () => process.exit(1))"

# A graceful drain: `index.ts` installs SIGTERM/SIGINT handlers that close every
# proxy session with a 5s bound, so give the container enough headroom for the
# 3s drain plus that bound.
STOPSIGNAL SIGTERM
STOP_TIMEOUT 30

CMD ["node", "dist/index.js"]