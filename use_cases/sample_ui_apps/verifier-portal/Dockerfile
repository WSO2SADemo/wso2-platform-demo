# OpenID4VP verifier portal (Node/Express). Config comes from env (k8s Secret + ConfigMap,
# written by deploy.sh) — no .env baked into the image.
FROM node:20-alpine
WORKDIR /app
COPY package*.json ./
# package-lock.json is git-ignored repo-wide (.gitignore), so a fresh clone has none: fall back to npm install.
RUN if [ -f package-lock.json ]; then npm ci --omit=dev; else npm install --omit=dev; fi
COPY app.js ./
COPY views ./views
COPY public ./public
ENV APP_PORT=3001
EXPOSE 3001
USER node
CMD ["node", "app.js"]
