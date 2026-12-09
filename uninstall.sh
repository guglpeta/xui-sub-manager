#!/usr/bin/env bash
set -euo pipefail

[ "$EUID" -eq 0 ] || { echo "Запустите скрипт от root (sudo bash uninstall.sh)"; exit 1; }

SETTINGS=/etc/merge-sub/settings.conf
SUB_PORT=""
PUBLIC_HOST=""
BACKUP_DIR=/var/backups/xui-sub-manager
[ -f "$SETTINGS" ] && . "$SETTINGS"
BACKUP_DIR=${BACKUP_DIR:-/var/backups/xui-sub-manager}

echo "Будут удалены скрипты xui-sub-manager из /usr/local/bin, задачи cron и конфиги Nginx."
read -rp "Продолжить удаление? [y/N]: " ANS
[[ "${ANS,,}" =~ ^(y|д)$ ]] || { echo "Отменено."; exit 0; }

# 1. Удаление задач cron
if command -v crontab >/dev/null 2>&1; then
  (crontab -l 2>/dev/null | grep -vE 'merge-json\.sh|freeze-sub\.sh|backup\.sh' || true) | crontab -
  echo "Задачи cron удалены."
fi

# 2. Удаление скриптов и lock-файлов
rm -f \
  /usr/local/bin/add-proxy.sh \
  /usr/local/bin/backup.sh \
  /usr/local/bin/clients.sh \
  /usr/local/bin/freeze-sub.sh \
  /usr/local/bin/groups.sh \
  /usr/local/bin/merge-json.sh \
  /usr/local/bin/order-sub.sh \
  /usr/local/bin/proxies.sh \
  /usr/local/bin/settings.sh \
  /usr/local/bin/sub.sh \
  /usr/local/bin/tls-switch.sh \
  /usr/local/bin/sublinks.py \
  /run/merge-json.lock \
  /run/freeze-sub.lock
echo "Скрипты из /usr/local/bin удалены."

# 3. Очистка конфигов Nginx
rm -rf /etc/nginx/merge-sub
rm -f /etc/nginx/sites-enabled/merge-sub-*.conf /etc/nginx/sites-available/merge-sub-*.conf

declare -A SEEN_NGX=()
for f in /etc/nginx/sites-enabled/* /etc/nginx/sites-available/* /etc/nginx/conf.d/*.conf; do
  [ -f "$f" ] || continue
  real=$(readlink -f "$f" 2>/dev/null || printf '%s' "$f")
  [ -z "${SEEN_NGX[$real]:-}" ] || continue
  SEEN_NGX[$real]=1
  if grep -q 'merge-sub/\*\.conf' "$real" 2>/dev/null; then
    cp "$real" "${real}.bak-before-uninstall"
    grep -v 'merge-sub/\*\.conf' "${real}.bak-before-uninstall" > "$real"
    echo "Удалён include merge-sub из $real (копия: ${real}.bak-before-uninstall)"
  fi
done

if command -v nginx >/dev/null 2>&1; then
  if nginx -t >/dev/null 2>&1; then
    systemctl reload nginx 2>/dev/null || nginx -s reload || true
    echo "Конфигурация Nginx обновлена."
  else
    echo "⚠ nginx -t завершился с ошибкой — проверьте конфигурацию Nginx вручную."
  fi
fi

# 4. Закрытие порта в UFW (по желанию)
if [ -n "${SUB_PORT:-}" ] && command -v ufw >/dev/null 2>&1 \
   && LC_ALL=C ufw status 2>/dev/null | grep -qi '^Status: active'; then
  if LC_ALL=C ufw status 2>/dev/null | grep -qE "^${SUB_PORT}(/tcp)?[[:space:]]+ALLOW"; then
    [ "$SUB_PORT" = "443" ] && echo "⚠ Порт 443 может использоваться другими сайтами на сервере."
    read -rp "Удалить правило UFW для порта ${SUB_PORT}/tcp? [y/N]: " DEL_UFW
    if [[ "${DEL_UFW,,}" =~ ^(y|д)$ ]]; then
      LC_ALL=C ufw delete allow "${SUB_PORT}/tcp" >/dev/null 2>&1 || true
      echo "Правило UFW для ${SUB_PORT}/tcp удалено."
    fi
  fi
fi

# 5. Удаление данных и подписок (по желанию)
read -rp "Удалить все данные, прокси, клиентов и подписки (/etc/merge-sub, /var/www/subjson, /var/www/frozen)? [y/N]: " WIPE
if [[ "${WIPE,,}" =~ ^(y|д)$ ]]; then
  rm -rf /etc/merge-sub /var/www/subjson /var/www/frozen
  echo "Данные и файлы подписок удалены."
else
  echo "Данные сохранены в /etc/merge-sub, /var/www/subjson и /var/www/frozen."
fi

# 6. Бэкапы спрашиваются отдельно, чтобы не потерять их случайно
if [ -d "$BACKUP_DIR" ]; then
  read -rp "Удалить также каталог с бэкапами ($BACKUP_DIR)? [y/N]: " WIPE_BAK
  if [[ "${WIPE_BAK,,}" =~ ^(y|д)$ ]]; then
    rm -rf "$BACKUP_DIR"
    echo "Бэкапы удалены."
  else
    echo "Бэкапы сохранены в $BACKUP_DIR."
  fi
fi

if [ -n "${PUBLIC_HOST:-}" ] && command -v certbot >/dev/null 2>&1; then
  echo "Если SSL-сертификат больше не нужен, удалить его можно командой:"
  echo "  sudo certbot delete --cert-name $PUBLIC_HOST"
fi

echo "Удаление завершено."
