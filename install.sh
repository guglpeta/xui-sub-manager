#!/usr/bin/env bash
set -euo pipefail

[ "$EUID" -eq 0 ] || { echo "Запустите скрипт от root (sudo bash install.sh)"; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ -d "$SCRIPT_DIR/bin" ] || { echo "Не найден каталог $SCRIPT_DIR/bin"; exit 1; }

read -rp "Ваш домен (например, sub.example.com): " DOMAIN
DOMAIN=$(printf '%s' "$DOMAIN" | tr -d '[:space:]')
[[ "$DOMAIN" =~ ^[A-Za-z0-9.-]+$ ]] || { echo "Некорректный домен."; exit 1; }

read -rp "Локальный порт JSON-подписки 3x-ui (Enter — если 3x-ui не используется): " XUI_PORT
XUI_PORT=$(printf '%s' "$XUI_PORT" | tr -d '[:space:]')
if [ -n "$XUI_PORT" ]; then
  [[ "$XUI_PORT" =~ ^[0-9]+$ ]] && [ "$XUI_PORT" -ge 1 ] && [ "$XUI_PORT" -le 65535 ] \
    || { echo "Некорректный порт 3x-ui."; exit 1; }
fi

read -rp "Порт для раздачи подписок [443]: " SUB_PORT
SUB_PORT=$(printf '%s' "${SUB_PORT:-443}" | tr -d '[:space:]')
[[ "$SUB_PORT" =~ ^[0-9]+$ ]] && [ "$SUB_PORT" -ge 1 ] && [ "$SUB_PORT" -le 65535 ] \
  || { echo "Некорректный порт подписок."; exit 1; }

read -rp "Путь для клиентских подписок [subscription]: " SUB_PATH
SUB_PATH=$(printf '%s' "${SUB_PATH:-subscription}" | tr -d '[:space:]' | sed 's#^/*##; s#/*$##')
[ -n "$SUB_PATH" ] || SUB_PATH="subscription"
[[ "$SUB_PATH" =~ ^[A-Za-z0-9/_-]+$ ]] || { echo "Некорректный путь подписок."; exit 1; }

read -rp "Путь для подписок провайдеров [frozen]: " FROZEN_PATH
FROZEN_PATH=$(printf '%s' "${FROZEN_PATH:-frozen}" | tr -d '[:space:]' | sed 's#^/*##; s#/*$##')
[ -n "$FROZEN_PATH" ] || FROZEN_PATH="frozen"
[[ "$FROZEN_PATH" =~ ^[A-Za-z0-9/_-]+$ ]] || { echo "Некорректный путь провайдеров."; exit 1; }

export DEBIAN_FRONTEND=noninteractive
NEED_PKGS=()
for pkg in jq python3 curl cron util-linux nginx certbot python3-certbot-nginx; do
  dpkg -s "$pkg" >/dev/null 2>&1 || NEED_PKGS+=("$pkg")
done
if [ ${#NEED_PKGS[@]} -gt 0 ]; then
  apt-get -o Acquire::http::Timeout=10 -o Acquire::https::Timeout=10 update || true
  apt-get -o Acquire::http::Timeout=15 -o Acquire::https::Timeout=15 install -y "${NEED_PKGS[@]}"
fi

systemctl enable --now cron
systemctl enable --now nginx

install -m 755 "$SCRIPT_DIR"/bin/*.sh /usr/local/bin/
install -m 755 "$SCRIPT_DIR"/bin/sublinks.py /usr/local/bin/

mkdir -p /etc/merge-sub /var/www/subjson /var/www/frozen /etc/nginx/merge-sub /var/backups/xui-sub-manager
chmod 700 /var/backups/xui-sub-manager

ufw_allow_port() {
  local p=$1 cmt=${2:-xui-sub-manager}
  command -v ufw >/dev/null 2>&1 || return 0
  LC_ALL=C ufw status 2>/dev/null | grep -qi '^Status: active' || return 0
  LC_ALL=C ufw allow "${p}/tcp" comment "$cmt" >/dev/null 2>&1 \
    || LC_ALL=C ufw allow "${p}/tcp" >/dev/null 2>&1 || true
  echo "UFW: открыт порт ${p}/tcp ($cmt)"
}

XUI_URL=""
[ -n "$XUI_PORT" ] && XUI_URL="http://127.0.0.1:$XUI_PORT/jsonjsonjson"

if [ "$SUB_PORT" = "443" ]; then
  FROZEN_BASE_URL="https://$DOMAIN/$FROZEN_PATH"
else
  FROZEN_BASE_URL="https://$DOMAIN:$SUB_PORT/$FROZEN_PATH"
fi

SETTINGS_FILE="/etc/merge-sub/settings.conf"
WRITE_SETTINGS=1
if [ -f "$SETTINGS_FILE" ]; then
  read -rp "Файл $SETTINGS_FILE уже существует. Перезаписать настройки по умолчанию? [y/N]: " OVERWRITE_CONF
  [[ "${OVERWRITE_CONF,,}" =~ ^(y|д)$ ]] || WRITE_SETTINGS=0
fi

if [ "$WRITE_SETTINGS" = 1 ]; then
  PUBLIC_HOST="$DOMAIN"
  FROZEN_BASE="$FROZEN_BASE_URL"
  XUI="$XUI_URL"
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
  BACKUP_DIR="/var/backups/xui-sub-manager"
  BACKUP_KEEP=14

  {
    echo "# Конфигурация xui-sub-manager"
    for k in PUBLIC_HOST SUB_PORT SUB_PATH FROZEN_PATH FROZEN_BASE XUI CURL_INSECURE \
             TITLE ANNOUNCE INTERVAL SUPPORT_URL WEB_URL \
             FROZEN_PROXY FROZEN_LIVE_TTL FROZEN_FAIL_TTL FROZEN_TIMEOUT \
             FROZEN_COMPACT FROZEN_COMPACT_MIN FROZEN_COMPACT_DIRECT FROZEN_COMPACT_BLOCK \
             FROZEN_FREEZE_DAYS FROZEN_UA FROZEN_DEV_OS FROZEN_DEV_VER FROZEN_DEV_MODEL \
             BACKUP_DIR BACKUP_KEEP; do
      printf '%s=%q\n' "$k" "${!k}"
    done
  } > "$SETTINGS_FILE"
  chmod 600 "$SETTINGS_FILE"
fi

if command -v ufw >/dev/null 2>&1; then
  if LC_ALL=C ufw status 2>/dev/null | grep -qi '^Status: active'; then
    ufw_allow_port "$SUB_PORT" "xui-sub-manager"
  else
    echo "UFW установлен, но не активен — правила не добавлялись."
  fi
fi

# --- Автоматическая настройка Nginx ---
DOMAIN_RE=${DOMAIN//./\\.}
EXISTING_CONF=$(grep -RlE "server_name[[:space:]]+([^;]*[[:space:]])?${DOMAIN_RE}([[:space:]]|;)" \
  /etc/nginx/sites-enabled/ /etc/nginx/conf.d/ 2>/dev/null \
  | grep -vF "merge-sub-${DOMAIN}.conf" | head -n1 || true)

XUI_BLOCK=""
if [ -n "$XUI_PORT" ]; then
  XUI_BLOCK="
    location /${SUB_PATH}/ {
        proxy_pass http://127.0.0.1:${XUI_PORT}/sub/;
        proxy_set_header Host \$host;
        proxy_set_header X-Forwarded-Host \$host;
    }"
fi

NGX_AVAIL="/etc/nginx/sites-available/merge-sub-${DOMAIN}.conf"
NGX_ENAB="/etc/nginx/sites-enabled/merge-sub-${DOMAIN}.conf"

if [ -n "$EXISTING_CONF" ]; then
  REAL_CONF=$(readlink -f "$EXISTING_CONF" 2>/dev/null || printf '%s' "$EXISTING_CONF")
  echo "Найден существующий конфиг Nginx для $DOMAIN: $REAL_CONF"

  if grep -qE "listen[[:space:]]+(\[::\]:)?${SUB_PORT}([[:space:];]|$)" "$REAL_CONF"; then
    if ! grep -q 'merge-sub/\*\.conf' "$REAL_CONF"; then
      BAK_FILE="/etc/merge-sub/nginx-orig-$(basename "$REAL_CONF").bak"
      cp "$REAL_CONF" "$BAK_FILE"
      XUI_FALLBACK=""
      if [ -n "$XUI_PORT" ] && ! grep -q "location /${SUB_PATH}/" "$REAL_CONF"; then
        XUI_FALLBACK="\n    location /${SUB_PATH}/ {\n        proxy_pass http://127.0.0.1:${XUI_PORT}/sub/;\n        proxy_set_header Host \$host;\n        proxy_set_header X-Forwarded-Host \$host;\n    }"
      fi
      awk -v dom="$DOMAIN_RE" -v fb="$XUI_FALLBACK" '
        { print }
        $0 ~ "server_name([[:space:]]+[^;]*[[:space:]]|[[:space:]]+)" dom "([[:space:]]|;)" && !done {
          print "    include /etc/nginx/merge-sub/*.conf;"
          if (fb != "") { gsub(/\\n/, "\n", fb); print fb }
          done=1
        }
      ' "$BAK_FILE" > "$REAL_CONF"
      echo "Директивы добавлены в $REAL_CONF (резервная копия: $BAK_FILE)."
    else
      echo "Подключение merge-sub уже присутствует в $REAL_CONF."
    fi
  else
    SSL_LINES=$(grep -E '^[[:space:]]*(ssl_certificate|ssl_certificate_key|include[[:space:]]+/etc/letsencrypt|ssl_dhparam)' "$REAL_CONF" || true)
    if [ -n "$SSL_LINES" ]; then
      cat > "$NGX_AVAIL" <<EOF
server {
    listen ${SUB_PORT} ssl;
    listen [::]:${SUB_PORT} ssl;
    server_name $DOMAIN;

$SSL_LINES

    include /etc/nginx/merge-sub/*.conf;
$XUI_BLOCK
}
EOF
      ln -sf "$NGX_AVAIL" "$NGX_ENAB"
      echo "Создан отдельный конфиг $NGX_AVAIL на порту ${SUB_PORT} с существующими SSL-сертификатами."
    else
      echo "⚠ В $REAL_CONF не найдены SSL-сертификаты и не открыт порт $SUB_PORT — настройте SSL/listen для $SUB_PORT вручную."
    fi
  fi
else
  cat > "$NGX_AVAIL" <<EOF
server {
    listen 80;
    server_name $DOMAIN;

    include /etc/nginx/merge-sub/*.conf;
$XUI_BLOCK
}
EOF
  ln -sf "$NGX_AVAIL" "$NGX_ENAB"
  nginx -t && systemctl reload nginx

  echo
  read -rp "Выпустить бесплатный SSL-сертификат Let's Encrypt через Certbot для $DOMAIN? [Y/n]: " DO_SSL
  if [[ ! "${DO_SSL,,}" =~ ^(n|н)$ ]]; then
    ufw_allow_port 80 "xui-sub-manager-http"
    certbot --nginx -d "$DOMAIN" --non-interactive --agree-tos --register-unsafely-without-email --redirect || {
      echo "⚠ Certbot не смог автоматически выпустить сертификат (проверь DNS A-запись домена и доступность 80 порта)."
    }
    if [ "$SUB_PORT" != "443" ] && grep -qE "listen[[:space:]]+(\[::\]:)?443[[:space:]]+ssl" "$NGX_AVAIL"; then
      sed -i -E "s/(listen[[:space:]]+(\[::\]:)?)443([[:space:]]+ssl)/\1${SUB_PORT}\3/g" "$NGX_AVAIL"
    fi
  fi
fi

if nginx -t; then
  systemctl reload nginx
  echo "Nginx успешно настроен и перезагружен."
else
  echo "⚠ Ошибка проверки конфигурации Nginx (nginx -t). Проверьте конфиг вручную."
fi

# --- Настройка Cron (строго последовательно, без гонок) ---
(crontab -l 2>/dev/null | grep -vE 'merge-json\.sh|freeze-sub\.sh' || true; \
 echo "*/10 * * * * /usr/local/bin/freeze-sub.sh --refresh >/dev/null 2>&1; /usr/local/bin/merge-json.sh >/dev/null 2>&1") | crontab -

echo
echo "Установка завершена! Запустите 'sub.sh' для управления подписками."
