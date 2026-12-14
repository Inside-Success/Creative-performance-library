FROM node:22-bookworm-slim AS build
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci
COPY . .
ENV NEXT_TELEMETRY_DISABLED=1
# `next start` loads next.config.ts with the typescript package, which is a devDependency.
# Keep that one package (it has no dependencies of its own) and drop the other dev packages.
RUN npm run build \
    && cp -r node_modules/typescript /tmp/typescript \
    && npm prune --omit=dev \
    && cp -r /tmp/typescript node_modules/typescript

FROM node:22-bookworm-slim
ENV NODE_ENV=production \
    NEXT_TELEMETRY_DISABLED=1 \
    HOSTNAME=0.0.0.0 \
    PORT=3000 \
    META_SNAPSHOT_PATH=/var/lib/cpl/meta-snapshot.json
WORKDIR /app
COPY --from=build /app/package.json /app/package-lock.json /app/next.config.ts /app/tsconfig.json ./
COPY --from=build /app/node_modules ./node_modules
COPY --from=build /app/.next ./.next
# The Meta snapshot cache is the only thing the app writes (src/lib/meta-cache.ts).
RUN mkdir -p /var/lib/cpl && chown node:node /var/lib/cpl
USER node
EXPOSE 3000
# Run Next directly (not via npm) so SIGTERM reaches the server.
CMD ["node", "node_modules/next/dist/bin/next", "start", "-H", "0.0.0.0", "-p", "3000"]
