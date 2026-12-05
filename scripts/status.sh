#!/usr/bin/env bash
# Estado del laboratorio: nodos, Pods por componente, HPA, almacenamiento y salud de los microservicios.
# Uso:  bash scripts/status.sh [componente]      (sin argumento: todo)
#   componentes: infrastructure notifications users products orders gateway frontend
set -euo pipefail
source "$(dirname "$0")/lib/common.sh"
COMPONENT="${1:-}"
[ -z "$COMPONENT" ] || [ -n "${COMPONENT_DIR[$COMPONENT]:-}" ] || fail "Componente desconocido: $COMPONENT"
detect_mode

if [ -n "$COMPONENT" ]; then
  d=${COMPONENT_DEPLOY[$COMPONENT]}
  step "$COMPONENT ($d)"
  kc -n "$NS" get deploy,svc,hpa,configmap -l "app.kubernetes.io/name=$d" -o wide 2>/dev/null || true
  [ "$COMPONENT" = infrastructure ] && kc -n "$NS" get pvc -o wide
  step "Pods"
  kc -n "$NS" get pods -l "app.kubernetes.io/name=$d" -o wide
  step "Consumo (metrics-server)"
  # metrics-server a veces tarda (congelamientos de Hyper-V en las VMs): un reintento
  kc -n "$NS" top pods -l "app.kubernetes.io/name=$d" 2>/dev/null     || { sleep 5; kc -n "$NS" top pods -l "app.kubernetes.io/name=$d" 2>/dev/null; } || warn "metrics-server sin datos todavia"
  step "Ultimos eventos"
  kc -n "$NS" get events --field-selector "involvedObject.kind=Pod" --sort-by=.lastTimestamp 2>/dev/null | grep -E "LAST|$d" | tail -8 || true
  exit 0
fi

step "Nodos"
kc get nodes -o wide | awk '{print $1, $2, $3, $5, $6}' | column -t
kc top nodes 2>/dev/null || { sleep 5; kc top nodes 2>/dev/null; } || warn "metrics-server sin datos todavia (kubectl top nodes)"

step "Deployments ($NS)"
kc -n "$NS" get deploy -L app.kubernetes.io/component,app.kubernetes.io/version

step "Pods ($NS)"
kc -n "$NS" get pods -o wide -L app.kubernetes.io/component | awk '{print $1, $2, $3, $4, $7, $NF}' | column -t

step "Autoescalado (HPA)"
kc -n "$NS" get hpa 2>/dev/null || warn "sin HPA"

step "Services"
kc -n "$NS" get svc

step "Almacenamiento"
kc -n "$NS" get pvc
kc get pv -l app.kubernetes.io/part-of=crud-lab

step "Configuracion (ConfigMaps y Secrets: solo nombres)"
kc -n "$NS" get configmap,secret -l app.kubernetes.io/part-of=crud-lab

step "Argo CD"
kc -n argocd get applications 2>/dev/null || echo "  (Argo CD no instalado)"

step "Salud de los microservicios ($NODE_URL/api/health)"
if out=$(curl -s -m 8 "$NODE_URL/api/health"); then
  echo "  $out"
else
  warn "no responde $NODE_URL (frontend NodePort 30080)"
fi
