#!/usr/bin/env bash
# Включает/выключает TLS (https) у уже добавленных HTTP-прокси в local.json.
set -euo pipefail

LOCAL=/etc/merge-sub/local.json
MERGE=/usr/local/bin/merge-json.sh

[ -f "$LOCAL" ] && [ "$(jq length "$LOCAL" 2>/dev/null || echo 0)" -gt 0 ] || {
  echo "Список прокси пуст ($LOCAL)."
  exit 0
}

list() {
  jq -r 'to_entries[] | .value as $c | ($c.outbounds[]? | select(.tag=="proxy")) as $o
    | "\(.key+1). \($c.remarks)  [\($o.protocol)\(if $o.streamSettings.security=="tls" then " + TLS" else "" end)]"' "$LOCAL"
}

list
read -rp "Номер прокси: " n || exit 0
[[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -ge 1 ] || { echo "Нужен номер"; exit 1; }
i=$((n-1))
jq -e --argjson i "$i" '.[$i] != null' "$LOCAL" >/dev/null || { echo "Нет такого"; exit 1; }

proto=$(jq -r --argjson i "$i" '.[$i].outbounds[]? | select(.tag=="proxy") | .protocol // ""' "$LOCAL")
if [ "$proto" != "http" ]; then
  echo "Переключение TLS поддерживается только для HTTP-прокси (сейчас протокол: ${proto:-?})."
  exit 1
fi

read -rp "TLS: 1 — включить (https), 0 — выключить (http): " on || exit 0
case "$on" in
  1|0) ;;
  *) echo "Отменено (нужно 1 или 0)."; exit 1 ;;
esac

cp "$LOCAL" "$LOCAL.bak"
tmp=$(mktemp)
if [ "$on" = 1 ]; then
  jq --argjson i "$i" '.[$i].outbounds |= map(if .tag=="proxy" then
      .streamSettings = { network: "tcp", security: "tls",
        tlsSettings: { serverName: .settings.servers[0].address, fingerprint: "chrome" } }
    else . end)' "$LOCAL.bak" > "$tmp" && mv "$tmp" "$LOCAL"
else
  jq --argjson i "$i" '.[$i].outbounds |= map(if .tag=="proxy" then del(.streamSettings) else . end)' "$LOCAL.bak" > "$tmp" && mv "$tmp" "$LOCAL"
fi

list
[ -x "$MERGE" ] && "$MERGE" || true
