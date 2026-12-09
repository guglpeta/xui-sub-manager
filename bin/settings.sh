#!/usr/bin/env bash
# Единое управление настройками xui-sub-manager (/etc/merge-sub/settings.conf, UFW и cron).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIR=/etc/merge-sub
SETTINGS=$DIR/settings.conf
LOCAL=$DIR/local.json
GRPFILE=$DIR/groups.json
MERGE=/usr/local/bin/merge-json.sh
FREEZE=/usr/local/bin/freeze-sub.sh
[ -x "$MERGE" ]  || MERGE="$SCRIPT_DIR/merge-json.sh"
[ -x "$FREEZE" ] || FREEZE="$SCRIPT_DIR/freeze-sub.sh"

# Значения по умолчанию
PUBLIC_HOST="example.com"
SUB_PORT="443"
SUB_PATH="subscription"
FROZEN_PATH="frozen"
FROZEN_BASE=""
XUI=""
CURL_INSECURE=0

TITLE=""
ANNOUNCE=""
INTERVAL=1
SUPPORT_URL=""
WEB_URL=""

FROZEN_PROXY=""
FROZEN_LIVE_TTL=600
FROZEN_FAIL_TTL=600
FROZEN_TIMEOUT=15
FROZEN_COMPACT=1
FROZEN_COMPACT_MIN=50
FROZEN_COMPACT_DIRECT=""
FROZEN_COMPACT_BLOCK=""
FROZEN_FREEZE_DAYS=1
FROZEN_UA="Happ/3.8.1"
FROZEN_DEV_OS="Android"
FROZEN_DEV_VER="14"
FROZEN_DEV_MODEL="Pixel 8"

ALL_KEYS=(
  PUBLIC_HOST SUB_PORT SUB_PATH FROZEN_PATH FROZEN_BASE
  XUI CURL_INSECURE
  TITLE ANNOUNCE INTERVAL SUPPORT_URL WEB_URL
  FROZEN_PROXY FROZEN_LIVE_TTL FROZEN_FAIL_TTL FROZEN_TIMEOUT
  FROZEN_COMPACT FROZEN_COMPACT_MIN FROZEN_COMPACT_DIRECT FROZEN_COMPACT_BLOCK
  FROZEN_FREEZE_DAYS FROZEN_UA FROZEN_DEV_OS FROZEN_DEV_VER FROZEN_DEV_MODEL
)

mkdir -p "$DIR"
[ -f "$SETTINGS" ] && . "$SETTINGS"

recalc_frozen_base() {
  if [ "$SUB_PORT" = "443" ]; then
    FROZEN_BASE="https://$PUBLIC_HOST/$FROZEN_PATH"
  else
    FROZEN_BASE="https://$PUBLIC_HOST:$SUB_PORT/$FROZEN_PATH"
  fi
}
[ -n "$FROZEN_BASE" ] || recalc_frozen_base

save_settings() {
  local tmp k
  tmp=$(mktemp "$DIR/.settings.XXXXXX")
  {
    echo "# Конфигурация xui-sub-manager (создано settings.sh)"
    for k in "${ALL_KEYS[@]}"; do
      printf '%s=%q\n' "$k" "${!k}"
    done
  } > "$tmp"
  chmod 600 "$tmp"
  mv "$tmp" "$SETTINGS"
}
[ -f "$SETTINGS" ] || save_settings

px_text() {
  [ -n "${1:-}" ] || { echo "—"; return; }
  printf '%s' "$1" | sed -E 's#//[^/@]*@#//***@#'
}

ufw_active() {
  command -v ufw >/dev/null 2>&1 \
    && LC_ALL=C ufw status 2>/dev/null | grep -qi '^Status: active'
}

ufw_has_port() {
  LC_ALL=C ufw status 2>/dev/null | grep -qE "^$1(/tcp)?[[:space:]]+ALLOW"
}

ufw_open_port() {
  local p=$1
  if ! command -v ufw >/dev/null 2>&1; then
    echo "UFW не установлен."
    return 0
  fi
  if ! ufw_active; then
    echo "UFW не активен (правило не требуется; для добавления заранее: ufw allow ${p}/tcp)."
    return 0
  fi
  LC_ALL=C ufw allow "${p}/tcp" comment 'xui-sub-manager' >/dev/null 2>&1 \
    || LC_ALL=C ufw allow "${p}/tcp" >/dev/null 2>&1 \
    || { echo "Не удалось открыть порт ${p}/tcp в UFW."; return 1; }
  echo "UFW: открыт порт ${p}/tcp"
}

cron_line() {
  crontab -l 2>/dev/null | grep -E 'merge-json\.sh|freeze-sub\.sh' | head -n1 || true
}

cron_status() {
  local line
  line=$(cron_line)
  if [ -z "$line" ]; then
    echo "выключено"
  else
    echo "включено ($(awk '{print $1,$2,$3,$4,$5}' <<< "$line"))"
  fi
}

apply_all() {
  echo "Применяю настройки и обновляю подписки..."
  [ -x "$FREEZE" ] && "$FREEZE" --nginx || true
  [ -x "$MERGE" ] && "$MERGE" || true
}

show_summary() {
  local port_part=""
  [ "$SUB_PORT" != "443" ] && port_part=":$SUB_PORT"
  echo
  echo "=== Настройки скрипта ($SETTINGS) ==="
  echo "  Адрес раздачи:   https://${PUBLIC_HOST}${port_part}/${SUB_PATH}/<subId>"
  echo "  Провайдеры:      ${FROZEN_BASE}/<token>"
  echo "  3x-ui:           ${XUI:-отключен (standalone)}$([ "$CURL_INSECURE" = 1 ] && echo ' [insecure SSL]')"
  echo "  Профиль Happ:    название «${TITLE:-—}», интервал ${INTERVAL} ч"
  echo "  Импорт (freeze): TTL=${FROZEN_LIVE_TTL}с, таймаут=${FROZEN_TIMEOUT}с, прокси=$(px_text "$FROZEN_PROXY")"
  echo "  Сжатие доменов:  $([ "$FROZEN_COMPACT" = 1 ] && echo "вкл (от $FROZEN_COMPACT_MIN доменов)" || echo "выкл")"
  echo "  Автообновление:  $(cron_status)"
}

menu_network() {
  local v changed=0 ngx_warn=0 old_port c a
  while true; do
    echo
    echo "=== Подключение, пути, UFW и 3x-ui ==="
    echo "1) Домен (PUBLIC_HOST):         $PUBLIC_HOST"
    echo "2) Порт (SUB_PORT):             $SUB_PORT"
    echo "3) Путь клиентов (SUB_PATH):    /$SUB_PATH/"
    echo "4) Путь провайдеров:            /$FROZEN_PATH/"
    echo "5) Публичный URL провайдеров:   $FROZEN_BASE"
    echo "6) URL JSON-подписки 3x-ui:     ${XUI:-— (standalone)}"
    echo "7) Игнорировать SSL 3x-ui (-k): $([ "$CURL_INSECURE" = 1 ] && echo 'да (1)' || echo 'нет (0)')"
    echo "8) Открыть порт в UFW (сейчас ${SUB_PORT}/tcp)"
    echo "0) Назад"
    read -rp "> " c || break
    case "$c" in
      1) read -rep "Домен [$PUBLIC_HOST]: " v || continue
         v=$(printf '%s' "$v" | tr -d '[:space:]')
         [ -n "$v" ] || continue
         if [[ "$v" =~ ^[A-Za-z0-9.-]+$ ]]; then
           PUBLIC_HOST=$v; recalc_frozen_base; changed=1; ngx_warn=1
         else
           echo "  Некорректный домен."
         fi ;;
      2) read -rep "Порт [$SUB_PORT]: " v || continue
         v=$(printf '%s' "$v" | tr -d '[:space:]')
         [ -n "$v" ] || continue
         if [[ "$v" =~ ^[0-9]+$ ]] && [ "$v" -ge 1 ] && [ "$v" -le 65535 ]; then
           old_port=$SUB_PORT
           SUB_PORT=$v; recalc_frozen_base; changed=1; ngx_warn=1
           if [ "$old_port" != "$SUB_PORT" ] && ufw_active; then
             read -rp "Открыть новый порт ${SUB_PORT}/tcp в UFW? [Y/n]: " a || a=""
             if [[ ! "${a,,}" =~ ^(n|н)$ ]]; then
               ufw_open_port "$SUB_PORT"
               if [ "$old_port" != "443" ] && [ "$old_port" != "80" ] && ufw_has_port "$old_port"; then
                 read -rp "Удалить старый порт ${old_port}/tcp из UFW? [y/N]: " a || a=""
                 [[ "${a,,}" =~ ^(y|д)$ ]] && LC_ALL=C ufw delete allow "${old_port}/tcp" >/dev/null 2>&1 || true
               fi
             fi
           fi
         else
           echo "  Нужно число 1–65535."
         fi ;;
      3) read -rep "Путь клиентских подписок [$SUB_PATH]: " v || continue
         v=$(printf '%s' "$v" | tr -d '[:space:]' | sed 's#^/*##; s#/*$##')
         [ -n "$v" ] || continue
         if [[ "$v" =~ ^[A-Za-z0-9/_-]+$ ]]; then
           SUB_PATH=$v; changed=1
         else
           echo "  Допустимы только A-Za-z0-9/_-"
         fi ;;
      4) read -rep "Путь подписок провайдеров [$FROZEN_PATH]: " v || continue
         v=$(printf '%s' "$v" | tr -d '[:space:]' | sed 's#^/*##; s#/*$##')
         [ -n "$v" ] || continue
         if [[ "$v" =~ ^[A-Za-z0-9/_-]+$ ]]; then
           FROZEN_PATH=$v; recalc_frozen_base; changed=1
         else
           echo "  Допустимы только A-Za-z0-9/_-"
         fi ;;
      5) read -rep "Публичный базовый URL провайдеров (Enter — оставить, «-» — авто) [$FROZEN_BASE]: " v || continue
         v=$(printf '%s' "$v" | tr -d '[:space:]' | sed 's#/*$##')
         if [ "$v" = "-" ]; then
           recalc_frozen_base; changed=1
         elif [ -n "$v" ]; then
           [[ "$v" =~ ^https?:// ]] && { FROZEN_BASE=$v; changed=1; } || echo "  Нужен http(s)://..."
         fi ;;
      6) read -rep "URL JSON-подписки 3x-ui («-» — отключить) [${XUI:-нет}]: " v || continue
         v=$(printf '%s' "$v" | tr -d '[:space:]')
         if [ "$v" = "-" ]; then
           XUI=""; changed=1
         elif [ -n "$v" ]; then
           [[ "$v" =~ ^https?:// ]] && { XUI=${v%/}; changed=1; } || echo "  Нужен http(s)://..."
         fi ;;
      7) CURL_INSECURE=$(( 1 - CURL_INSECURE )); changed=1 ;;
      8) read -rep "Какой порт открыть в UFW [$SUB_PORT]: " v || continue
         v=$(printf '%s' "${v:-$SUB_PORT}" | tr -d '[:space:]')
         if [[ "$v" =~ ^[0-9]+$ ]] && [ "$v" -ge 1 ] && [ "$v" -le 65535 ]; then
           ufw_open_port "$v"
         else
           echo "  Нужно число 1–65535."
         fi ;;
      0|q|"") break ;;
      *) echo "?" ;;
    esac
  done
  if [ "$changed" = 1 ]; then
    save_settings
    if [ "$ngx_warn" = 1 ]; then
      echo "⚠ При смене домена/порта проверь server_name и listen в /etc/nginx/sites-available/ (и сертификат SSL)."
    fi
    apply_all
  fi
}

menu_happ() {
  local v changed=0 c
  while true; do
    echo
    echo "=== Профиль Happ по умолчанию ==="
    echo "1) Название (TITLE):        ${TITLE:-—}"
    echo "2) Описание (ANNOUNCE):     ${ANNOUNCE:-—}"
    echo "3) Интервал обновления, ч:  $INTERVAL"
    echo "4) Ссылка поддержки:        ${SUPPORT_URL:-—}"
    echo "5) Ссылка на сайт:          ${WEB_URL:-—}"
    echo "0) Назад («-» очищает текстовые поля)"
    read -rp "> " c || break
    case "$c" in
      1) read -rep "Название [$TITLE]: " v || continue
         if [ "$v" = "-" ]; then TITLE=""; changed=1
         elif [ -n "$v" ]; then
           [ "${#v}" -gt 25 ] && echo "  Внимание: Happ показывает до 25 символов (у тебя ${#v})."
           TITLE=$v; changed=1
         fi ;;
      2) read -rep "Описание [$ANNOUNCE]: " v || continue
         if [ "$v" = "-" ]; then ANNOUNCE=""; changed=1
         elif [ -n "$v" ]; then
           [ "${#v}" -gt 200 ] && echo "  Внимание: Happ показывает до 200 символов (у тебя ${#v})."
           ANNOUNCE=$v; changed=1
         fi ;;
      3) read -rep "Обновление, часов [$INTERVAL]: " v || continue
         [ -n "$v" ] || continue
         if [[ "$v" =~ ^[0-9]+$ ]] && [ "$v" -ge 1 ]; then
           INTERVAL=$v; changed=1
         else
           echo "  Нужно целое число ≥ 1."
         fi ;;
      4) read -rep "Ссылка поддержки [$SUPPORT_URL]: " v || continue
         if [ "$v" = "-" ]; then SUPPORT_URL=""; changed=1
         elif [ -n "$v" ]; then SUPPORT_URL=$v; changed=1; fi ;;
      5) read -rep "Ссылка на сайт [$WEB_URL]: " v || continue
         if [ "$v" = "-" ]; then WEB_URL=""; changed=1
         elif [ -n "$v" ]; then WEB_URL=$v; changed=1; fi ;;
      0|q|"") break ;;
      *) echo "?" ;;
    esac
  done
  if [ "$changed" = 1 ]; then
    save_settings
    [ -x "$MERGE" ] && { echo "Обновляю подписки..."; "$MERGE" || true; }
  fi
}

menu_freeze() {
  local v changed=0 c
  while true; do
    echo
    echo "=== Импорт и заморозка (freeze-sub) ==="
    echo "1) Общий прокси скачивания:      $(px_text "$FROZEN_PROXY")"
    echo "2) Кэш live-подписок (LIVE_TTL): $FROZEN_LIVE_TTL сек"
    echo "3) Пауза после ошибки (FAIL_TTL):$FROZEN_FAIL_TTL сек"
    echo "4) Таймаут скачивания:           $FROZEN_TIMEOUT сек"
    echo "5) Заморозка за N дн. до конца:  $FROZEN_FREEZE_DAYS дн."
    echo "6) User-Agent:                   $FROZEN_UA"
    echo "7) Устройство HWID (OS/ver/mod): $FROZEN_DEV_OS / $FROZEN_DEV_VER / $FROZEN_DEV_MODEL"
    echo "0) Назад"
    read -rp "> " c || break
    case "$c" in
      1) echo "Формат: socks5h://user:pass@host:port или http://host:port («-» — убрать)"
         read -rp "> " v || continue
         v=$(printf '%s' "$v" | tr -d '[:space:]')
         if [ "$v" = "-" ]; then
           FROZEN_PROXY=""; changed=1
         elif [ -n "$v" ]; then
           if [[ "$v" =~ ^(https?|socks4a?|socks5h?)://[^[:space:]]+:[0-9]+/?$ ]]; then
             FROZEN_PROXY=$v; changed=1
           else
             echo "  Неверный формат прокси."
           fi
         fi ;;
      2) read -rep "LIVE_TTL в секундах [$FROZEN_LIVE_TTL]: " v || continue
         [ -n "$v" ] || continue
         [[ "$v" =~ ^[0-9]+$ ]] && [ "$v" -ge 30 ] && { FROZEN_LIVE_TTL=$v; changed=1; } || echo "  Нужно число ≥ 30." ;;
      3) read -rep "FAIL_TTL в секундах [$FROZEN_FAIL_TTL]: " v || continue
         [ -n "$v" ] || continue
         [[ "$v" =~ ^[0-9]+$ ]] && [ "$v" -ge 30 ] && { FROZEN_FAIL_TTL=$v; changed=1; } || echo "  Нужно число ≥ 30." ;;
      4) read -rep "Таймаут в секундах [$FROZEN_TIMEOUT]: " v || continue
         [ -n "$v" ] || continue
         [[ "$v" =~ ^[0-9]+$ ]] && [ "$v" -ge 3 ] && [ "$v" -le 120 ] && { FROZEN_TIMEOUT=$v; changed=1; } || echo "  Нужно число 3–120." ;;
      5) read -rep "За сколько дней до конца замораживать [$FROZEN_FREEZE_DAYS]: " v || continue
         [ -n "$v" ] || continue
         [[ "$v" =~ ^[0-9]+$ ]] && { FROZEN_FREEZE_DAYS=$v; changed=1; } || echo "  Нужно целое число ≥ 0." ;;
      6) read -rep "User-Agent [$FROZEN_UA]: " v || continue
         [ -n "$v" ] && { FROZEN_UA=$v; changed=1; } ;;
      7) read -rep "x-device-os [$FROZEN_DEV_OS]: " v || continue
         [ -n "$v" ] && { FROZEN_DEV_OS=$v; changed=1; }
         read -rep "x-ver-os [$FROZEN_DEV_VER]: " v || continue
         [ -n "$v" ] && { FROZEN_DEV_VER=$v; changed=1; }
         read -rep "x-device-model [$FROZEN_DEV_MODEL]: " v || continue
         [ -n "$v" ] && { FROZEN_DEV_MODEL=$v; changed=1; } ;;
      0|q|"") break ;;
      *) echo "?" ;;
    esac
  done
  [ "$changed" = 1 ] && { save_settings; echo "Сохранено."; }
}

menu_compact() {
  local v changed=0 c
  while true; do
    echo
    echo "=== Сжатие длинных списков доменов (compact) ==="
    echo "1) Включено:               $([ "$FROZEN_COMPACT" = 1 ] && echo 'да (1)' || echo 'нет (0)')"
    echo "2) Порог доменов в правиле: $FROZEN_COMPACT_MIN"
    echo "3) Замена для direct:      ${FROZEN_COMPACT_DIRECT:-— (просто удалить список)}"
    echo "4) Замена для block:       ${FROZEN_COMPACT_BLOCK:-— (просто удалить список)}"
    echo "0) Назад"
    read -rp "> " c || break
    case "$c" in
      1) FROZEN_COMPACT=$(( 1 - FROZEN_COMPACT )); changed=1 ;;
      2) read -rep "Минимум доменов для очистки [$FROZEN_COMPACT_MIN]: " v || continue
         [ -n "$v" ] || continue
         [[ "$v" =~ ^[0-9]+$ ]] && [ "$v" -ge 1 ] && { FROZEN_COMPACT_MIN=$v; changed=1; } || echo "  Нужно число ≥ 1." ;;
      3) read -rep "Правило вместо direct (напр. geosite:category-ru, «-» — очистить) [$FROZEN_COMPACT_DIRECT]: " v || continue
         if [ "$v" = "-" ]; then FROZEN_COMPACT_DIRECT=""; changed=1
         elif [ -n "$v" ]; then FROZEN_COMPACT_DIRECT=$v; changed=1; fi ;;
      4) read -rep "Правило вместо block (напр. geosite:category-ads-all, «-» — очистить) [$FROZEN_COMPACT_BLOCK]: " v || continue
         if [ "$v" = "-" ]; then FROZEN_COMPACT_BLOCK=""; changed=1
         elif [ -n "$v" ]; then FROZEN_COMPACT_BLOCK=$v; changed=1; fi ;;
      0|q|"") break ;;
      *) echo "?" ;;
    esac
  done
  if [ "$changed" = 1 ]; then
    save_settings
    echo "Сохранено. Для применения к уже скачанным подпискам провайдеров используй «Перекачать» или обнови клиентов."
  fi
}

menu_cron() {
  local cur v sched cmd c
  cmd="/usr/local/bin/freeze-sub.sh --refresh >/dev/null 2>&1; /usr/local/bin/merge-json.sh >/dev/null 2>&1"
  while true; do
    cur=$(cron_line)
    echo
    echo "=== Автообновление (cron) ==="
    echo "Текущая задача: ${cur:-отсутствует}"
    echo
    echo "1) Задать интервал (в минутах: 1–59, 60, 120, 180, 360, 720, 1440)"
    echo "2) Отключить автообновление"
    echo "0) Назад"
    read -rp "> " c || break
    case "$c" in
      1) read -rp "Интервал в минутах [10]: " v || continue
         v=$(printf '%s' "${v:-10}" | tr -d '[:space:]')
         [[ "$v" =~ ^[0-9]+$ ]] && [ "$v" -ge 1 ] && [ "$v" -le 1440 ] || { echo "  Нужно число от 1 до 1440."; continue; }
         if [ "$v" -eq 1 ]; then
           sched="* * * * *"
         elif [ "$v" -le 59 ]; then
           sched="*/$v * * * *"
         elif [ "$v" -eq 60 ]; then
           sched="0 * * * *"
         elif [ $(( v % 60 )) -eq 0 ] && [ "$v" -le 720 ]; then
           sched="0 */$((v / 60)) * * *"
         elif [ "$v" -eq 1440 ]; then
           sched="0 0 * * *"
         else
           echo "  Для интервала больше часа укажи кратное 60 (120, 180, 240, 360, 720, 1440)."
           continue
         fi
         (crontab -l 2>/dev/null | grep -vE 'merge-json\.sh|freeze-sub\.sh' || true; echo "$sched $cmd") | crontab -
         echo "Установлено: $sched" ;;
      2) (crontab -l 2>/dev/null | grep -vE 'merge-json\.sh|freeze-sub\.sh' || true) | crontab -
         echo "Автообновление отключено." ;;
      0|q|"") break ;;
      *) echo "?" ;;
    esac
  done
}

run_diag() {
  local bin k=()
  echo
  echo "=== Проверка системы ==="
  for bin in jq python3 curl nginx crontab flock; do
    if command -v "$bin" >/dev/null 2>&1; then
      echo "  [OK] $bin"
    else
      echo "  [!]  $bin не найден"
    fi
  done

  if [ -f "$LOCAL" ]; then
    jq -e 'type=="array"' "$LOCAL" >/dev/null 2>&1 && echo "  [OK] $LOCAL (прокси: $(jq length "$LOCAL"))" || echo "  [!]  $LOCAL повреждён"
  else
    echo "  [--] $LOCAL отсутствует"
  fi

  if [ -f "$GRPFILE" ]; then
    jq -e 'type=="object"' "$GRPFILE" >/dev/null 2>&1 && echo "  [OK] $GRPFILE (групп: $(jq length "$GRPFILE"))" || echo "  [!]  $GRPFILE повреждён"
  else
    echo "  [--] $GRPFILE отсутствует"
  fi

  if command -v nginx >/dev/null 2>&1; then
    nginx -t >/dev/null 2>&1 && echo "  [OK] nginx -t" || { echo "  [!]  nginx -t с ошибкой:"; nginx -t || true; }
  fi

  if command -v ufw >/dev/null 2>&1; then
    if ufw_active; then
      if ufw_has_port "$SUB_PORT"; then
        echo "  [OK] UFW активен, порт ${SUB_PORT}/tcp открыт"
      else
        echo "  [!]  UFW активен, но порт ${SUB_PORT}/tcp НЕ открыт (пункт 1 → 8)"
      fi
    else
      echo "  [--] UFW не активен"
    fi
  fi

  echo "  [--] cron: $(cron_status)"

  if [ -n "$XUI" ]; then
    [ "$CURL_INSECURE" = 1 ] && k=(-k)
    if curl -sS "${k[@]+"${k[@]}"}" --connect-timeout 3 --max-time 5 -o /dev/null "$XUI/"; then
      echo "  [OK] 3x-ui отвечает ($XUI)"
    else
      echo "  [!]  3x-ui не отвечает по $XUI"
    fi
  fi
}

while true; do
  show_summary
  echo
  echo "1) Подключение, пути, UFW и 3x-ui   2) Профиль Happ по умолчанию"
  echo "3) Импорт и заморозка (freeze)     4) Сжатие доменов маршрутизации"
  echo "5) Расписание cron                 6) Диагностика системы"
  echo "7) Применить и обновить подписки   0) Назад"
  read -rp "> " c || exit 0
  case "$c" in
    1) menu_network ;;
    2) menu_happ ;;
    3) menu_freeze ;;
    4) menu_compact ;;
    5) menu_cron ;;
    6) run_diag ;;
    7) apply_all ;;
    0|q|"") exit 0 ;;
    *) echo "?" ;;
  esac
done
