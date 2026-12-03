# Generic static-SPA Dockerfile — same one used by insurance-customer-portal/
# insurance-employee-portal (reusable as-is for any Vite/React sample UI app
# in this repo — just change the app's own folder as build context).
# VITE_* env vars are compiled into the bundle at `npm run build` time (Vite
# does not support runtime env injection out of the box), so the .env file
# must already have its real values in place before this image is built —
# see scripts/06-deploy-sample-ui-apps.sh, which writes it first.

FROM node:20-alpine AS build
WORKDIR /app
# package.json only, NOT package-lock.json: the checked-in lockfile is
# generated on a macOS host and pins rollup's optional native binary to
# the darwin-arm64 variant — `npm ci`/`npm install` inside this musl/Alpine
# image then can't resolve rollup's linux-arm64-musl binary from it (known
# npm bug, https://github.com/npm/cli/issues/4828 — "Cannot find module
# '@rollup/rollup-linux-arm64-musl'", confirmed hit live 2026-09-09; the
# error's own suggested fix is exactly this — drop the lockfile and
# reinstall fresh). Omitting the lockfile here forces npm to resolve
# dependencies (including the correct platform's optional rollup binary)
# fresh, for the container's actual platform, every build.
# --legacy-peer-deps: @asgardeo/react "latest" vs React 18 peer-dep
# mismatch, same as both insurance portals' Dockerfiles.
COPY package.json ./
RUN npm install --legacy-peer-deps
COPY . .
RUN npm run build

FROM nginx:alpine
COPY --from=build /app/dist /usr/share/nginx/html
COPY nginx.conf /etc/nginx/conf.d/default.conf
EXPOSE 80
