#!/usr/bin/env bash
# Prueba de punta a punta del CRUD y las notificaciones, entrando por el frontend (nginx -> api-gateway).
# Uso:  bash scripts/test-api.sh [URL]
#   Kubernetes:      bash scripts/test-api.sh                         (http://192.168.56.11:30080)
#   docker compose:  bash scripts/test-api.sh http://127.0.0.1:8088
# Crea sus propios registros, los verifica y los borra al final. No toca los datos existentes.
BASE="${1:-${NODE_URL:-http://192.168.56.11:30080}}/api"
PASS=0; FAIL=0
TAG="prueba$(date +%s)"                     # sufijo unico: se puede ejecutar varias veces seguidas

check() { # check <descripcion> <codigo-esperado> <metodo> <ruta> [json]
  local desc=$1 want=$2 method=$3 path=$4 body=$5
  local out code
  out=$(curl -s -m 20 -w '\n%{http_code}' -X "$method" -H 'Content-Type: application/json' ${body:+-d "$body"} "$BASE$path")
  code=$(tail -n1 <<<"$out"); BODY=$(sed '$d' <<<"$out")
  if [ "$code" = "$want" ]; then PASS=$((PASS+1)); printf '  [OK]    %-52s %s\n' "$desc" "$code"
  else FAIL=$((FAIL+1)); printf '  [FALLA] %-52s %s (esperado %s) %s\n' "$desc" "$code" "$want" "$BODY"; fi
}
field() { sed -E "s/.*\"$1\":(\"?)([^,\"}]*)\1.*/\2/" <<<"$BODY"; }
expect() { # expect <descripcion> <esperado> <obtenido>
  if [ "$2" = "$3" ]; then PASS=$((PASS+1)); printf '  [OK]    %-52s %s\n' "$1" "$3"
  else FAIL=$((FAIL+1)); printf '  [FALLA] %-52s %s (esperado %s)\n' "$1" "$3" "$2"; fi
}

echo "Probando $BASE"
echo "== Salud";     check "GET /api/health (5 microservicios arriba)" 200 GET /health
check "resumen de notificaciones" 200 GET /notifications/summary; N0=$(field total)

echo "== Usuarios"
check "crear usuario"                          201 POST /users "{\"name\":\"Ana Lopez\",\"email\":\"ana.$TAG@ejemplo.com.mx\"}"; U=$(field id)
check "email duplicado -> 409"                 409 POST /users "{\"name\":\"Otra\",\"email\":\"ana.$TAG@ejemplo.com.mx\"}"
check "email invalido -> 400"                  400 POST /users '{"name":"X Y","email":"no-es-email"}'
check "consultar usuario $U"                   200 GET  "/users/$U"
check "actualizar usuario $U"                  200 PUT  "/users/$U" "{\"name\":\"Ana Lopez Ruiz\",\"email\":\"ana.$TAG@ejemplo.com.mx\"}"

echo "== Productos"
check "crear producto"                         201 POST /products '{"name":"Teclado de prueba","description":"Mecanico","price":899.5,"stock":10}'; P=$(field id)
check "precio negativo -> 400"                 400 POST /products '{"name":"Malo","price":-1,"stock":1}'
check "actualizar producto $P"                 200 PUT  "/products/$P" '{"name":"Teclado de prueba","description":"Mecanico RGB","price":950,"stock":8}'
check "listar productos"                       200 GET  /products

echo "== Pedidos"
check "crear pedido (3 x 950)"                 201 POST /orders "{\"user_id\":$U,\"product_id\":$P,\"quantity\":3}"; O=$(field id)
expect "total calculado por orders-service"    2850 "$(field total)"
check "pedido con usuario inexistente -> 400"  400 POST /orders "{\"user_id\":999999,\"product_id\":$P,\"quantity\":1}"
check "actualizar pedido $O a paid"            200 PUT  "/orders/$O" "{\"user_id\":$U,\"product_id\":$P,\"quantity\":2,\"status\":\"paid\"}"
check "borrar usuario con pedidos -> 409"      409 DELETE "/users/$U"
check "borrar producto con pedidos -> 409"     409 DELETE "/products/$P"

echo "== Eliminacion"
check "eliminar pedido $O"                     204 DELETE "/orders/$O"
check "pedido $O ya no existe -> 404"          404 GET  "/orders/$O"
check "eliminar producto $P"                   204 DELETE "/products/$P"
check "eliminar usuario $U"                    204 DELETE "/users/$U"
check "recurso desconocido -> 404"             404 GET  /clientes

echo "== Notificaciones"
sleep 1                                     # se registran justo despues de cada respuesta
check "resumen despues del CRUD"               200 GET /notifications/summary
# 9 operaciones exitosas: 3 altas, 3 ediciones, 3 bajas (los 409/400 no generan aviso)
expect "9 notificaciones nuevas"               9 "$(( $(field total) - N0 ))"
check "listar avisos de pedidos"               200 GET "/notifications?entity=order&limit=3"
grep -q "Pedido #$O eliminado" <<<"$BODY" && expect "aviso 'Pedido #$O eliminado' presente" si si || expect "aviso 'Pedido #$O eliminado' presente" si no
NID=$(sed -E 's/^\[\{"id":([0-9]+).*/\1/' <<<"$BODY")
check "marcar aviso $NID como leido"           200 PUT "/notifications/$NID" '{"is_read":true}'
expect "is_read = true"                        true "$(field is_read)"
check "POST externo bloqueado por el gateway"  405 POST /notifications '{"source":"users-service","entity":"user","entity_id":1,"action":"created","message":"falso"}'
check "filtro invalido -> 400"                 400 GET "/notifications?entity=cliente"

echo; echo "Resultado: $PASS correctas, $FAIL fallidas"; [ "$FAIL" = 0 ]
