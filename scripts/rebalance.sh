#!/usr/bin/env bash
# Reparte los Pods de la aplicacion (crud-lab) entre los dos workers, sin cortar el servicio.
#
# Para que: Kubernetes no re-equilibra solo. Al encender el laboratorio en frio, todo cae en el
# worker que queda listo primero. Este script mueve Pods de uno en uno hasta que la diferencia
# entre workers sea de 1 como maximo y ninguna app con 2+ replicas tenga todas en el mismo nodo.
#
# Como mueve sin corte:
#   - Servicio con 1 replica: "rollout restart" (maxUnavailable 0: el Pod nuevo arranca antes de
#     quitar el viejo; la regla topologySpreadConstraints lo manda al worker con menos carga).
#   - Servicio con 2+ replicas: borra UNA replica del nodo cargado; las demas siguen atendiendo.
#   - PostgreSQL nunca se mueve: su volumen local esta en worker1.
# Es compatible con Argo CD: no cambia nada que este en Git.
#
# Uso:  scripts/rebalance.sh            (DRY_RUN=1 solo muestra el plan; MAX_MOVES=6 por defecto)
set -euo pipefail
source "$(dirname "$0")/lib/common.sh"
detect_mode

MAX_MOVES=${MAX_MOVES:-6}
SEL="app.kubernetes.io/part-of=crud-lab"
MOVABLE=(users-service orders-service products-service notifications-service api-gateway frontend)
W1=${WORKERS[0]}; W2=${WORKERS[1]}

# Lineas "nodo app pod" de los Pods en marcha (sin los que se estan borrando)
snapshot() {
  kc -n "$NS" get pods -l "$SEL" -o jsonpath='{range .items[*]}{.spec.nodeName} {.metadata.labels.app\.kubernetes\.io/name} {.metadata.name} {.status.phase} {.metadata.deletionTimestamp}{"\n"}{end}' \
    | awk '$4=="Running" && $5=="" {print $1, $2, $3}'
}
count() { echo "$SNAP" | awk -v n="$1" '$1==n' | wc -l | tr -d ' '; }
show() {
  echo "$SNAP" | awk '{a[$1]=a[$1] " " $2} END{for(n in a) print "  " n ":" a[n]}' | sort
  echo "  Total -> $W1: $(count "$W1")   $W2: $(count "$W2")"
}

step "Nodos"
for w in "$W1" "$W2"; do
  st=$(kc get node "$w" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}')
  [ "$st" = True ] || fail "$w no esta Ready: espera a que los dos workers esten listos"
  ok "$w Ready"
done

SNAP=$(snapshot)
step "Reparto actual"; show

moves=0
while :; do
  c1=$(count "$W1"); c2=$(count "$W2")
  if [ "$c1" -gt "$c2" ]; then heavy=$W1; light=$W2; else heavy=$W2; light=$W1; fi
  diff=$(( c1 > c2 ? c1 - c2 : c2 - c1 ))

  # 1) App con 2+ replicas todas en el mismo nodo: si ese nodo cae, la app se cae completa
  action=""; target=""
  for app in "${MOVABLE[@]}"; do
    total=$(echo "$SNAP" | awk -v a="$app" '$2==a' | wc -l | tr -d ' ')
    nodes=$(echo "$SNAP" | awk -v a="$app" '$2==a {print $1}' | sort -u | wc -l | tr -d ' ')
    if [ "$total" -ge 2 ] && [ "$nodes" -eq 1 ]; then
      action=delete; target=$(echo "$SNAP" | awk -v a="$app" '$2==a {print $3; exit}')
      reason="$app tiene sus $total replicas en el mismo nodo"; break
    fi
  done

  # 2) Diferencia de mas de 1 Pod entre workers: mover uno del cargado
  if [ -z "$action" ] && [ "$diff" -gt 1 ]; then
    for app in "${MOVABLE[@]}"; do
      onheavy=$(echo "$SNAP" | awk -v a="$app" -v n="$heavy" '$2==a && $1==n' | wc -l | tr -d ' ')
      [ "$onheavy" -eq 0 ] && continue
      total=$(echo "$SNAP" | awk -v a="$app" '$2==a' | wc -l | tr -d ' ')
      if [ "$total" -eq 1 ]; then action=restart; target=$app
      else action=delete; target=$(echo "$SNAP" | awk -v a="$app" -v n="$heavy" '$2==a && $1==n {print $3; exit}'); fi
      reason="$heavy tiene $diff Pods mas que $light"; break
    done
  fi

  if [ -z "$action" ]; then step "Resultado"; ok "Equilibrado: diferencia de $diff Pod(s) entre workers y ninguna app con todas sus replicas en un nodo"; break; fi
  if [ "$moves" -ge "$MAX_MOVES" ]; then warn "Se alcanzo MAX_MOVES=$MAX_MOVES sin terminar de equilibrar"; break; fi
  moves=$((moves + 1))

  step "Movimiento $moves: $reason"
  if [ "${DRY_RUN:-0}" = 1 ]; then
    [ "$action" = restart ] && echo "  (DRY_RUN) kubectl rollout restart deploy/$target" || echo "  (DRY_RUN) kubectl delete pod $target"
    warn "DRY_RUN: no se cambio nada; el plan siguiente depende de donde caiga este Pod"; break
  fi
  if [ "$action" = restart ]; then
    kc -n "$NS" rollout restart "deploy/$target" >/dev/null
    kc -n "$NS" rollout status "deploy/$target" --timeout=180s | tail -1
  else
    app=$(echo "$SNAP" | awk -v p="$target" '$3==p {print $2}')
    kc -n "$NS" delete pod "$target" --wait=false >/dev/null && echo "  Pod $target borrado"
    sleep 5
    kc -n "$NS" rollout status "deploy/$app" --timeout=180s | tail -1
  fi
  sleep 10                      # deja terminar al Pod viejo antes de volver a contar
  SNAP=$(snapshot)
  show
done

step "Salud del CRUD"
if curl -s -m 10 "$NODE_URL/api/health" | grep -q '"status":"ok"'; then ok "$NODE_URL/api/health responde ok"
else warn "$NODE_URL/api/health no respondio ok (revisa con scripts/status.sh)"; fi
