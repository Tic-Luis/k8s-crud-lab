# notifications-service -- imagen de produccion en dos etapas (Node.js 24 LTS, sin root)
# Construir (desde k8s-crud-lab/):  docker build -t lab.local/crud-lab/notifications-service:2.0.0 microservices/notifications-service

# ---- Etapa 1: instalar solo las dependencias de produccion, exactamente las del package-lock.json ----
FROM node:24.22.1-alpine AS deps
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --omit=dev --no-audit --no-fund && npm cache clean --force

# ---- Etapa 2: imagen final, solo con node_modules y el codigo (sin npm cache ni archivos de build) ----
FROM node:24.22.1-alpine
LABEL org.opencontainers.image.title="notifications-service" \
      org.opencontainers.image.version="2.0.0" \
      org.opencontainers.image.source="k8s-crud-lab/microservices/notifications-service"
ENV NODE_ENV=production \
    PORT=3000
WORKDIR /app
# Los archivos quedan de root y de solo lectura para el proceso: la app no puede modificar su propio codigo
COPY --from=deps /app/node_modules ./node_modules
COPY package.json ./
COPY src ./src
# UID numerico: Kubernetes puede verificar runAsNonRoot sin resolver nombres de usuario
USER 1000:1000
EXPOSE 3000
# node como PID 1 recibe SIGTERM directamente (el codigo hace apagado ordenado)
CMD ["node", "src/index.js"]
