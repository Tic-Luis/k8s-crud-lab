// users-service: CRUD de usuarios sobre la tabla "users" de PostgreSQL.
import express from 'express';
import { pool } from './db.js';
import { createNotifier } from './notifier.js';

const SERVICE = 'users-service';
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
// liveness: el proceso responde. readiness: ademas puede hablar con la base de datos.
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
const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

function parseId(raw) {
  const id = Number(raw);
  return Number.isInteger(id) && id > 0 ? id : null;
}

function validateUser(body) {
  const errors = [];
  const name = typeof body?.name === 'string' ? body.name.trim() : '';
  const email = typeof body?.email === 'string' ? body.email.trim().toLowerCase() : '';
  if (name.length < 2 || name.length > 100) errors.push('name: entre 2 y 100 caracteres');
  if (!EMAIL_RE.test(email) || email.length > 150) errors.push('email: formato invalido');
  return { errors, value: { name, email } };
}

const COLUMNS = 'id, name, email, created_at, updated_at';

// ---- CRUD ----
app.get('/users', async (req, res) => {
  const { rows } = await pool.query(`SELECT ${COLUMNS} FROM users ORDER BY id`);
  res.json(rows);
});

app.get('/users/:id', async (req, res) => {
  const id = parseId(req.params.id);
  if (!id) return res.status(400).json({ error: 'id invalido' });
  const { rows } = await pool.query(`SELECT ${COLUMNS} FROM users WHERE id = $1`, [id]);
  if (rows.length === 0) return res.status(404).json({ error: 'usuario no encontrado' });
  res.json(rows[0]);
});

app.post('/users', async (req, res) => {
  const { errors, value } = validateUser(req.body);
  if (errors.length) return res.status(400).json({ error: 'datos invalidos', details: errors });
  const { rows } = await pool.query(
    `INSERT INTO users (name, email) VALUES ($1, $2) RETURNING ${COLUMNS}`,
    [value.name, value.email],
  );
  res.status(201).json(rows[0]);
  notify({ entity: 'user', entityId: rows[0].id, action: 'created', message: `Usuario creado: ${rows[0].name} (${rows[0].email})`, requestId: req.get('x-request-id') });
});

app.put('/users/:id', async (req, res) => {
  const id = parseId(req.params.id);
  if (!id) return res.status(400).json({ error: 'id invalido' });
  const { errors, value } = validateUser(req.body);
  if (errors.length) return res.status(400).json({ error: 'datos invalidos', details: errors });
  const { rows } = await pool.query(
    `UPDATE users SET name = $1, email = $2 WHERE id = $3 RETURNING ${COLUMNS}`,
    [value.name, value.email, id],
  );
  if (rows.length === 0) return res.status(404).json({ error: 'usuario no encontrado' });
  res.json(rows[0]);
  notify({ entity: 'user', entityId: id, action: 'updated', message: `Usuario actualizado: ${rows[0].name} (${rows[0].email})`, requestId: req.get('x-request-id') });
});

app.delete('/users/:id', async (req, res) => {
  const id = parseId(req.params.id);
  if (!id) return res.status(400).json({ error: 'id invalido' });
  const { rows } = await pool.query('DELETE FROM users WHERE id = $1 RETURNING name, email', [id]);
  if (rows.length === 0) return res.status(404).json({ error: 'usuario no encontrado' });
  res.status(204).end();
  notify({ entity: 'user', entityId: id, action: 'deleted', message: `Usuario eliminado: ${rows[0].name} (${rows[0].email})`, requestId: req.get('x-request-id') });
});

// ---- Errores ----
app.use((req, res) => res.status(404).json({ error: 'ruta no encontrada' }));

// Express 5 envia aqui los errores de las funciones async automaticamente.
app.use((err, req, res, next) => {
  if (err.type === 'entity.parse.failed') return res.status(400).json({ error: 'JSON invalido' });
  if (err.code === '23505') return res.status(409).json({ error: 'ya existe un usuario con ese email' });
  // 23001 = restrict_violation (ON DELETE RESTRICT), 23503 = foreign_key_violation
  if (err.code === '23001' || err.code === '23503') return res.status(409).json({ error: 'el usuario tiene pedidos asociados; eliminalos primero' });
  console.error(JSON.stringify({ level: 'error', service: SERVICE, requestId: req.get('x-request-id'), error: err.message, code: err.code }));
  const dbDown = ['ECONNREFUSED', 'ENOTFOUND', 'ETIMEDOUT', '57P01'].includes(err.code);
  res.status(dbDown ? 503 : 500).json({ error: dbDown ? 'base de datos no disponible' : 'error interno' });
});

// ---- Arranque y apagado ordenado (Kubernetes envia SIGTERM antes de matar el Pod) ----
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
