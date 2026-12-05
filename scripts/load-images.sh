#!/usr/bin/env bash
# Carga las imagenes en containerd de los workers (el laboratorio no tiene registro de imagenes).
# Uso (desde la PC, con los accesos SSH del laboratorio):  bash scripts/load-images.sh [version]
#
# Kubernetes usa containerd, que tiene su propio almacen de imagenes, separado del de Docker.
# Las imagenes de Kubernetes viven en el namespace de containerd "k8s.io": ahi deben importarse.
# Solo los workers: el master tiene el taint control-plane y no ejecuta Pods de la aplicacion.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
VERSION="${1:-2.0.0}"
TAR="build/crud-lab-images-$VERSION.tar"
NODES=(${NODES:-k8s-worker1-oaxaca k8s-worker2-oaxaca})
[ -f "$TAR" ] || { echo "No existe $TAR; ejecuta primero: bash scripts/build-images.sh $VERSION"; exit 1; }

pids=()
for node in "${NODES[@]}"; do
  (
    scp -q "$TAR" "$node:/tmp/crud-lab-images.tar"
    ssh "$node" "sudo ctr -n k8s.io images import --platform linux/amd64 /tmp/crud-lab-images.tar >/dev/null && rm -f /tmp/crud-lab-images.tar"
    echo "### $node: imagenes importadas"
  ) &
  pids+=($!)
done
status=0
for p in "${pids[@]}"; do wait "$p" || status=1; done
[ "$status" = 0 ] || { echo "### Fallo la importacion en al menos un nodo"; exit 1; }

for node in "${NODES[@]}"; do
  echo "== $node"
  ssh "$node" "sudo crictl images | awk 'NR==1 || /lab.local\/crud-lab/ && /$VERSION/'"
done
