#!/usr/bin/env bash
# Управление клиентами JSON-подписки, их приписками, названием и описанием подписки.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIR=/etc/merge-sub
CLIENTS=$DIR/clients.txt          # subId|приписка|название|описание|группы
CSUBS=$DIR/client-subs.txt
ODIR=$DIR/order
CACHE=$DIR/userinfo
GRPFILE=$DIR/groups.json
SETTINGS=$DIR/settings.conf
MERGE=/usr/local/bin/merge-json.sh
SETTINGS_SH=/usr/local/bin/settings.sh
[ -x "$MERGE" ]       || MERGE="$SCRIPT_DIR/merge-json.sh"
[ -x "$SETTINGS_SH" ] || SETTINGS_SH="$SCRIPT_DIR/settings.sh"

PUBLIC_HOST="example.com"
SUB_PORT="443"
SUB_PATH="subscription"
FROZEN_PATH="frozen"
FROZEN_BASE=""
XUI=""
CURL_INSECURE=0
TITLE=""; ANNOUNCE=""; INTERVAL=1; SUPPORT_URL=""; WEB_URL=""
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

mkdir -p "$DIR"; touch "$CLIENTS"
[ -f "$SETTINGS" ] && . "$SETTINGS"

save_settings() {
  local tmp k
  tmp=$(mktemp "$DIR/.settings.XXXXXX")
  {
    echo "# Конфигурация xui-sub-manager"
    for k in PUBLIC_HOST SUB_PORT SUB_PATH FROZEN_PATH FROZEN_BASE XUI CURL_INSECURE \
             TITLE ANNOUNCE INTERVAL SUPPORT_URL WEB_URL \
             FROZEN_PROXY FROZEN_LIVE_TTL FROZEN_FAIL_TTL FROZEN_TIMEOUT \
             FROZEN_COMPACT FROZEN_COMPACT_MIN FROZEN_COMPACT_DIRECT FROZEN_COMPACT_BLOCK \
             FROZEN_FREEZE_DAYS FROZEN_UA FROZEN_DEV_OS FROZEN_DEV_VER FROZEN_DEV_MODEL; do
      printf '%s=%q\n' "$k" "${!k}"
    done
  } > "$tmp"
  chmod 600 "$tmp"
  mv "$tmp" "$SETTINGS"
}
[ -f "$SETTINGS" ] || save_settings

sanitize() { printf '%s' "$1" | tr -d '|\r\n'; }
valid()  { [[ "$1" =~ ^[A-Za-z0-9_-]+$ ]] || { echo "Недопустимый subId: '$1' (только буквы, цифры, - и _)"; return 1; }; }
ids()    { cut -d'|' -f1 "$CLIENTS" | grep -v '^\s*$' || true; }
exists() { ids | grep -qxF "$1"; }
field()  { ID="$1" N="$2" awk -F'|' '$1==ENVIRON["ID"]{print $ENVIRON["N"]}' "$CLIENTS"; }
setfield() {
  local tmp; tmp=$(mktemp)
  ID="$1" N="$2" VAL="$(sanitize "$3")" awk -F'|' -v OFS='|' '
    $1==ENVIRON["ID"] { n=ENVIRON["N"]+0; while (NF<5) $(NF+1)=""; $n=ENVIRON["VAL"] } { print }
  ' "$CLIENTS" > "$tmp" && mv "$tmp" "$CLIENTS"
}
pick() {
  local x=$1
  [[ "$x" =~ ^[0-9]+$ ]] && x=$(ids | sed -n "${x}p")
  [ -n "$x" ] && exists "$x" && echo "$x" || { echo "Нет такого клиента" >&2; return 1; }
}
check_xui() {
  [ -n "${XUI:-}" ] || return 0
  local k=(); [ "$CURL_INSECURE" = 1 ] && k=(-k)
  curl -fsS "${k[@]+"${k[@]}"}" --max-time 10 "${XUI%/}/$1" -o /dev/null 2>/dev/null \
    || echo "  Внимание: 3x-ui не отдаёт подписку для '$1' — проверь subId в панели."
}
warn_title() {
  if [ "${#1}" -gt 25 ]; then
    echo "  Внимание: Happ показывает до 25 символов названия, у тебя ${#1}."
  fi
}

do_list() {
  if [ -z "$(ids)" ]; then echo "(клиентов нет)"; return; fi
  local i=0
  while IFS='|' read -r id note t a g _; do
    [ -z "${id// }" ] && continue
    i=$((i+1))
    printf '%2d. %s' "$i" "$id"
    [ -n "$note" ] && printf '  — %s' "$note"
    echo
    [ -n "$t" ] && echo "      название: $t"
    [ -n "$a" ] && echo "      описание: $a"
    [ -n "$g" ] && echo "      группы: ${g//,/, }" || echo "      группы: все сервера"
  done < "$CLIENTS"
  return 0
}

show_settings() {
  echo "Общие: название «${TITLE:-—}», описание «${ANNOUNCE:-—}», обновление каждые ${INTERVAL} ч"
  local port_part=""
  [ -n "${SUB_PORT:-}" ] && [ "$SUB_PORT" != "443" ] && port_part=":$SUB_PORT"
  echo "       путь подписок: /${SUB_PATH:-subscription}/<subId> (https://${PUBLIC_HOST:-example.com}${port_part}/${SUB_PATH:-subscription}/<subId>)"
  echo "       путь провайдеров: /${FROZEN_PATH:-frozen}/<token>"
  echo "       3x-ui: ${XUI:-отключен (standalone)}"
  [ -n "$SUPPORT_URL" ] && echo "       поддержка: $SUPPORT_URL"
  [ -n "$WEB_URL" ]     && echo "       сайт: $WEB_URL"
  return 0
}

do_add() {
  local id=$1 note=${2:-}; valid "$id" || return 1
  if exists "$id"; then echo "'$id' уже есть"; return 0; fi
  printf '%s|%s|||\n' "$id" "$(sanitize "$note")" >> "$CLIENTS"
  echo "Добавлен: $id"; check_xui "$id"
}

do_del() {
  local id=$1 tmp
  exists "$id" || { echo "'$id' нет в списке"; return 1; }
  tmp=$(mktemp)
  ID="$id" awk -F'|' '$1!=ENVIRON["ID"]' "$CLIENTS" > "$tmp" && mv "$tmp" "$CLIENTS"
  if [ -f "$CSUBS" ]; then
    tmp=$(mktemp)
    ID="$id" awk -F'|' '$1!=ENVIRON["ID"]' "$CSUBS" > "$tmp" && mv "$tmp" "$CSUBS"
  fi
  rm -f "$ODIR/$id.json" "$ODIR/$id.raw.json" "$CACHE/$id"
  echo "Удалён: $id"
}

do_rename() {
  local old=$1 new=$2 tmp; valid "$new" || return 1
  exists "$old" || { echo "'$old' нет в списке"; return 1; }
  exists "$new" && { echo "'$new' уже есть"; return 1; }
  setfield "$old" 1 "$new"
  if [ -f "$CSUBS" ]; then
    tmp=$(mktemp)
    OLD="$old" NEW="$new" awk -F'|' -v OFS='|' '$1==ENVIRON["OLD"]{$1=ENVIRON["NEW"]} {print}' "$CSUBS" > "$tmp" && mv "$tmp" "$CSUBS"
  fi
  [ -f "$ODIR/$old.json" ]     && mv "$ODIR/$old.json" "$ODIR/$new.json"
  [ -f "$ODIR/$old.raw.json" ] && mv "$ODIR/$old.raw.json" "$ODIR/$new.raw.json"
  [ -f "$CACHE/$old" ]         && mv "$CACHE/$old" "$CACHE/$new"
  echo "Изменён: $old → $new"; check_xui "$new"
}

apply() { echo "Обновляю подписки..."; [ -x "$MERGE" ] && "$MERGE" || true; }

edit_client_sub() {
  local id=$1 t a
  echo "Пустой ввод — оставить как есть, «-» — сбросить на общее."
  read -rep "Название [$(field "$id" 3)]: " t || return 0
  read -rep "Описание [$(field "$id" 4)]: " a || return 0
  if [ "$t" = "-" ]; then
    setfield "$id" 3 ""
  elif [ -n "$t" ]; then
    warn_title "$t"
    setfield "$id" 3 "$t"
  fi
  if [ "$a" = "-" ]; then
    setfield "$id" 4 ""
  elif [ -n "$a" ]; then
    setfield "$id" 4 "$a"
  fi
  return 0
}

set_groups() {
  local id=$1 list ans out=() g
  [ -f "$GRPFILE" ] || echo '{}' > "$GRPFILE"
  list=$(jq -r 'keys_unsorted[]' "$GRPFILE")
  if [ -z "$list" ]; then echo "Групп нет — создай их в groups.sh"; return 0; fi
  echo "Сейчас: $(field "$id" 5 | sed 's/^$/все сервера/; s/,/, /g')"
  nl -w2 -s'. ' <<< "$list"
  read -rp "Номера групп через пробел («-» — все сервера, Enter — не менять): " ans || return 0
  [ -z "$ans" ] && return 0
  if [ "$ans" = "-" ]; then setfield "$id" 5 ""; echo "Теперь: все сервера"; return 0; fi
  for n in $ans; do
    [[ "$n" =~ ^[0-9]+$ ]] || { echo "  пропускаю '$n'"; continue; }
    g=$(sed -n "${n}p" <<< "$list" 2>/dev/null || true)
    if [ -n "$g" ]; then
      [[ ",${out[*]-}," == *",$g,"* ]] || out+=("$g")
    else
      echo "  нет номера $n"
    fi
  done
  [ ${#out[@]} -gt 0 ] || return 0
  setfield "$id" 5 "$(IFS=,; echo "${out[*]}")"
  echo "Теперь: $(IFS=,; echo "${out[*]}" | sed 's/,/, /g')"
}

edit_settings_fallback() {
  local v
  echo "Пустой ввод — оставить как есть, «-» — очистить."
  read -rep "URL JSON-подписки 3x-ui (например http://127.0.0.1:20967/jsonjsonjson) [${XUI:-нет}]: " v || return 0
  [ "$v" = "-" ] && XUI="" || XUI=${v:-$XUI}
  XUI=${XUI%/}

  read -rep "Название подписки [$TITLE]: " v || return 0
  if [ "$v" = "-" ]; then TITLE=""; elif [ -n "$v" ]; then warn_title "$v"; TITLE=$v; fi

  read -rep "Описание (до 200 символов) [$ANNOUNCE]: " v || return 0
  [ "$v" = "-" ] && ANNOUNCE="" || ANNOUNCE=${v:-$ANNOUNCE}

  read -rep "Обновление, часов [$INTERVAL]: " v || return 0
  if [ -n "$v" ]; then
    [[ "$v" =~ ^[0-9]+$ ]] && [ "$v" -ge 1 ] && INTERVAL=$v || echo "  Нужно целое число ≥ 1, оставляю $INTERVAL"
  fi

  read -rep "Ссылка поддержки (например https://t.me/...) [$SUPPORT_URL]: " v || return 0
  [ "$v" = "-" ] && SUPPORT_URL="" || SUPPORT_URL=${v:-$SUPPORT_URL}

  read -rep "Ссылка на сайт [$WEB_URL]: " v || return 0
  [ "$v" = "-" ] && WEB_URL="" || WEB_URL=${v:-$WEB_URL}

  read -rep "Путь клиентских подписок [$SUB_PATH]: " v || return 0
  if [ -n "$v" ]; then
    v=$(printf '%s' "$v" | sed 's#^/*##; s#/*$##')
    [[ "$v" =~ ^[A-Za-z0-9/_-]+$ ]] && SUB_PATH=$v || echo "  Недопустимый путь, оставляю $SUB_PATH"
  fi

  read -rep "Путь подписок провайдеров [$FROZEN_PATH]: " v || return 0
  if [ -n "$v" ]; then
    v=$(printf '%s' "$v" | sed 's#^/*##; s#/*$##')
    if [[ "$v" =~ ^[A-Za-z0-9/_-]+$ ]]; then
      FROZEN_PATH=$v
      if [ -n "$PUBLIC_HOST" ]; then
        [ "${SUB_PORT:-443}" = "443" ] && FROZEN_BASE="https://$PUBLIC_HOST/$FROZEN_PATH" || FROZEN_BASE="https://$PUBLIC_HOST:$SUB_PORT/$FROZEN_PATH"
      fi
    else
      echo "  Недопустимый путь, оставляю $FROZEN_PATH"
    fi
  fi

  save_settings
  [ -x /usr/local/bin/freeze-sub.sh ] && /usr/local/bin/freeze-sub.sh --nginx >/dev/null 2>&1 || true
  echo "Сохранено."
}

case "${1:-}" in
  list)   do_list; echo; show_settings; exit ;;
  add)    do_add "${2:?укажи subId}" "${*:3}"; apply; exit ;;
  del)    do_del "${2:?укажи subId}"; apply; exit ;;
  rename) do_rename "${2:?старый subId}" "${3:?новый subId}"; apply; exit ;;
  note)   id=$(pick "${2:?укажи subId}"); setfield "$id" 2 "${*:3}"; echo "Приписка сохранена"; exit ;;
  update) apply; exit ;;
esac

while true; do
  echo; echo "=== Клиенты с JSON-подпиской ==="; do_list
  echo; show_settings
  echo
  echo "1) Добавить        2) Удалить            3) Изменить subId"
  echo "4) Приписка        5) Название/описание клиента"
  echo "6) Общие настройки (settings.sh)         7) Группы клиента"
  echo "8) Обновить подписки   0) Выход"
  read -rp "> " c || exit 0
  case "$c" in
    1) read -rp "subId (можно несколько через пробел): " list || continue
       n=$(wc -w <<< "$list")
       [ "$n" -gt 0 ] || continue
       note=""
       [ "$n" -eq 1 ] && { read -rep "Приписка (необязательно): " note || note=""; }
       for id in $list; do do_add "$id" "$note" || true; done
       apply ;;
    2) read -rp "Номер или subId: " x || continue; id=$(pick "$x") && do_del "$id" && apply || true ;;
    3) read -rp "Номер или старый subId: " x || continue
       if id=$(pick "$x"); then
         read -rp "Новый subId: " n || continue
         [ -n "$n" ] && do_rename "$id" "$n" && apply || true
       fi ;;
    4) read -rp "Номер или subId: " x || continue
       if id=$(pick "$x"); then
         read -rep "Приписка [$(field "$id" 2)] («-» — удалить): " v || continue
         if [ "$v" = "-" ]; then setfield "$id" 2 ""; echo "Удалено"
         elif [ -n "$v" ]; then setfield "$id" 2 "$v"; echo "Сохранено"; fi
       fi ;;
    5) read -rp "Номер или subId: " x || continue; if id=$(pick "$x"); then edit_client_sub "$id"; apply; fi ;;
    6) if [ -x "$SETTINGS_SH" ]; then
         "$SETTINGS_SH" || true
         [ -f "$SETTINGS" ] && . "$SETTINGS"
       else
         edit_settings_fallback
         apply
       fi ;;
    7) read -rp "Номер или subId: " x || continue; if id=$(pick "$x"); then set_groups "$id"; apply; fi ;;
    8) apply ;;
    0|q|"") exit 0 ;;
    *) echo "?" ;;
  esac
done
