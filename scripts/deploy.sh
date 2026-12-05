#!/usr/bin/env bash
# Despliega un componente del CRUD (o todos) validando antes sus dependencias.
#
# Uso:  bash scripts/deploy.sh <componente>
#   infrastructure  namespace, almacenamiento, Secret, ConfigMap global, PostgreSQL, migraciones, metrics-server
#   notifications   notifications-service           (necesita: infrastructure)
#   users           users-service                   (necesita: infrastructure; avisa si falta notifications)
#   products        products-service                (necesita: infrastructure; avisa si falta notifications)
#   orders          orders-service                  (necesita: infrastructure, users, products)
#   gateway         api-gateway                     (necesita: infrastructure; avisa por cada servicio que falte)
#   frontend        frontend (NodePort 30080)       (necesita: gateway)
#   all             todo, en ese orden
#
# Variables: DRY_RUN=1 valida contra el cluster sin cambiar nada (kubectl --dry-run=server)
#            FORCE=1   continua aunque Argo CD administre el namespace (Argo revertira los cambios)
#            TIMEOUT   espera maxima por componente (por defecto 180s)
set -euo pipefail
source "$(dirname "$0")/lib/common.sh"

COMPONENT="${1:-}"
TIMEOUT="${TIMEOUT:-180s}"
DRY=(); [ "${DRY_RUN:-0}" = 1 ] && DRY=(--dry-run=server)

usage() { sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
[ -n "$COMPONENT" ] || usage
[ "$COMPONENT" = all ] || [ -n "${COMPONENT_DIR[$COMPONENT]:-}" ] || { echo "Componente desconocido: $COMPONENT"; usage; }

# ---- Validaciones de dependencias ----
need_infra() {
  kc get namespace "$NS" >/dev/null 2>&1 || fail "Falta el namespace $NS: ejecuta primero  bash scripts/deploy.sh infrastructure"
  exists secret postgres-credentials || fail "Falta el Secret postgres-credentials: ejecuta  bash scripts/deploy.sh infrastructure"
  exists configmap crud-global-config || fail "Falta el ConfigMap crud-global-config: ejecuta  bash scripts/deploy.sh infrastructure"
  deploy_ready postgres || fail "PostgreSQL no esta listo: revisa  bash scripts/status.sh infrastructure"
  ok "infraestructura lista (namespace, Secret, ConfigMap global, PostgreSQL)"
}
need_ready() { # need_ready <componente>
  deploy_ready "${COMPONENT_DEPLOY[$1]}" || fail "${COMPONENT_DEPLOY[$1]} no esta desplegado o no tiene Pods listos: ejecuta  bash scripts/deploy.sh $1"
  ok "${COMPONENT_DEPLOY[$1]} listo"
}
want_ready() { # want_ready <componente> <motivo>: dependencia opcional, solo avisa
  if deploy_ready "${COMPONENT_DEPLOY[$1]}"; then ok "${COMPONENT_DEPLOY[$1]} listo"
  else warn "${COMPONENT_DEPLOY[$1]} no esta listo: $2"; fi
}

check_image() { # check_image <deployment>: la imagen debe existir en containerd de los workers (imagePullPolicy: Never)
  local image; image=$(render "${COMPONENT_DIR[$1]}" | grep -oE 'image: lab\.local/[^ ]+' | head -1 | cut -d' ' -f2)
  [ -n "$image" ] || return 0
  if ! ssh -o BatchMode=yes -o ConnectTimeout=5 "${WORKERS[0]}" true 2>/dev/null; then
    warn "sin SSH a los workers: no se puede verificar que exista $image"; return 0
  fi
  local missing=()
  for w in "${WORKERS[@]}"; do
    ssh -o BatchMode=yes "$w" "sudo crictl inspecti -q '$image' >/dev/null 2>&1" || missing+=("$w")
  done
  [ ${#missing[@]} -eq 0 ] && ok "imagen $image presente en los workers" \
    || fail "falta $image en: ${missing[*]}. Ejecuta  bash scripts/build-images.sh ${image##*:}  y  bash scripts/load-images.sh ${image##*:}"
}

apply_dir() { # apply_dir <carpeta>
  render "$1" | kc apply "${DRY[@]}" -f - | sed 's/^/  /'
}

wait_rollout() { # wait_rollout <deployment>
  [ "${DRY_RUN:-0}" = 1 ] && return 0
  kc -n "$NS" rollout status "deploy/$1" --timeout="$TIMEOUT" | sed 's/^/  /' \
    || fail "$1 no quedo listo en $TIMEOUT. Revisa:  bash scripts/status.sh  y  kubectl -n $NS describe deploy/$1"
}

# ---- Componentes ----
deploy_infrastructure() {
  step "infrastructure"
  # 1) namespace primero: el Secret necesita que exista
  kc apply "${DRY[@]}" -f - < "$PROJECT_ROOT/infrastructure/namespace/namespace.yaml" | sed 's/^/  /'
  # 2) Secret (archivo local fuera de Git). Si no hay archivo pero ya existe en el cluster, se respeta.
  local secret="$PROJECT_ROOT/infrastructure/secrets/postgres-secret.yaml"
  if [ -f "$secret" ]; then
    kc apply "${DRY[@]}" -f - < "$secret" | sed 's/^/  /'
  elif exists secret postgres-credentials; then
    ok "Secret postgres-credentials ya existe en el cluster (no hay archivo local; no se modifica)"
  else
    fail "Falta infrastructure/secrets/postgres-secret.yaml. Generalo con  bash scripts/generate-secret.sh"
  fi
  # 3) almacenamiento, ConfigMaps y PostgreSQL
  apply_dir infrastructure
  step "metrics-server (necesario para los HPA)"
  apply_dir infrastructure/metrics-server
  wait_rollout postgres
  [ "${DRY_RUN:-0}" = 1 ] && { ok "migraciones: se omiten en DRY_RUN"; return; }
  step "migraciones de base de datos (idempotentes; se ejecutan como crud_admin)"
  for m in "$PROJECT_ROOT"/infrastructure/database/migrations/*.sql; do
    [ -e "$m" ] || continue
    kc -n "$NS" exec -i deploy/postgres -- sh -c 'psql -q -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB"' < "$m" 2>&1 \
      | grep -v 'already exists, skipping' | sed 's/^/  /' || true
    ok "$(basename "$m")"
  done
}

deploy_app() { # deploy_app <componente>
  local c=$1 d=${COMPONENT_DEPLOY[$1]}
  step "$c ($d)"
  case $c in
    notifications) need_infra ;;
    users|products) need_infra; want_ready notifications "los avisos de $d se perderan (el CRUD funciona igual)" ;;
    orders) need_infra; need_ready users; need_ready products
            want_ready notifications "los avisos de pedidos se perderan (el CRUD funciona igual)" ;;
    gateway) need_infra
             for s in users products orders notifications; do want_ready "$s" "/api/${s} respondera 502 hasta desplegarlo"; done ;;
    frontend) need_ready gateway ;;
  esac
  check_image "$c"
  apply_dir "${COMPONENT_DIR[$c]}"
  wait_rollout "$d"
}

detect_mode
echo "kubectl: modo $K8S_MODE$([ "$K8S_MODE" = ssh ] && echo " (via $K8S_SSH_HOST)")$([ "${DRY_RUN:-0}" = 1 ] && echo " | DRY_RUN: no se cambia nada")"
argo_guard

if [ "$COMPONENT" = all ]; then
  for c in "${ORDER[@]}"; do
    if [ "$c" = infrastructure ]; then deploy_infrastructure; else
      # en DRY_RUN nada queda desplegado: se valida cada componente sin exigir sus dependencias
      if [ "${DRY_RUN:-0}" = 1 ]; then step "$c"; apply_dir "${COMPONENT_DIR[$c]}"; else deploy_app "$c"; fi
    fi
  done
elif [ "$COMPONENT" = infrastructure ]; then deploy_infrastructure
else deploy_app "$COMPONENT"; fi

echo; echo "${C_OK}Listo: $COMPONENT$([ "${DRY_RUN:-0}" = 1 ] && echo " (simulacion)")${C_OFF}  ->  bash scripts/status.sh"
