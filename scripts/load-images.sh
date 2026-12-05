#!/usr/bin/env bash
# FASE 4 - Carga las imagenes locales en containerd de los 3 nodos (no hay registro de imagenes).
# Uso (desde la PC, con los accesos SSH del laboratorio): bash cargar-imagenes-cluster.sh [version]
#
# Kubernetes usa containerd, que tiene su propio almacen de imagenes, separado del de Docker.
# Las imagenes de Kubernetes viven en el namespace de containerd "k8s.io": ahi deben importarse.
set -euo pipefail
cd "$(dirname "$0")"
VERSION="${1:-1.0.0}"
TAR="build/crud-lab-images-$VERSION.tar"
NODES=(k8s-master-oaxaca k8s-worker1-oaxaca k8s-worker2-oaxaca)
[ -f "$TAR" ] || { echo "No existe $TAR; ejecuta primero construir-imagenes.sh"; exit 1; }

for node in "${NODES[@]}"; do
  (
    scp -q "$TAR" "$node:/tmp/crud-lab-images.tar"
    ssh "$node" "sudo ctr -n k8s.io images import --platform linux/amd64 /tmp/crud-lab-images.tar >/dev/null && rm -f /tmp/crud-lab-images.tar"
    echo "### $node: imagenes importadas"
  ) &
done
wait

for node in "${NODES[@]}"; do
  echo "== $node"
  ssh "$node" "sudo crictl images | awk 'NR==1 || /lab.local\/crud-lab/'"
done
