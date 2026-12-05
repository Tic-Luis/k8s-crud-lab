#!/usr/bin/env bash
# FASE 4 - Construye las 5 imagenes del laboratorio con Docker (en la PC) y las exporta a un .tar.
# Uso: bash construir-imagenes.sh [version]      (por defecto 1.0.0)
#
# Prefijo "lab.local/crud-lab/": un dominio que no existe en Internet. Si una imagen faltara en un
# nodo, Kubernetes NO podria descargar por error una imagen ajena con el mismo nombre desde Docker Hub.
set -euo pipefail
cd "$(dirname "$0")"
VERSION="${1:-1.0.0}"
REGISTRY="lab.local/crud-lab"
SERVICES=(frontend api-gateway users-service products-service orders-service)

for s in "${SERVICES[@]}"; do
  echo "### Construyendo $REGISTRY/$s:$VERSION"
  docker build --platform linux/amd64 --pull=false -t "$REGISTRY/$s:$VERSION" "$s"
done

echo "### Imagenes construidas"
docker images --filter "reference=$REGISTRY/*:$VERSION" --format 'table {{.Repository}}:{{.Tag}}\t{{.Size}}'

# Un solo .tar para las 5: las capas comunes (node:24-alpine) se guardan una sola vez
mkdir -p build
TAR="build/crud-lab-images-$VERSION.tar"
docker save --platform linux/amd64 -o "$TAR" $(printf "$REGISTRY/%s:$VERSION " "${SERVICES[@]}")
echo "### Exportado: $TAR ($(du -h "$TAR" | cut -f1))"
