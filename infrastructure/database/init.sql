-- Esquema de crud_db: tablas de usuarios, productos, pedidos y notificaciones.
-- PostgreSQL lo ejecuta automaticamente solo la PRIMERA vez que inicializa el volumen de datos.
-- Es idempotente (IF NOT EXISTS / OR REPLACE) para poder aplicarlo a mano sin romper nada.

-- updated_at se mantiene solo con un trigger, asi ningun servicio puede olvidarlo.
CREATE OR REPLACE FUNCTION set_updated_at() RETURNS trigger AS $$
BEGIN
  NEW.updated_at := now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TABLE IF NOT EXISTS users (
  id          INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  name        VARCHAR(100) NOT NULL,
  email       VARCHAR(150) NOT NULL UNIQUE,
  created_at  TIMESTAMPTZ  NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ  NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS products (
  id          INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  name        VARCHAR(120)  NOT NULL,
  description TEXT          NOT NULL DEFAULT '',
  price       NUMERIC(10,2) NOT NULL CHECK (price >= 0),
  stock       INTEGER       NOT NULL DEFAULT 0 CHECK (stock >= 0),
  created_at  TIMESTAMPTZ   NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ   NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS orders (
  id          INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  -- RESTRICT: no se puede borrar un usuario o producto que tenga pedidos
  user_id     INTEGER       NOT NULL REFERENCES users(id)    ON DELETE RESTRICT,
  product_id  INTEGER       NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
  quantity    INTEGER       NOT NULL CHECK (quantity > 0),
  unit_price  NUMERIC(10,2) NOT NULL CHECK (unit_price >= 0),  -- precio al momento del pedido
  total       NUMERIC(12,2) NOT NULL CHECK (total >= 0),
  status      VARCHAR(20)   NOT NULL DEFAULT 'pending'
              CHECK (status IN ('pending', 'paid', 'shipped', 'cancelled')),
  created_at  TIMESTAMPTZ   NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ   NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_orders_user_id    ON orders (user_id);
CREATE INDEX IF NOT EXISTS idx_orders_product_id ON orders (product_id);

-- Notificaciones de las operaciones CRUD (las escribe notifications-service).
-- Sin llave foranea a users/products/orders a proposito: el aviso "Usuario eliminado" debe
-- sobrevivir al borrado del registro que describe. Es un historial, no un dato vivo.
CREATE TABLE IF NOT EXISTS notifications (
  id          INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  source      VARCHAR(40)  NOT NULL,                     -- microservicio que la origino
  entity      VARCHAR(20)  NOT NULL CHECK (entity IN ('user', 'product', 'order')),
  entity_id   INTEGER      NOT NULL CHECK (entity_id > 0),
  action      VARCHAR(10)  NOT NULL CHECK (action IN ('created', 'updated', 'deleted')),
  message     VARCHAR(255) NOT NULL,
  request_id  VARCHAR(64),                               -- X-Request-Id: une la notificacion con los logs
  is_read     BOOLEAN      NOT NULL DEFAULT false,
  created_at  TIMESTAMPTZ  NOT NULL DEFAULT now(),
  read_at     TIMESTAMPTZ
);

-- Indice parcial: el contador de "no leidas" solo recorre las pendientes, no todo el historial.
CREATE INDEX IF NOT EXISTS idx_notifications_unread ON notifications (id) WHERE NOT is_read;
CREATE INDEX IF NOT EXISTS idx_notifications_entity ON notifications (entity, id);

CREATE OR REPLACE TRIGGER trg_users_updated_at    BEFORE UPDATE ON users    FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE OR REPLACE TRIGGER trg_products_updated_at BEFORE UPDATE ON products FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE OR REPLACE TRIGGER trg_orders_updated_at   BEFORE UPDATE ON orders   FOR EACH ROW EXECUTE FUNCTION set_updated_at();
