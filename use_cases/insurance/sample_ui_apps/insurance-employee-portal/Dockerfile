# Generic static-SPA Dockerfile — reusable as-is for any Vite/React sample
# UI app in this repo (just change the app's own folder as build context).
# VITE_* env vars are compiled into the bundle at `npm run build` time (Vite
# does not support runtime env injection out of the box), so the .env file
# must already have its real values in place before this image is built —
# see scripts/06-deploy-sample-ui-apps.sh, which writes it first.

FROM node:20-alpine AS build
WORKDIR /app
COPY package*.json ./
# --legacy-peer-deps: see insurance-customer-portal/Dockerfile's comment —
# same pre-existing @asgardeo/react "latest" vs React 18 peer-dep mismatch.
RUN npm ci --legacy-peer-deps
COPY . .
RUN npm run build

FROM nginx:alpine
COPY --from=build /app/dist /usr/share/nginx/html
COPY nginx.conf /etc/nginx/conf.d/default.conf
EXPOSE 80
