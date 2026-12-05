#!/usr/bin/env bash
# Regenera infrastructure/database/configmap.yaml (ConfigMap postgres-init-scripts) a partir de
# infrastructure/database/init.sql y app-user.sh. La fuente de verdad son esos dos archivos:
# ejecutar este script cada vez que cambien y nunca editar configmap.yaml a mano.
#
# Recordatorio: PostgreSQL ejecuta estos scripts SOLO al inicializar un volumen vacio.
# Para una base que ya existe, los cambios de esquema van en infrastructure/database/migrations/.
set -euo pipefail
DB_DIR="$(cd "$(dirname "$0")/../infrastructure/database" && pwd)"
cd "$DB_DIR"
{
  echo "# GENERADO por scripts/generate-db-configmap.sh a partir de init.sql y app-user.sh -- no editar a mano."
  echo "# Scripts que PostgreSQL ejecuta en orden alfabetico la PRIMERA vez que inicializa el volumen."
  kubectl create configmap postgres-init-scripts -n crud-lab \
    --from-file=01-init.sql=init.sql \
    --from-file=02-app-user.sh=app-user.sh \
    --dry-run=client -o yaml \
  | kubectl label --local -f - \
      app.kubernetes.io/name=postgres-init-scripts \
      app.kubernetes.io/component=database \
      app.kubernetes.io/part-of=crud-lab -o yaml
} > configmap.yaml
echo "infrastructure/database/configmap.yaml regenerado."
