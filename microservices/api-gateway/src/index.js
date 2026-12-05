// api-gateway: punto de entrada REST. Recibe /api/<recurso>/... y lo reenvia al microservicio
// correspondiente usando su nombre DNS dentro del clúster (http://users-service:3000, etc.).
import express from 'express';
import { randomUUID } from 'node:crypto';

const SERVICE = 'api-gateway';
const PORT = Number(process.env.PORT ?? 8080);
const TIMEOUT_MS = Number(process.env.UPSTREAM_TIMEOUT_MS ?? 5000);

// Tabla de enrutamiento: primer segmento de la ruta -> URL base del microservicio.
const ROUTES = {
  users: process.env.USERS_SERVICE_URL ?? 'http://users-service:3000',
  products: process.env.PRODUCTS_SERVICE_URL ?? 'http://products-service:3000',
  orders: process.env.ORDERS_SERVICE_URL ?? 'http://orders-service:3000',
  notifications: process.env.NOTIFICATIONS_SERVICE_URL ?? 'http://notifications-service:3000',
};

// Desde fuera solo se pueden leer, marcar como leidas y borrar notificaciones.
// Crearlas (POST) es exclusivo de los microservicios, que llaman a notifications-service dentro del cluster.
const BLOCKED_FROM_OUTSIDE = { notifications: ['POST'] };

const app = express();
app.disable('x-powered-by');
app.use(express.json({ limit: '100kb' }));

// Cada peticion recibe un X-Request-Id que viaja a todos los servicios: permite seguirla en los logs.
app.use((req, res, next) => {
  req.id = req.get('x-request-id') ?? randomUUID();
  res.set('x-request-id', req.id);
  const start = Date.now();
  res.on('finish', () => {
    if (req.path.startsWith('/health')) return;
    console.log(JSON.stringify({
      level: 'info', service: SERVICE, requestId: req.id, method: req.method,
      path: req.originalUrl, status: res.statusCode, upstream: res.locals.upstream, ms: Date.now() - start,
    }));
  });
  next();
});

// ---- Probes de Kubernetes ----
// El gateway esta "listo" aunque un servicio interno falle: asi responde con un error claro en vez de desaparecer.
app.get('/health/live', (req, res) => res.json({ status: 'ok', service: SERVICE }));
app.get('/health/ready', (req, res) => res.json({ status: 'ok', service: SERVICE }));

// Estado de todos los microservicios (lo usa el frontend para mostrar el indicador de salud).
app.get('/api/health', async (req, res) => {
  const checks = await Promise.all(Object.entries(ROUTES).map(async ([name, url]) => {
    try {
      const r = await fetch(`${url}/health/ready`, { signal: AbortSignal.timeout(2000) });
      return [name, r.ok ? 'up' : 'down'];
    } catch {
      return [name, 'down'];
    }
  }));
  const services = Object.fromEntries([['api-gateway', 'up'], ...checks]);
  const allUp = Object.values(services).every((s) => s === 'up');
  res.status(allUp ? 200 : 503).json({ status: allUp ? 'ok' : 'degraded', services });
});

// ---- Proxy REST ----
app.use('/api', async (req, res) => {
  const resource = req.path.split('/')[1];
  const target = ROUTES[resource];
  if (!target) return res.status(404).json({ error: `recurso desconocido: ${resource || '(vacio)'}` });
  if (BLOCKED_FROM_OUTSIDE[resource]?.includes(req.method)) {
    return res.status(405).json({ error: `${req.method} /api/${resource} no esta permitido desde fuera del cluster` });
  }

  const url = `${target}${req.url}`; // req.url ya no incluye "/api"
  res.locals.upstream = url;
  const hasBody = !['GET', 'HEAD', 'DELETE'].includes(req.method);
  try {
    const upstream = await fetch(url, {
      method: req.method,
      headers: { 'content-type': 'application/json', 'x-request-id': req.id },
      body: hasBody ? JSON.stringify(req.body ?? {}) : undefined,
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
    res.status(upstream.status);
    const contentType = upstream.headers.get('content-type');
    if (contentType) res.set('content-type', contentType);
    res.send(Buffer.from(await upstream.arrayBuffer()));
  } catch (err) {
    console.error(JSON.stringify({ level: 'error', service: SERVICE, requestId: req.id, upstream: url, error: `${err.name}: ${err.message}` }));
    const timeout = err.name === 'TimeoutError';
    res.status(timeout ? 504 : 502).json({
      error: timeout ? `${resource}-service no respondio a tiempo` : `${resource}-service no disponible`,
    });
  }
});

app.use((req, res) => res.status(404).json({ error: 'ruta no encontrada' }));
app.use((err, req, res, next) => {
  if (err.type === 'entity.parse.failed') return res.status(400).json({ error: 'JSON invalido' });
  console.error(JSON.stringify({ level: 'error', service: SERVICE, requestId: req.id, error: err.message }));
  res.status(500).json({ error: 'error interno' });
});

// ---- Arranque y apagado ordenado ----
const server = app.listen(PORT, () => {
  console.log(JSON.stringify({ level: 'info', service: SERVICE, msg: `escuchando en el puerto ${PORT}`, environment: process.env.APP_ENVIRONMENT ?? 'local', routes: ROUTES }));
});

function shutdown(signal) {
  console.log(JSON.stringify({ level: 'info', service: SERVICE, msg: `${signal} recibido, cerrando` }));
  server.close(() => process.exit(0));
  setTimeout(() => process.exit(1), 10000).unref();
}
process.on('SIGTERM', () => shutdown('SIGTERM'));
process.on('SIGINT', () => shutdown('SIGINT'));
