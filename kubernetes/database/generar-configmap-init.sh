#!/usr/bin/env bash
# Regenera postgres-init-configmap.yaml a partir de database/init.sql y database/02-app-user.sh.
# Ejecutar cada vez que cambien esos archivos (la fuente de verdad es la carpeta database/).
set -euo pipefail
cd "$(dirname "$0")"
{
  echo "# GENERADO por generar-configmap-init.sh a partir de database/ -- no editar a mano."
  echo "# Scripts que PostgreSQL ejecuta en orden alfabetico la PRIMERA vez que inicializa el volumen."
  kubectl create configmap postgres-init-scripts -n crud-lab \
    --from-file=01-init.sql=../../database/init.sql \
    --from-file=02-app-user.sh=../../database/02-app-user.sh \
    --dry-run=client -o yaml \
  | kubectl label --local -f - app.kubernetes.io/part-of=crud-lab app.kubernetes.io/component=database -o yaml
} > postgres-init-configmap.yaml
echo "postgres-init-configmap.yaml regenerado."
