#!/usr/bin/env bash
# Funciones compartidas por deploy.sh, status.sh y delete.sh. No se ejecuta solo: se carga con "source".
#
# Donde corre kubectl:
#   - Si el kubectl de esta maquina ya apunta al cluster del laboratorio (por ejemplo, ejecutas los
#     scripts dentro de k8s-master-oaxaca), se usa directamente.
#   - Si no (tu PC con Windows, donde kubectl apunta a Docker Desktop), se usa por SSH en el master:
#     los manifiestos se generan aqui con "kubectl kustomize" y se envian por la entrada estandar.
# Variables opcionales:
#   K8S_SSH_HOST   host SSH del control plane (por defecto k8s-master-oaxaca, de ~/.ssh/config)
#   K8S_MODE       local | ssh   para forzar uno de los dos modos
#   NODE_URL       URL publica del frontend para las pruebas (por defecto http://192.168.56.11:30080)

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
NS="crud-lab"
K8S_SSH_HOST="${K8S_SSH_HOST:-k8s-master-oaxaca}"
NODE_URL="${NODE_URL:-http://192.168.56.11:30080}"
WORKERS=(k8s-worker1-oaxaca k8s-worker2-oaxaca)
export MSYS_NO_PATHCONV=1   # Git Bash en Windows: no convertir rutas tipo /mnt/... en los argumentos

# Componentes: carpeta de manifiestos e imagen (vacia = no usa imagen propia)
declare -A COMPONENT_DIR=(
  [infrastructure]="infrastructure"
  [notifications]="microservices/notifications-service/kubernetes"
  [users]="microservices/users-service/kubernetes"
  [products]="microservices/products-service/kubernetes"
  [orders]="microservices/orders-service/kubernetes"
  [gateway]="microservices/api-gateway/kubernetes"
  [frontend]="frontend/kubernetes"
)
declare -A COMPONENT_DEPLOY=(
  [infrastructure]="postgres" [notifications]="notifications-service" [users]="users-service"
  [products]="products-service" [orders]="orders-service" [gateway]="api-gateway" [frontend]="frontend"
)
# Orden de despliegue de "all" (y el inverso para borrar)
ORDER=(infrastructure notifications users products orders gateway frontend)

if [ -t 1 ]; then C_OK=$'\e[32m'; C_ERR=$'\e[31m'; C_WARN=$'\e[33m'; C_BOLD=$'\e[1m'; C_OFF=$'\e[0m'
else C_OK=""; C_ERR=""; C_WARN=""; C_BOLD=""; C_OFF=""; fi
step() { echo; echo "${C_BOLD}==> $*${C_OFF}"; }
ok()   { echo "  ${C_OK}[OK]${C_OFF}    $*"; }
warn() { echo "  ${C_WARN}[AVISO]${C_OFF} $*"; }
fail() { echo "  ${C_ERR}[ERROR]${C_OFF} $*" >&2; exit 1; }

# ---- kubectl local o por SSH ----
detect_mode() {
  if [ -n "${K8S_MODE:-}" ]; then return; fi
  if command -v kubectl >/dev/null 2>&1 && kubectl get node "$K8S_SSH_HOST" --request-timeout=5s >/dev/null 2>&1; then
    K8S_MODE=local
  elif ssh -o BatchMode=yes -o ConnectTimeout=5 "$K8S_SSH_HOST" true 2>/dev/null; then
    K8S_MODE=ssh
  else
    fail "No hay acceso al cluster: ni kubectl local ni SSH a $K8S_SSH_HOST"
  fi
}

# kc <args...>: kubectl contra el cluster del laboratorio (stdin se reenvia en modo ssh)
kc() {
  if [ "$K8S_MODE" = local ]; then kubectl "$@"
  else ssh -o BatchMode=yes "$K8S_SSH_HOST" kubectl "$(printf '%q ' "$@")"; fi
}

# render <carpeta>: genera el YAML final de una kustomization (siempre en esta maquina)
render() {
  command -v kubectl >/dev/null 2>&1 || fail "Se necesita kubectl en esta maquina para generar los manifiestos (kubectl kustomize)"
  local dir="$PROJECT_ROOT/$1"
  # Git Bash: kubectl.exe es un programa de Windows y no entiende /c/Users/...: se pasa C:/Users/...
  command -v cygpath >/dev/null 2>&1 && dir=$(cygpath -m "$dir")
  kubectl kustomize "$dir"
}

exists() { kc -n "$NS" get "$1" "$2" >/dev/null 2>&1; }   # exists <tipo> <nombre>

deploy_ready() { # deploy_ready <deployment>: al menos un Pod listo
  local r; r=$(kc -n "$NS" get deploy "$1" -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)
  [ -n "$r" ] && [ "$r" -gt 0 ]
}

# Argo CD con auto-sync revierte cualquier cambio manual en los recursos que administra
argo_guard() {
  local apps
  apps=$(kc -n argocd get applications -o jsonpath='{range .items[*]}{.metadata.name}{"|"}{.spec.destination.namespace}{"|"}{.spec.syncPolicy.automated.selfHeal}{"\n"}{end}' 2>/dev/null | awk -F'|' -v ns="$NS" '$2==ns && $3=="true"{print $1}')
  [ -z "$apps" ] && return 0
  warn "Argo CD administra el namespace $NS con selfHeal (aplicacion: $(echo $apps | tr '\n' ' '))."
  warn "Lo que este script cambie a mano, Argo CD lo devolvera al estado de Git en segundos."
  if [ "${DRY_RUN:-0}" = 1 ]; then warn "DRY_RUN: solo se valida, no se cambia nada."; return 0; fi
  if [ "${FORCE:-0}" != 1 ]; then
    fail "Detenido. Usa Argo CD (git push), o ejecuta con FORCE=1 si sabes lo que haces."
  fi
  warn "FORCE=1: se continua de todos modos."
}
