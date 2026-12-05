# frontend -- nginx sin root que sirve el dashboard (src/index.html) y reenvia /api/ al api-gateway
# Construir (desde k8s-crud-lab/):  docker build -t lab.local/crud-lab/frontend:2.0.0 frontend
FROM nginxinc/nginx-unprivileged:1.30.6-alpine
LABEL org.opencontainers.image.title="frontend" \
      org.opencontainers.image.version="2.0.0" \
      org.opencontainers.image.source="k8s-crud-lab/frontend"
COPY nginx/nginx.conf /etc/nginx/conf.d/default.conf
COPY src/index.html /usr/share/nginx/html/index.html
# UID 101 = usuario nginx de la imagen; escucha en 8080 (los puertos < 1024 requieren root)
USER 101:101
EXPOSE 8080
