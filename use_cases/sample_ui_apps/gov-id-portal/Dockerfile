# Generic static-SPA Dockerfile — reusable as-is for any Vite/React sample
# UI app in this repo (just change the app's own folder as build context).
# VITE_* env vars are compiled into the bundle at `npm run build` time (Vite
# does not support runtime env injection out of the box), so the .env file
# must already have its real values in place before this image is built —
# see scripts/06-deploy-sample-ui-apps.sh, which writes it first.

FROM node:20-alpine AS build
WORKDIR /app
COPY package*.json ./
# --legacy-peer-deps: package.json pins "@asgardeo/react": "latest", and the
# version that resolves as of this build declares peerDependencies requiring
# React 19 (react/@types/react >=19.x), while this app is still on React 18
# throughout — a real, pre-existing mismatch, not something introduced by
# this Dockerfile. Confirmed live: even `npm ci` (which normally just
# replays package-lock.json rather than re-resolving) still hit the same
# ERESOLVE error, since the conflict is already baked into the lockfile's
# own recorded peer-dependency graph.
# package-lock.json is git-ignored repo-wide (.gitignore), so a fresh clone has none: fall back to npm install.
RUN if [ -f package-lock.json ]; then npm ci --legacy-peer-deps; else npm install --legacy-peer-deps; fi
COPY . .
RUN npm run build

FROM nginx:alpine
COPY --from=build /app/dist /usr/share/nginx/html
COPY nginx.conf /etc/nginx/conf.d/default.conf
EXPOSE 80
