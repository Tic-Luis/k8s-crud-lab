#!/usr/bin/env bash
# Genera un token temporal del usuario de SOLO LECTURA "visor" para entrar a Headlamp.
# Uso:  scripts/headlamp-token.sh [duracion]     (por defecto 8h; ej. 30m, 24h)
# Panel: http://192.168.56.11:30090  -> pegar el token en "Use A Token"
# El token caduca solo; no se guarda en ningun archivo ni en Git.
set -euo pipefail
source "$(dirname "$0")/lib/common.sh"
detect_mode
DURATION=${1:-8h}
kc -n headlamp create token visor --duration="$DURATION"
