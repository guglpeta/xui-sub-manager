#!/usr/bin/env bash
# Добавляет прокси в /etc/merge-sub/local.json и сразу обновляет подписки.
# Понимает форматы:
#   http://user:pass@host:port   https://... (HTTP-прокси через TLS)   socks://...   socks5://...
#   host:port:user:pass          user:pass@host:port   host:port (без авторизации)
#   http://[::1]:1080            socks5://user:pass@[2001:db8::1]:1080
set -euo pipefail

LOCAL=/etc/merge-sub/local.json
MERGE=/usr/local/bin/merge-json.sh

mkdir -p "$(dirname "$LOCAL")"
[ -f "$LOCAL" ] || echo '[]' > "$LOCAL"

read -rp "Прокси: " P || exit 0
P=$(printf '%s' "$P" | tr -d '[:space:]')
[ -n "$P" ] || { echo "Пусто"; exit 1; }

proto=""; tls=0
case "$P" in
  https://*)                         proto=http;  tls=1; P=${P#*://} ;;
  http://*)                          proto=http;         P=${P#*://} ;;
  socks://*|socks5://*|socks5h://*)  proto=socks;        P=${P#*://} ;;
esac
P=${P%%#*}; P=${P%%\?*}; P=${P%/}

parse_hp() {
  local hp=$1
  if [[ "$hp" =~ ^\[([^\]]+)\]:([0-9]+)$ ]]; then
    host=${BASH_REMATCH[1]}
    port=${BASH_REMATCH[2]}
    return 0
  fi
  if [[ "$hp" == *:* ]]; then
    host=${hp%:*}
    port=${hp##*:}
    return 0
  fi
  return 1
}

user=""; pass=""; host=""; port=""
if [[ "$P" == *@* ]]; then
  auth=${P%@*}; hp=${P##*@}
  user=${auth%%:*}
  if [[ "$auth" == *:* ]]; then pass=${auth#*:}; else pass=""; fi
  parse_hp "$hp" || { echo "Не разобрал адрес/порт в '$P'"; exit 1; }
elif [[ "$P" =~ ^\[([^\]]+)\]:([0-9]+)(:.*)?$ ]]; then
  host=${BASH_REMATCH[1]}
  port=${BASH_REMATCH[2]}
  rest=${BASH_REMATCH[3]:-}
  rest=${rest#:}
  if [ -n "$rest" ]; then
    user=${rest%%:*}
    if [[ "$rest" == *:* ]]; then pass=${rest#*:}; fi
  fi
else
  IFS=: read -r host port user pass <<< "$P"
  user=${user:-}; pass=${pass:-}
fi

[[ "$port" =~ ^[0-9]+$ ]] && [ "$port" -ge 1 ] && [ "$port" -le 65535 ] \
  || { echo "Не разобрал порт в '$P'"; exit 1; }
[ -n "$host" ] || { echo "Не разобрал адрес"; exit 1; }

if [ -z "$proto" ]; then
  read -rp "Тип [http/https/socks] (Enter = https): " t || exit 0
  case "${t,,}" in
    s|socks|socks5) proto=socks ;;
    http)           proto=http ;;
    *)              proto=http; tls=1 ;;
  esac
fi

read -rp "Название (например 🇩🇪 DE proxy): " NAME || exit 0
NAME=$(printf '%s' "$NAME" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
[ -n "$NAME" ] || NAME="$host:$port"

if jq -e --arg n "$NAME" 'any(.[]; .remarks==$n)' "$LOCAL" >/dev/null; then
  read -rp "Прокси с названием '$NAME' уже есть. Заменить? [y/N] " r || exit 0
  [[ "${r,,}" == y* ]] || { echo "Отменено"; exit 0; }
  tmp=$(mktemp)
  jq --arg n "$NAME" 'map(select(.remarks != $n))' "$LOCAL" > "$tmp" && mv "$tmp" "$LOCAL"
fi

OBJ=$(jq -n \
  --arg name "$NAME" --arg proto "$proto" --arg host "$host" --argjson port "$port" \
  --arg user "$user" --arg pass "$pass" --argjson tls "$tls" '
{
  remarks: $name,
  log: { loglevel: "warning" },
  dns: { servers: ["https://1.1.1.1/dns-query"] },
  inbounds: [{
    tag: "socks", listen: "127.0.0.1", port: 10808, protocol: "socks",
    settings: { udp: true },
    sniffing: { enabled: true, destOverride: ["http", "tls"] }
  }],
  outbounds: [
    { tag: "proxy", protocol: $proto,
      settings: { servers: [ ({ address: $host, port: $port }
        + (if $user != "" then { users: [{ user: $user, pass: $pass }] } else {} end)) ] } }
      + (if $tls == 1 then { streamSettings: { network: "tcp", security: "tls",
           tlsSettings: { serverName: $host, fingerprint: "chrome" } } } else {} end),
    { tag: "direct", protocol: "freedom" },
    { tag: "block",  protocol: "blackhole" }
  ],
  routing: { rules: [
    { type: "field", network: "udp", port: "443", outboundTag: "block" },
    { type: "field", network: "udp", outboundTag: "direct" }
  ] }
}')

cp "$LOCAL" "$LOCAL.bak"
tmp=$(mktemp)
jq --argjson o "$OBJ" '. + [$o]' "$LOCAL" > "$tmp" && mv "$tmp" "$LOCAL"

[ "$tls" = 1 ] && shown=https || shown=$proto
echo "Добавлен: $NAME  ($shown $host:$port${user:+, логин $user})"
echo "Сейчас в local.json:"; jq -r '.[].remarks' "$LOCAL" | nl -w2 -s'. '

G=/etc/merge-sub/groups.json
if [ -f "$G" ] && [ "$(jq length "$G")" -gt 0 ]; then
  echo "Группы:"; jq -r 'keys_unsorted[]' "$G" | nl -w2 -s'. '
  read -rp "Добавить в группы (номера через пробел, Enter — ни в какие): " ans || ans=""
  for n in $ans; do
    [[ "$n" =~ ^[0-9]+$ ]] || { echo "  пропускаю '$n'"; continue; }
    g=$(jq -r 'keys_unsorted[]' "$G" | sed -n "${n}p" 2>/dev/null || true)
    [ -n "$g" ] || { echo "  нет номера $n"; continue; }
    tmp=$(mktemp)
    jq --arg g "$g" --arg p "$NAME" '.[$g].proxies = ((.[$g].proxies + [$p]) | unique)' "$G" > "$tmp" && mv "$tmp" "$G"
    echo "  → в группе «$g»"
  done
fi

[ -x "$MERGE" ] && "$MERGE" || true
