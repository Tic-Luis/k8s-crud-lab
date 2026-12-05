#!/usr/bin/env bash
# Elimina un componente del CRUD (o todos). Los datos de PostgreSQL se conservan salvo que se pida lo contrario.
#
# Uso:  bash scripts/delete.sh <componente> [-y]
#   notifications | users | products | orders | gateway | frontend
#                   borra Deployment, Service, ConfigMap y HPA del componente
#   infrastructure  borra PostgreSQL (Deployment, Service, ConfigMaps). CONSERVA namespace, Secret, PVC, PV y datos
#   all             todos los componentes en orden inverso + PostgreSQL (los datos se conservan)
#   -y              no pedir confirmacion
#
# Variables: WITH_STORAGE=1 (solo con infrastructure o all) tambien borra el PVC y el PV.
#   Aun asi los archivos quedan en worker1:/mnt/data/postgres (PV "local" con politica Retain):
#   para empezar de cero hay que borrarlos a mano en el nodo.
set -euo pipefail
source "$(dirname "$0")/lib/common.sh"

COMPONENT="${1:-}"; YES="${2:-}"
usage() { sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
[ -n "$COMPONENT" ] || usage
[ "$COMPONENT" = all ] || [ -n "${COMPONENT_DIR[$COMPONENT]:-}" ] || { echo "Componente desconocido: $COMPONENT"; usage; }

detect_mode
argo_guard

# Confirmacion: hay que escribir el nombre del componente
if [ "$YES" != "-y" ]; then
  echo "Se eliminara: ${C_BOLD}$COMPONENT${C_OFF} en el namespace $NS$([ "${WITH_STORAGE:-0}" = 1 ] && echo " ${C_ERR}INCLUIDOS PVC y PV${C_OFF}")"
  read -r -p "Escribe '$COMPONENT' para confirmar: " answer
  [ "$answer" = "$COMPONENT" ] || { echo "Cancelado."; exit 1; }
fi

delete_app() { # delete_app <componente>
  local c=$1
  step "eliminando $c (${COMPONENT_DEPLOY[$c]})"
  case $c in
    users|products)
      deploy_ready orders-service && warn "orders-service sigue activo: no podra validar pedidos nuevos (respondera 503)" ;;
    gateway)
      deploy_ready frontend && warn "el frontend sigue activo pero /api/ respondera 502" ;;
  esac
  render "${COMPONENT_DIR[$c]}" | kc delete --ignore-not-found -f - | sed 's/^/  /'
}

delete_infrastructure() {
  step "eliminando PostgreSQL (los datos del volumen se conservan)"
  for f in database/deployment.yaml database/service.yaml database/configmap.yaml configmaps/global-configmap.yaml; do
    kc delete --ignore-not-found -f - < "$PROJECT_ROOT/infrastructure/$f" | sed 's/^/  /'
  done
  if [ "${WITH_STORAGE:-0}" = 1 ]; then
    step "eliminando PVC y PV (WITH_STORAGE=1)"
    kc delete --ignore-not-found -f - < "$PROJECT_ROOT/infrastructure/storage/persistent-volume-claim.yaml" | sed 's/^/  /'
    kc delete --ignore-not-found -f - < "$PROJECT_ROOT/infrastructure/storage/persistent-volume.yaml" | sed 's/^/  /'
    warn "los archivos siguen en ${WORKERS[0]}:/mnt/data/postgres (politica Retain)"
  else
    ok "se conservan: namespace $NS, Secret postgres-credentials, PVC postgres-data y PV postgres-pv"
  fi
}

if [ "$COMPONENT" = all ]; then
  for (( i=${#ORDER[@]}-1; i>=1; i-- )); do delete_app "${ORDER[$i]}"; done
  delete_infrastructure
elif [ "$COMPONENT" = infrastructure ]; then
  for c in "${ORDER[@]:1}"; do deploy_ready "${COMPONENT_DEPLOY[$c]}" && warn "${COMPONENT_DEPLOY[$c]} sigue activo y perdera la base de datos"; done
  delete_infrastructure
else
  delete_app "$COMPONENT"
fi
echo; echo "${C_OK}Eliminado: $COMPONENT${C_OFF}  ->  bash scripts/status.sh"
