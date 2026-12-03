# Static site — no build step. Same nginx layout as the other sample UI apps.
FROM nginx:alpine
COPY index.html app.js config.js /usr/share/nginx/html/
COPY nginx.conf /etc/nginx/conf.d/default.conf
EXPOSE 80
