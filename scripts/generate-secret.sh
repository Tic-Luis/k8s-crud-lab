#!/usr/bin/env bash
# Genera infrastructure/secrets/postgres-secret.yaml a partir de la plantilla postgres-secret.example.yaml,
# con contrasenas aleatorias. El archivo generado esta en .gitignore: nunca se sube a Git.
#
# No sobrescribe un postgres-secret.yaml existente: cambiar la contrasena de un PostgreSQL ya
# inicializado requiere tambien cambiarla dentro de la base de datos (ALTER ROLE).
set -euo pipefail
SECRETS_DIR="$(cd "$(dirname "$0")/../infrastructure/secrets" && pwd)"
cd "$SECRETS_DIR"
if [ -f postgres-secret.yaml ]; then echo "postgres-secret.yaml ya existe; no se modifica."; exit 0; fi
gen() { openssl rand -base64 32 | tr -dc 'A-Za-z0-9' | head -c 24; }
ADMIN=$(gen); APP=$(gen)
umask 077                                   # el archivo queda legible solo por tu usuario
awk -v admin="$ADMIN" -v app="$APP" '
  /POSTGRES_PASSWORD:/ { sub(/"CAMBIAR"/, "\"" admin "\"") }
  /APP_DB_PASSWORD:/   { sub(/"CAMBIAR"/, "\"" app "\"") }
  NR == 1 { print "# Generado por scripts/generate-secret.sh -- NO subir a Git (esta en .gitignore)." }
  /^#/ && !body { next }                    # quita los comentarios de la plantilla
  { body = 1; print }' postgres-secret.example.yaml > postgres-secret.yaml
echo "infrastructure/secrets/postgres-secret.yaml generado con contrasenas aleatorias."
