#!/usr/bin/env bash
# Construye las imagenes del laboratorio con Docker (en la PC) y las exporta a un solo .tar.
# Uso:  bash scripts/build-images.sh [version] [componente...]
#   bash scripts/build-images.sh                      -> las 6 imagenes, version 2.0.0
#   bash scripts/build-images.sh 2.0.1 users-service  -> solo users-service 2.0.1
# Despues:  bash scripts/load-images.sh <version>   (las importa en containerd de los workers)
#
# Prefijo "lab.local/crud-lab/": un dominio que no existe en Internet. Si una imagen faltara en un
# nodo, Kubernetes NO podria descargar por error una imagen ajena con el mismo nombre desde Docker Hub.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
VERSION="${1:-2.0.0}"; shift || true
REGISTRY="lab.local/crud-lab"
ALL=(frontend api-gateway users-service products-service orders-service notifications-service)
SERVICES=("${@:-${ALL[@]}}")

context() { [ "$1" = frontend ] && echo frontend || echo "microservices/$1"; }

for s in "${SERVICES[@]}"; do
  [ -f "$(context "$s")/Dockerfile" ] || { echo "Componente desconocido: $s (validos: ${ALL[*]})"; exit 1; }
done

for s in "${SERVICES[@]}"; do
  echo "### Construyendo $REGISTRY/$s:$VERSION  (contexto: $(context "$s"))"
  docker build --platform linux/amd64 --pull=false -t "$REGISTRY/$s:$VERSION" "$(context "$s")"
done

echo "### Imagenes construidas"
docker images --filter "reference=$REGISTRY/*:$VERSION" --format 'table {{.Repository}}:{{.Tag}}\t{{.Size}}'

# Un solo .tar: las capas comunes (node:24-alpine) se guardan una sola vez
mkdir -p build
TAR="build/crud-lab-images-$VERSION.tar"
docker save --platform linux/amd64 -o "$TAR" $(printf "$REGISTRY/%s:$VERSION " "${SERVICES[@]}")
echo "### Exportado: $TAR ($(du -h "$TAR" | cut -f1))"
