#!/usr/bin/env bash
# Genera kubernetes/secret.yaml a partir de la plantilla, con contrasenas aleatorias.
# No sobrescribe un secret.yaml existente: cambiar la contrasena de un PostgreSQL ya inicializado
# requiere tambien cambiarla dentro de la base de datos (ALTER ROLE).
set -euo pipefail
cd "$(dirname "$0")"
if [ -f secret.yaml ]; then echo "secret.yaml ya existe; no se modifica."; exit 0; fi
gen() { openssl rand -base64 32 | tr -dc 'A-Za-z0-9' | head -c 24; }
ADMIN=$(gen); APP=$(gen)
awk -v admin="$ADMIN" -v app="$APP" '
  /POSTGRES_PASSWORD:/ { sub(/"CAMBIAR"/, "\"" admin "\"") }
  /APP_DB_PASSWORD:/   { sub(/"CAMBIAR"/, "\"" app "\"") }
  /^# PLANTILLA/,/^# stringData/ { if ($0 ~ /^# PLANTILLA/) print "# Generado por generar-secret.sh -- NO subir a Git."; next }
  { print }' secret.example.yaml > secret.yaml
echo "secret.yaml generado con contrasenas aleatorias."
