-- Migracion 001: agrega la tabla notifications a una base que YA existe.
--
-- Por que hace falta: PostgreSQL solo ejecuta init.sql la primera vez que inicializa un volumen vacio.
-- La base del cluster ya tiene datos, asi que la tabla nueva se crea con esta migracion.
-- Es idempotente (IF NOT EXISTS): ejecutarla dos veces no hace nada la segunda vez.
-- No toca users, products ni orders: los datos existentes se conservan.
--
-- Debe ejecutarla el administrador (crud_admin): asi los "default privileges" de app-user.sh
-- dan automaticamente SELECT/INSERT/UPDATE/DELETE a crud_app sobre la tabla nueva.
--
-- Uso (lo hace scripts/deploy.sh en la Fase 7/8):
--   kubectl -n crud-lab exec -i deploy/postgres -- \
--     sh -c 'psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB"' < infrastructure/database/migrations/001-notifications.sql
BEGIN;

CREATE TABLE IF NOT EXISTS notifications (
  id          INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  source      VARCHAR(40)  NOT NULL,
  entity      VARCHAR(20)  NOT NULL CHECK (entity IN ('user', 'product', 'order')),
  entity_id   INTEGER      NOT NULL CHECK (entity_id > 0),
  action      VARCHAR(10)  NOT NULL CHECK (action IN ('created', 'updated', 'deleted')),
  message     VARCHAR(255) NOT NULL,
  request_id  VARCHAR(64),
  is_read     BOOLEAN      NOT NULL DEFAULT false,
  created_at  TIMESTAMPTZ  NOT NULL DEFAULT now(),
  read_at     TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_notifications_unread ON notifications (id) WHERE NOT is_read;
CREATE INDEX IF NOT EXISTS idx_notifications_entity ON notifications (entity, id);

COMMIT;
