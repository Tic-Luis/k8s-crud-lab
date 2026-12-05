#!/usr/bin/env bash
# Prueba de punta a punta del CRUD a traves del API Gateway.
# Uso: bash prueba-api.sh [URL]   (por defecto http://127.0.0.1:8080; en Kubernetes: http://<IP-nodo>:30080)
BASE="${1:-http://127.0.0.1:8080}/api"
PASS=0; FAIL=0
check() { # check <descripcion> <codigo-esperado> <metodo> <ruta> [json]
  local desc=$1 want=$2 method=$3 path=$4 body=$5
  local out code
  out=$(curl -s -w '\n%{http_code}' -X "$method" -H 'Content-Type: application/json' ${body:+-d "$body"} "$BASE$path")
  code=$(tail -n1 <<<"$out"); BODY=$(sed '$d' <<<"$out")
  if [ "$code" = "$want" ]; then PASS=$((PASS+1)); printf '  [OK]    %-48s %s\n' "$desc" "$code"
  else FAIL=$((FAIL+1)); printf '  [FALLA] %-48s %s (esperado %s) %s\n' "$desc" "$code" "$want" "$BODY"; fi
}
field() { sed -E "s/.*\"$1\":(\"?)([^,\"}]*)\1.*/\2/" <<<"$BODY"; }

echo "== Salud";     check "GET /api/health (todos arriba)" 200 GET /health
echo "== Usuarios"
check "crear usuario"                         201 POST /users '{"name":"Ana Lopez","email":"ana.prueba@ejemplo.com"}'; U=$(field id)
check "email duplicado -> 409"                409 POST /users '{"name":"Otra","email":"ana.prueba@ejemplo.com"}'
check "email invalido -> 400"                 400 POST /users '{"name":"X Y","email":"no-es-email"}'
check "consultar usuario $U"                  200 GET  /users/$U
check "actualizar usuario $U"                 200 PUT  /users/$U '{"name":"Ana Lopez Ruiz","email":"ana.prueba@ejemplo.com"}'
echo "== Productos"
check "crear producto"                        201 POST /products '{"name":"Teclado","description":"Mecanico","price":899.5,"stock":10}'; P=$(field id)
check "precio negativo -> 400"                400 POST /products '{"name":"Malo","price":-1,"stock":1}'
check "actualizar producto $P"                200 PUT  /products/$P '{"name":"Teclado","description":"Mecanico RGB","price":950,"stock":8}'
check "listar productos"                      200 GET  /products
echo "== Pedidos"
check "crear pedido (3 x 950)"                201 POST /orders "{\"user_id\":$U,\"product_id\":$P,\"quantity\":3}"; O=$(field id)
[ "$(field total)" = "2850" ] && { PASS=$((PASS+1)); echo "  [OK]    total calculado por orders-service = 2850"; } || { FAIL=$((FAIL+1)); echo "  [FALLA] total = $(field total)"; }
check "pedido con usuario inexistente -> 400" 400 POST /orders "{\"user_id\":999999,\"product_id\":$P,\"quantity\":1}"
check "actualizar pedido $O a paid"           200 PUT  /orders/$O "{\"user_id\":$U,\"product_id\":$P,\"quantity\":2,\"status\":\"paid\"}"
check "borrar usuario con pedidos -> 409"     409 DELETE /users/$U
check "borrar producto con pedidos -> 409"    409 DELETE /products/$P
echo "== Eliminacion"
check "eliminar pedido $O"                    204 DELETE /orders/$O
check "pedido $O ya no existe -> 404"         404 GET  /orders/$O
check "eliminar producto $P"                  204 DELETE /products/$P
check "eliminar usuario $U"                   204 DELETE /users/$U
check "recurso desconocido -> 404"            404 GET  /clientes
echo; echo "Resultado: $PASS correctas, $FAIL fallidas"; [ "$FAIL" = 0 ]
