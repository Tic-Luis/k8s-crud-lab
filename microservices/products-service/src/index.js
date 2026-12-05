// products-service: CRUD de productos sobre la tabla "products" de PostgreSQL.
import express from 'express';
import { pool } from './db.js';
import { createNotifier } from './notifier.js';

const SERVICE = 'products-service';
const PORT = Number(process.env.PORT ?? 3000);
const notify = createNotifier(SERVICE);
const app = express();
app.disable('x-powered-by');
app.use(express.json({ limit: '100kb' }));

// Log estructurado (JSON) por cada peticion: se lee con "kubectl logs".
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

// ---- Validacion ----
function parseId(raw) {
  const id = Number(raw);
  return Number.isInteger(id) && id > 0 ? id : null;
}

function validateProduct(body) {
  const errors = [];
  const name = typeof body?.name === 'string' ? body.name.trim() : '';
  const description = typeof body?.description === 'string' ? body.description.trim() : '';
  const price = Number(body?.price);
  const stock = Number(body?.stock ?? 0);
  if (name.length < 2 || name.length > 120) errors.push('name: entre 2 y 120 caracteres');
  if (description.length > 500) errors.push('description: maximo 500 caracteres');
  if (!Number.isFinite(price) || price < 0 || price > 99999999.99) errors.push('price: numero mayor o igual a 0');
  if (!Number.isInteger(stock) || stock < 0) errors.push('stock: entero mayor o igual a 0');
  return { errors, value: { name, description, price: Math.round(price * 100) / 100, stock } };
}

const COLUMNS = 'id, name, description, price, stock, created_at, updated_at';

// ---- CRUD ----
app.get('/products', async (req, res) => {
  const { rows } = await pool.query(`SELECT ${COLUMNS} FROM products ORDER BY id`);
  res.json(rows);
});

app.get('/products/:id', async (req, res) => {
  const id = parseId(req.params.id);
  if (!id) return res.status(400).json({ error: 'id invalido' });
  const { rows } = await pool.query(`SELECT ${COLUMNS} FROM products WHERE id = $1`, [id]);
  if (rows.length === 0) return res.status(404).json({ error: 'producto no encontrado' });
  res.json(rows[0]);
});

app.post('/products', async (req, res) => {
  const { errors, value } = validateProduct(req.body);
  if (errors.length) return res.status(400).json({ error: 'datos invalidos', details: errors });
  const { rows } = await pool.query(
    `INSERT INTO products (name, description, price, stock) VALUES ($1, $2, $3, $4) RETURNING ${COLUMNS}`,
    [value.name, value.description, value.price, value.stock],
  );
  res.status(201).json(rows[0]);
  notify({ entity: 'product', entityId: rows[0].id, action: 'created', message: `Producto creado: ${rows[0].name} ($${rows[0].price}, stock ${rows[0].stock})`, requestId: req.get('x-request-id') });
});

app.put('/products/:id', async (req, res) => {
  const id = parseId(req.params.id);
  if (!id) return res.status(400).json({ error: 'id invalido' });
  const { errors, value } = validateProduct(req.body);
  if (errors.length) return res.status(400).json({ error: 'datos invalidos', details: errors });
  const { rows } = await pool.query(
    `UPDATE products SET name = $1, description = $2, price = $3, stock = $4 WHERE id = $5 RETURNING ${COLUMNS}`,
    [value.name, value.description, value.price, value.stock, id],
  );
  if (rows.length === 0) return res.status(404).json({ error: 'producto no encontrado' });
  res.json(rows[0]);
  notify({ entity: 'product', entityId: id, action: 'updated', message: `Producto actualizado: ${rows[0].name} ($${rows[0].price}, stock ${rows[0].stock})`, requestId: req.get('x-request-id') });
});

app.delete('/products/:id', async (req, res) => {
  const id = parseId(req.params.id);
  if (!id) return res.status(400).json({ error: 'id invalido' });
  const { rows } = await pool.query('DELETE FROM products WHERE id = $1 RETURNING name', [id]);
  if (rows.length === 0) return res.status(404).json({ error: 'producto no encontrado' });
  res.status(204).end();
  notify({ entity: 'product', entityId: id, action: 'deleted', message: `Producto eliminado: ${rows[0].name}`, requestId: req.get('x-request-id') });
});

// ---- Errores ----
app.use((req, res) => res.status(404).json({ error: 'ruta no encontrada' }));

app.use((err, req, res, next) => {
  if (err.type === 'entity.parse.failed') return res.status(400).json({ error: 'JSON invalido' });
  // 23001 = restrict_violation (ON DELETE RESTRICT), 23503 = foreign_key_violation
  if (err.code === '23001' || err.code === '23503') return res.status(409).json({ error: 'el producto tiene pedidos asociados; eliminalos primero' });
  if (err.code === '23514') return res.status(400).json({ error: 'valor fuera de rango' });
  console.error(JSON.stringify({ level: 'error', service: SERVICE, requestId: req.get('x-request-id'), error: err.message, code: err.code }));
  const dbDown = ['ECONNREFUSED', 'ENOTFOUND', 'ETIMEDOUT', '57P01'].includes(err.code);
  res.status(dbDown ? 503 : 500).json({ error: dbDown ? 'base de datos no disponible' : 'error interno' });
});

// ---- Arranque y apagado ordenado ----
const server = app.listen(PORT, () => {
  console.log(JSON.stringify({ level: 'info', service: SERVICE, msg: `escuchando en el puerto ${PORT}`, environment: process.env.APP_ENVIRONMENT ?? 'local' }));
});

function shutdown(signal) {
  console.log(JSON.stringify({ level: 'info', service: SERVICE, msg: `${signal} recibido, cerrando` }));
  server.close(() => pool.end().finally(() => process.exit(0)));
  setTimeout(() => process.exit(1), 10000).unref();
}
process.on('SIGTERM', () => shutdown('SIGTERM'));
process.on('SIGINT', () => shutdown('SIGINT'));
