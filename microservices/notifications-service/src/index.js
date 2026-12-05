// notifications-service: registra y consulta las notificaciones que generan las operaciones CRUD.
// users-service, products-service y orders-service le envian un POST despues de crear, editar o borrar.
// No depende de ningun servicio externo: solo de su tabla "notifications" en PostgreSQL.
import express from 'express';
import { pool } from './db.js';

const SERVICE = 'notifications-service';
const PORT = Number(process.env.PORT ?? 3000);
const LIST_DEFAULT = Number(process.env.NOTIFICATIONS_LIST_DEFAULT ?? 100);
const LIST_MAX = Number(process.env.NOTIFICATIONS_LIST_MAX ?? 500);

const ENTITIES = ['user', 'product', 'order'];
const ACTIONS = ['created', 'updated', 'deleted'];
const SOURCES = ['users-service', 'products-service', 'orders-service'];

const app = express();
app.disable('x-powered-by');
app.use(express.json({ limit: '20kb' }));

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

function validateNotification(body) {
  const errors = [];
  const source = body?.source;
  const entity = body?.entity;
  const action = body?.action;
  const entityId = parseId(body?.entity_id);
  const message = typeof body?.message === 'string' ? body.message.trim() : '';
  if (!SOURCES.includes(source)) errors.push(`source: uno de ${SOURCES.join(', ')}`);
  if (!ENTITIES.includes(entity)) errors.push(`entity: uno de ${ENTITIES.join(', ')}`);
  if (!ACTIONS.includes(action)) errors.push(`action: uno de ${ACTIONS.join(', ')}`);
  if (!entityId) errors.push('entity_id: entero positivo');
  if (message.length < 1 || message.length > 255) errors.push('message: entre 1 y 255 caracteres');
  return { errors, value: { source, entity, action, entityId, message } };
}

const COLUMNS = 'id, source, entity, entity_id, action, message, request_id, is_read, created_at, read_at';

// ---- Consultas ----
// GET /notifications?unread=true&entity=order&limit=50  (las mas recientes primero)
app.get('/notifications', async (req, res) => {
  const where = [];
  const params = [];
  if (req.query.unread === 'true') where.push('is_read = false');
  if (req.query.entity !== undefined) {
    if (!ENTITIES.includes(req.query.entity)) return res.status(400).json({ error: `entity: uno de ${ENTITIES.join(', ')}` });
    params.push(req.query.entity);
    where.push(`entity = $${params.length}`);
  }
  const limit = req.query.limit === undefined ? LIST_DEFAULT : Number(req.query.limit);
  if (!Number.isInteger(limit) || limit < 1 || limit > LIST_MAX) return res.status(400).json({ error: `limit: entero entre 1 y ${LIST_MAX}` });
  params.push(limit);
  const { rows } = await pool.query(
    `SELECT ${COLUMNS} FROM notifications ${where.length ? `WHERE ${where.join(' AND ')}` : ''}
     ORDER BY id DESC LIMIT $${params.length}`,
    params,
  );
  res.json(rows);
});

// Resumen para el contador del dashboard. Va antes de "/:id" para que "summary" no se lea como id.
app.get('/notifications/summary', async (req, res) => {
  const { rows } = await pool.query(
    `SELECT count(*)::int AS total, count(*) FILTER (WHERE NOT is_read)::int AS unread FROM notifications`,
  );
  res.json(rows[0]);
});

app.get('/notifications/:id', async (req, res) => {
  const id = parseId(req.params.id);
  if (!id) return res.status(400).json({ error: 'id invalido' });
  const { rows } = await pool.query(`SELECT ${COLUMNS} FROM notifications WHERE id = $1`, [id]);
  if (rows.length === 0) return res.status(404).json({ error: 'notificacion no encontrada' });
  res.json(rows[0]);
});

// ---- Registro (lo llaman los otros microservicios dentro del cluster) ----
app.post('/notifications', async (req, res) => {
  const { errors, value } = validateNotification(req.body);
  if (errors.length) return res.status(400).json({ error: 'datos invalidos', details: errors });
  const requestId = (req.get('x-request-id') ?? '').slice(0, 64) || null;
  const { rows } = await pool.query(
    `INSERT INTO notifications (source, entity, entity_id, action, message, request_id)
     VALUES ($1, $2, $3, $4, $5, $6) RETURNING ${COLUMNS}`,
    [value.source, value.entity, value.entityId, value.action, value.message, requestId],
  );
  res.status(201).json(rows[0]);
});

// ---- Marcar como leida / no leida ----
app.put('/notifications/read-all', async (req, res) => {
  const { rowCount } = await pool.query('UPDATE notifications SET is_read = true, read_at = now() WHERE NOT is_read');
  res.json({ updated: rowCount });
});

app.put('/notifications/:id', async (req, res) => {
  const id = parseId(req.params.id);
  if (!id) return res.status(400).json({ error: 'id invalido' });
  if (typeof req.body?.is_read !== 'boolean') return res.status(400).json({ error: 'datos invalidos', details: ['is_read: true o false'] });
  const { rows } = await pool.query(
    `UPDATE notifications SET is_read = $1, read_at = CASE WHEN $1 THEN now() END
     WHERE id = $2 RETURNING ${COLUMNS}`,
    [req.body.is_read, id],
  );
  if (rows.length === 0) return res.status(404).json({ error: 'notificacion no encontrada' });
  res.json(rows[0]);
});

app.delete('/notifications/:id', async (req, res) => {
  const id = parseId(req.params.id);
  if (!id) return res.status(400).json({ error: 'id invalido' });
  const { rowCount } = await pool.query('DELETE FROM notifications WHERE id = $1', [id]);
  if (rowCount === 0) return res.status(404).json({ error: 'notificacion no encontrada' });
  res.status(204).end();
});

// ---- Errores ----
app.use((req, res) => res.status(404).json({ error: 'ruta no encontrada' }));

app.use((err, req, res, next) => {
  if (err.type === 'entity.parse.failed') return res.status(400).json({ error: 'JSON invalido' });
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
