#!/usr/bin/env bash
# Резервное копирование и восстановление подписок, клиентов, прокси и настроек xui-sub-manager.
#   backup.sh                  — интерактивное меню
#   backup.sh --create [метка] — создать бэкап сейчас
#   backup.sh --auto           — создать авто-бэкап и удалить старые по ротации (для cron)
#   backup.sh --list           — список доступных бэкапов
#   backup.sh --restore ФАЙЛ   — восстановить из указанного архива
#   backup.sh --prune [N]      — оставить только N последних регулярных бэкапов
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIR=/etc/merge-sub
SETTINGS=$DIR/settings.conf
SUBJSON_DIR=/var/www/subjson
FROZEN_DIR=/var/www/frozen
BACKUP_DIR=/var/backups/xui-sub-manager
BACKUP_KEEP=14

MERGE=/usr/local/bin/merge-json.sh
FREEZE=/usr/local/bin/freeze-sub.sh
[ -x "$MERGE" ]  || MERGE="$SCRIPT_DIR/merge-json.sh"
[ -x "$FREEZE" ] || FREEZE="$SCRIPT_DIR/freeze-sub.sh"

[ -f "$SETTINGS" ] && . "$SETTINGS"
BACKUP_DIR=${BACKUP_DIR:-/var/backups/xui-sub-manager}
BACKUP_KEEP=${BACKUP_KEEP:-14}

mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"

acquire_locks() {
  exec 9>/run/merge-json.lock
  flock -w 30 9 || { echo "Не удалось дождаться блокировки merge-json.sh" >&2; return 1; }
  exec 8>/run/freeze-sub.lock
  flock -w 30 8 || { echo "Не удалось дождаться блокировки freeze-sub.sh" >&2; return 1; }
}

release_locks() {
  flock -u 8 2>/dev/null || true
  flock -u 9 2>/dev/null || true
}

create_backup() {
  local prefix=${1:-sub-backup} label=${2:-} ts fname out paths=() p
  label=$(printf '%s' "$label" | tr -cd 'A-Za-z0-9._-')
  ts=$(date +%Y-%m-%d_%H-%M-%S)
  if [ -n "$label" ]; then
    fname="${prefix}-${ts}-${label}.tar.gz"
  else
    fname="${prefix}-${ts}.tar.gz"
  fi
  out="$BACKUP_DIR/$fname"

  for p in etc/merge-sub var/www/subjson var/www/frozen; do
    [ -e "/$p" ] && paths+=("$p")
  done
  [ ${#paths[@]} -gt 0 ] || { echo "Нечего сохранять — каталог $DIR не найден." >&2; return 1; }

  acquire_locks
  tar -C / --exclude="${BACKUP_DIR#/}" -czf "$out.tmp" "${paths[@]}"
  chmod 600 "$out.tmp"
  mv "$out.tmp" "$out"
  release_locks

  CREATED_BACKUP="$out"
  echo "Создан бэкап: $out ($(du -h "$out" | cut -f1))"
}

prune_backups() {
  local keep=${1:-$BACKUP_KEEP} files=() f idx=0 removed=0
  [[ "$keep" =~ ^[0-9]+$ ]] && [ "$keep" -ge 1 ] || { echo "Нужно число >= 1." >&2; return 1; }
  mapfile -t files < <(
    find "$BACKUP_DIR" -maxdepth 1 -type f -name 'sub-backup-*.tar.gz' -printf '%T@ %p\n' 2>/dev/null \
      | sort -rn | awk '{print $2}'
  )
  for f in "${files[@]+"${files[@]}"}"; do
    idx=$((idx + 1))
    if [ "$idx" -gt "$keep" ]; then
      rm -f "$f"
      removed=$((removed + 1))
    fi
  done
  [ "$removed" -gt 0 ] && echo "Удалено старых бэкапов: $removed (оставлено последних: $keep)." || true
}

list_files() {
  find "$BACKUP_DIR" -maxdepth 1 -type f -name '*.tar.gz' -printf '%T@ %p\n' 2>/dev/null \
    | sort -rn | awk '{print $2}'
}

show_list() {
  local files=() i=0 f sz dt
  mapfile -t files < <(list_files)
  echo
  echo "=== Бэкапы ($BACKUP_DIR) ==="
  if [ ${#files[@]} -eq 0 ]; then
    echo "(бэкапов пока нет)"
    return 0
  fi
  for f in "${files[@]}"; do
    i=$((i + 1))
    sz=$(du -h "$f" | cut -f1)
    dt=$(date -d "@$(stat -c %Y "$f")" '+%d.%m.%Y %H:%M:%S')
    printf '%2d. %-42s  %6s  (%s)\n' "$i" "$(basename "$f")" "$sz" "$dt"
  done
}

inspect_archive() {
  local arch=$1 tmp c_cnt p_cnt f_cnt
  tmp=$(mktemp -d)
  tar -xzf "$arch" -C "$tmp" etc/merge-sub 2>/dev/null || true
  c_cnt=0; p_cnt=0; f_cnt=0
  [ -f "$tmp/etc/merge-sub/clients.txt" ] && c_cnt=$(grep -cvE '^\s*(#|$)' "$tmp/etc/merge-sub/clients.txt" || true)
  [ -f "$tmp/etc/merge-sub/local.json" ]  && p_cnt=$(jq length "$tmp/etc/merge-sub/local.json" 2>/dev/null || echo 0)
  [ -f "$tmp/etc/merge-sub/frozen.txt" ]  && f_cnt=$(grep -c . "$tmp/etc/merge-sub/frozen.txt" || true)
  rm -rf "$tmp"
  echo "Содержимое: клиентов — $c_cnt, своих прокси — $p_cnt, подписок провайдеров — $f_cnt"
}

restore_backup() {
  local arch=$1 force=${2:-0} tmp ans
  [ -f "$arch" ] || { echo "Файл не найден: $arch" >&2; return 1; }

  # Проверка целостности и безопасности путей внутри архива
  if ! tar -tzf "$arch" >/dev/null 2>&1; then
    echo "Архив повреждён: $arch" >&2
    return 1
  fi
  if tar -tzf "$arch" | grep -qE '^/|\.\.(/|$)'; then
    echo "Отклонено: архив содержит небезопасные пути." >&2
    return 1
  fi
  if ! tar -tzf "$arch" | grep -q '^etc/merge-sub'; then
    echo "Отклонено: в архиве нет каталога etc/merge-sub." >&2
    return 1
  fi

  inspect_archive "$arch"
  if [ "$force" != 1 ]; then
    read -rp "Восстановить состояние из «$(basename "$arch")»? Текущие данные будут заменены [y/N]: " ans || return 0
    [[ "${ans,,}" =~ ^(y|д)$ ]] || { echo "Отменено."; return 0; }
  fi

  if [ -d "$DIR" ] && [ -n "$(ls -A "$DIR" 2>/dev/null)" ]; then
    echo "Создаю страховочный бэкап перед восстановлением..."
    create_backup "pre-restore"
  fi

  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' RETURN
  tar -xzf "$arch" -C "$tmp"
  [ -d "$tmp/etc/merge-sub" ] || { echo "Ошибка распаковки etc/merge-sub." >&2; return 1; }

  acquire_locks
  rm -rf "$DIR"
  cp -a "$tmp/etc/merge-sub" "$DIR"
  chmod 700 "$DIR"
  [ -f "$DIR/settings.conf" ] && chmod 600 "$DIR/settings.conf"
  [ -d "$DIR/subs-raw" ] && find "$DIR/subs-raw" -type f -exec chmod 600 {} +

  rm -rf "$SUBJSON_DIR"
  if [ -d "$tmp/var/www/subjson" ]; then
    cp -a "$tmp/var/www/subjson" "$SUBJSON_DIR"
  else
    mkdir -p "$SUBJSON_DIR"
  fi

  rm -rf "$FROZEN_DIR"
  if [ -d "$tmp/var/www/frozen" ]; then
    cp -a "$tmp/var/www/frozen" "$FROZEN_DIR"
  else
    mkdir -p "$FROZEN_DIR"
  fi
  release_locks

  echo "Данные восстановлены. Синхронизирую Nginx и подписки..."
  [ -x "$FREEZE" ] && "$FREEZE" --nginx || true
  [ -x "$MERGE" ] && "$MERGE" || true
  echo "Готово."
}

cron_line() {
  crontab -l 2>/dev/null | grep -E 'backup\.sh' | head -n1 || true
}

menu_cron() {
  local cur c sched cmd
  cmd="/usr/local/bin/backup.sh --auto >/dev/null 2>&1"
  while true; do
    cur=$(cron_line)
    echo
    echo "=== Автобэкапы (cron) ==="
    echo "Текущая задача: ${cur:-отсутствует}"
    echo "Хранить регулярных бэкапов: $BACKUP_KEEP шт."
    echo
    echo "1) Ежедневно в 04:00   2) Раз в неделю (вс 04:00)   3) Отключить автобэкап"
    echo "4) Сколько хранить (сейчас $BACKUP_KEEP)   0) Назад"
    read -rp "> " c || break
    case "$c" in
      1) sched="0 4 * * *"
         (crontab -l 2>/dev/null | grep -vE 'backup\.sh' || true; echo "$sched $cmd") | crontab -
         echo "Включено: ежедневно в 04:00" ;;
      2) sched="0 4 * * 0"
         (crontab -l 2>/dev/null | grep -vE 'backup\.sh' || true; echo "$sched $cmd") | crontab -
         echo "Включено: по воскресеньям в 04:00" ;;
      3) (crontab -l 2>/dev/null | grep -vE 'backup\.sh' || true) | crontab -
         echo "Автобэкап отключён." ;;
      4) read -rp "Сколько регулярных бэкапов хранить [$BACKUP_KEEP]: " n || continue
         n=$(printf '%s' "$n" | tr -d '[:space:]')
         [ -n "$n" ] || continue
         if [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -ge 1 ]; then
           BACKUP_KEEP=$n
           if [ -f "$SETTINGS" ]; then
             tmp=$(mktemp)
             if grep -q '^BACKUP_KEEP=' "$SETTINGS"; then
               sed "s/^BACKUP_KEEP=.*/BACKUP_KEEP=$BACKUP_KEEP/" "$SETTINGS" > "$tmp"
             else
               cat "$SETTINGS" > "$tmp"
               printf 'BACKUP_KEEP=%q\n' "$BACKUP_KEEP" >> "$tmp"
             fi
             chmod 600 "$tmp" && mv "$tmp" "$SETTINGS"
           fi
           echo "Сохранено: хранить $BACKUP_KEEP шт."
         else
           echo "Нужно целое число >= 1."
         fi ;;
      0|q|"") break ;;
      *) echo "?" ;;
    esac
  done
}

pick_archive() {
  local files=() k
  mapfile -t files < <(list_files)
  [ ${#files[@]} -gt 0 ] || { echo "Бэкапов нет."; return 1; }
  read -rp "Номер бэкапа (или путь к .tar.gz): " k || return 1
  [ -n "$k" ] || return 1
  if [ -f "$k" ]; then
    PICKED=$k
    return 0
  fi
  [[ "$k" =~ ^[0-9]+$ ]] && [ "$k" -ge 1 ] && [ "$k" -le "${#files[@]}" ] \
    || { echo "Нет такого номера."; return 1; }
  PICKED=${files[$((k-1))]}
}

# ---------------- CLI-режимы ----------------
case "${1:-}" in
  --create)
    create_backup "manual" "${2:-}"
    exit 0
    ;;
  --auto)
    create_backup "sub-backup" >/dev/null
    prune_backups "$BACKUP_KEEP" >/dev/null
    exit 0
    ;;
  --list)
    show_list
    exit 0
    ;;
  --prune)
    prune_backups "${2:-$BACKUP_KEEP}"
    exit 0
    ;;
  --restore)
    arg=${2:?укажи файл или номер бэкапа}
    if [ -f "$arg" ]; then
      restore_backup "$arg" 1
    else
      mapfile -t files < <(list_files)
      [[ "$arg" =~ ^[0-9]+$ ]] && [ "$arg" -ge 1 ] && [ "$arg" -le "${#files[@]}" ] \
        || { echo "Не найден бэкап: $arg" >&2; exit 1; }
      restore_backup "${files[$((arg-1))]}" 1
    fi
    exit 0
    ;;
esac

# ---------------- Меню ----------------
while true; do
  show_list
  echo
  echo "Автобэкап: $([ -n "$(cron_line)" ] && echo "вкл ($(cron_line | awk '{print $1,$2,$3,$4,$5}'))" || echo "выкл") | Хранится до: $BACKUP_KEEP шт."
  echo
  echo "1) Создать бэкап сейчас   2) Восстановить из бэкапа   3) Удалить бэкап"
  echo "4) Очистить старые        5) Расписание автобэкапа     0) Назад"
  read -rp "> " c || exit 0
  case "$c" in
    1) read -rp "Метка (необязательно, например before-edit): " lbl || continue
       create_backup "manual" "$lbl" ;;
    2) pick_archive && restore_backup "$PICKED" || true ;;
    3) if pick_archive; then
         read -rp "Удалить «$(basename "$PICKED")»? [y/N]: " a || continue
         [[ "${a,,}" =~ ^(y|д)$ ]] && { rm -f "$PICKED"; echo "Удалено."; }
       fi ;;
    4) prune_backups "$BACKUP_KEEP" ;;
    5) menu_cron ;;
    0|q|"") exit 0 ;;
    *) echo "?" ;;
  esac
done
