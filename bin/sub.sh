#!/usr/bin/env bash
# Главное меню управления подписками: клиенты, прокси, группы, подписки провайдеров, порядок, настройки, бэкапы.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
B=/usr/local/bin
[ -x "$B/clients.sh" ] || B="$SCRIPT_DIR"

run_mod() {
  local script="$B/$1"
  shift
  if [ -x "$script" ]; then
    "$script" "$@" || true
  else
    echo "Не найден исполняемый скрипт: $script" >&2
  fi
}

while true; do
  echo
  echo "=== Управление подписками ==="
  echo "1) Клиенты   2) Прокси   3) Группы   4) TLS у прокси   5) Обновить подписки"
  echo "6) Подписки провайдеров   7) Подписки провайдеров у клиентов"
  echo "8) Порядок серверов у клиента   9) Настройки   10) Бэкапы   0) Выход"
  read -rp "> " c || exit 0
  case "$c" in
    1)  run_mod clients.sh ;;
    2)  run_mod proxies.sh ;;
    3)  run_mod groups.sh ;;
    4)  run_mod tls-switch.sh ;;
    5)  run_mod merge-json.sh ;;
    6)  run_mod freeze-sub.sh ;;
    7)  run_mod freeze-sub.sh --clients ;;
    8)  run_mod order-sub.sh ;;
    9)  run_mod settings.sh ;;
    10) run_mod backup.sh ;;
    0|q|"") exit 0 ;;
    *) echo "?" ;;
  esac
done
