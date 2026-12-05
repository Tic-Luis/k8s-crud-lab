// orders-service: CRUD de pedidos sobre la tabla "orders" de PostgreSQL.
// Antes de guardar un pedido consulta a users-service y products-service por HTTP
// (Service Discovery: los encuentra por su nombre DNS dentro del clúster).
import express from 'express';
import { pool } from './db.js';
import { createNotifier } from './notifier.js';

const SERVICE = 'orders-service';
const PORT = Number(process.env.PORT ?? 3000);
const USERS_URL = process.env.USERS_SERVICE_URL ?? 'http://users-service:3000';
const PRODUCTS_URL = process.env.PRODUCTS_SERVICE_URL ?? 'http://products-service:3000';
const DEPENDENCY_TIMEOUT_MS = Number(process.env.DEPENDENCY_TIMEOUT_MS ?? 3000);
const STATUSES = ['pending', 'paid', 'shipped', 'cancelled'];

const notify = createNotifier(SERVICE);
const app = express();
app.disable('x-powered-by');
app.use(express.json({ limit: '100kb' }));

app.use((req, res, next) => {
  const start = Date.now();
  res.on('finish', () => {
    if (req.path.startsWith('/health')) return;
    console.log(JSON.stringify({
      level: 'info', service: SERVICE, requestId: req.get('x-request-id'),
      method: req.method, path: req.originalUrl, status: res.statusCode, ms: Date.now() - start,
    }));
  });
  next();
});

// ---- Probes de Kubernetes ----
app.get('/health/live', (req, res) => res.json({ status: 'ok', service: SERVICE }));
app.get('/health/ready', async (req, res) => {
  try {
    await pool.query('SELECT 1');
    res.json({ status: 'ok', service: SERVICE, database: 'up' });
  } catch {
    res.status(503).json({ status: 'error', service: SERVICE, database: 'down' });
  }
});

// ---- Llamadas a otros microservicios ----
class DependencyError extends Error {
  constructor(status, message) { super(message); this.status = status; }
}

// Devuelve el recurso, null si no existe (404) o lanza DependencyError si el servicio falla.
async function fetchResource(baseUrl, path, requestId) {
  let response;
  try {
    response = await fetch(`${baseUrl}${path}`, {
      headers: requestId ? { 'x-request-id': requestId } : {},
      signal: AbortSignal.timeout(DEPENDENCY_TIMEOUT_MS),
    });
  } catch (err) {
    throw new DependencyError(503, `no se pudo contactar ${baseUrl} (${err.name})`);
  }
  if (response.status === 404) return null;
  if (!response.ok) throw new DependencyError(503, `${baseUrl} respondio ${response.status}`);
  return response.json();
}

// ---- Validacion ----
function parseId(raw) {
  const id = Number(raw);
  return Number.isInteger(id) && id > 0 ? id : null;
}

function validateOrder(body, { requireStatus }) {
  const errors = [];
  const userId = parseId(body?.user_id);
  const productId = parseId(body?.product_id);
  const quantity = Number(body?.quantity);
  const status = body?.status ?? (requireStatus ? undefined : 'pending');
  if (!userId) errors.push('user_id: entero positivo');
  if (!productId) errors.push('product_id: entero positivo');
  if (!Number.isInteger(quantity) || quantity < 1 || quantity > 10000) errors.push('quantity: entero entre 1 y 10000');
  if (!STATUSES.includes(status)) errors.push(`status: uno de ${STATUSES.join(', ')}`);
  return { errors, value: { userId, productId, quantity, status } };
}

// Valida que el usuario y el producto existan y calcula el total con el precio vigente.
async function resolveOrder(value, requestId) {
  const [user, product] = await Promise.all([
    fetchResource(USERS_URL, `/users/${value.userId}`, requestId),
    fetchResource(PRODUCTS_URL, `/products/${value.productId}`, requestId),
  ]);
  const errors = [];
  if (!user) errors.push(`user_id: el usuario ${value.userId} no existe`);
  if (!product) errors.push(`product_id: el producto ${value.productId} no existe`);
  if (errors.length) return { errors };
  const unitPrice = Number(product.price);
  const total = Math.round(unitPrice * value.quantity * 100) / 100;
  return { errors, unitPrice, total, userName: user.name, productName: product.name };
}

const COLUMNS = 'id, user_id, product_id, quantity, unit_price, total, status, created_at, updated_at';

// ---- CRUD ----
app.get('/orders', async (req, res) => {
  const { rows } = await pool.query(`SELECT ${COLUMNS} FROM orders ORDER BY id`);
  res.json(rows);
});

app.get('/orders/:id', async (req, res) => {
  const id = parseId(req.params.id);
  if (!id) return res.status(400).json({ error: 'id invalido' });
  const { rows } = await pool.query(`SELECT ${COLUMNS} FROM orders WHERE id = $1`, [id]);
  if (rows.length === 0) return res.status(404).json({ error: 'pedido no encontrado' });
  res.json(rows[0]);
});

app.post('/orders', async (req, res) => {
  const { errors, value } = validateOrder(req.body, { requireStatus: false });
  if (errors.length) return res.status(400).json({ error: 'datos invalidos', details: errors });
  const resolved = await resolveOrder(value, req.get('x-request-id'));
  if (resolved.errors.length) return res.status(400).json({ error: 'datos invalidos', details: resolved.errors });
  const { rows } = await pool.query(
    `INSERT INTO orders (user_id, product_id, quantity, unit_price, total, status)
     VALUES ($1, $2, $3, $4, $5, $6) RETURNING ${COLUMNS}`,
    [value.userId, value.productId, value.quantity, resolved.unitPrice, resolved.total, value.status],
  );
  res.status(201).json(rows[0]);
  notify({ entity: 'order', entityId: rows[0].id, action: 'created', message: `Pedido #${rows[0].id} creado: ${resolved.userName} pidio ${rows[0].quantity} x ${resolved.productName} (total $${rows[0].total})`, requestId: req.get('x-request-id') });
});

app.put('/orders/:id', async (req, res) => {
  const id = parseId(req.params.id);
  if (!id) return res.status(400).json({ error: 'id invalido' });
  const { errors, value } = validateOrder(req.body, { requireStatus: true });
  if (errors.length) return res.status(400).json({ error: 'datos invalidos', details: errors });
  const resolved = await resolveOrder(value, req.get('x-request-id'));
  if (resolved.errors.length) return res.status(400).json({ error: 'datos invalidos', details: resolved.errors });
  const { rows } = await pool.query(
    `UPDATE orders SET user_id = $1, product_id = $2, quantity = $3, unit_price = $4, total = $5, status = $6
     WHERE id = $7 RETURNING ${COLUMNS}`,
    [value.userId, value.productId, value.quantity, resolved.unitPrice, resolved.total, value.status, id],
  );
  if (rows.length === 0) return res.status(404).json({ error: 'pedido no encontrado' });
  res.json(rows[0]);
  notify({ entity: 'order', entityId: id, action: 'updated', message: `Pedido #${id} actualizado: ${rows[0].quantity} x ${resolved.productName}, estado ${rows[0].status} (total $${rows[0].total})`, requestId: req.get('x-request-id') });
});

app.delete('/orders/:id', async (req, res) => {
  const id = parseId(req.params.id);
  if (!id) return res.status(400).json({ error: 'id invalido' });
  const { rows } = await pool.query('DELETE FROM orders WHERE id = $1 RETURNING total', [id]);
  if (rows.length === 0) return res.status(404).json({ error: 'pedido no encontrado' });
  res.status(204).end();
  notify({ entity: 'order', entityId: id, action: 'deleted', message: `Pedido #${id} eliminado (total $${rows[0].total})`, requestId: req.get('x-request-id') });
});

// ---- Errores ----
app.use((req, res) => res.status(404).json({ error: 'ruta no encontrada' }));

app.use((err, req, res, next) => {
  if (err.type === 'entity.parse.failed') return res.status(400).json({ error: 'JSON invalido' });
  if (err instanceof DependencyError) {
    console.error(JSON.stringify({ level: 'error', service: SERVICE, requestId: req.get('x-request-id'), error: err.message }));
    return res.status(err.status).json({ error: 'servicio dependiente no disponible', details: [err.message] });
  }
  // La base de datos tambien protege la integridad: el usuario/producto pudo borrarse entre la validacion y el INSERT.
  if (err.code === '23503') return res.status(400).json({ error: 'el usuario o el producto ya no existe' });
  if (err.code === '23514') return res.status(400).json({ error: 'valor fuera de rango' });
  console.error(JSON.stringify({ level: 'error', service: SERVICE, requestId: req.get('x-request-id'), error: err.message, code: err.code }));
  const dbDown = ['ECONNREFUSED', 'ENOTFOUND', 'ETIMEDOUT', '57P01'].includes(err.code);
  res.status(dbDown ? 503 : 500).json({ error: dbDown ? 'base de datos no disponible' : 'error interno' });
});

// ---- Arranque y apagado ordenado ----
const server = app.listen(PORT, () => {
  console.log(JSON.stringify({ level: 'info', service: SERVICE, msg: `escuchando en el puerto ${PORT}`, environment: process.env.APP_ENVIRONMENT ?? 'local', users: USERS_URL, products: PRODUCTS_URL }));
});

function shutdown(signal) {
  console.log(JSON.stringify({ level: 'info', service: SERVICE, msg: `${signal} recibido, cerrando` }));
  server.close(() => pool.end().finally(() => process.exit(0)));
  setTimeout(() => process.exit(1), 10000).unref();
}
process.on('SIGTERM', () => shutdown('SIGTERM'));
process.on('SIGINT', () => shutdown('SIGINT'));
