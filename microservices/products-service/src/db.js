// Conexion a PostgreSQL con un pool de conexiones reutilizables.
// Los datos de conexion llegan por variables de entorno (ConfigMap + Secret en Kubernetes).
import pg from 'pg';

// NUMERIC llega como texto para no perder precision; en este laboratorio lo convertimos a numero.
pg.types.setTypeParser(1700, (value) => (value === null ? null : Number.parseFloat(value)));

export const pool = new pg.Pool({
  host: process.env.DB_HOST ?? 'postgres',
  port: Number(process.env.DB_PORT ?? 5432),
  database: process.env.DB_NAME ?? 'crud_db',
  user: process.env.DB_USER,
  password: process.env.DB_PASSWORD,
  max: Number(process.env.DB_POOL_MAX ?? 5),
  connectionTimeoutMillis: 5000,
  idleTimeoutMillis: 30000,
});

// Un error en una conexion inactiva (por ejemplo, PostgreSQL se reinicio) no debe tumbar el proceso.
pool.on('error', (err) => {
  console.error(JSON.stringify({ level: 'error', msg: 'error en conexion inactiva de PostgreSQL', error: err.message }));
});
