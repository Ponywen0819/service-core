#!/usr/bin/env bash
# Cloudflare Tunnel 路由的 GitOps：gateway/cloudflare-tunnel.json 是唯一來源，網頁上改的會在下次 apply 被蓋掉。
#   tunnel-sync.sh export   把線上設定匯出成 cloudflare-tunnel.json（第一次導入時跑一次）
#   tunnel-sync.sh check    只驗檔案，不連網
#   tunnel-sync.sh diff     與線上設定比對（不改任何東西）
#   tunnel-sync.sh apply    check 通過後 PUT 整份設定，並補上缺的 DNS CNAME
# 需要的環境變數（check 不用）：CF_API_TOKEN（Tunnel: Edit、DNS: Edit）、CF_ACCOUNT_ID、CF_TUNNEL_ID；apply 另需 CF_ZONE_ID
set -euo pipefail

FILE="${TUNNEL_FILE:-$(dirname "$0")/cloudflare-tunnel.json}"
PUBLIC_FILE="${PUBLIC_FILE:-$(dirname "$0")/public-hosts.txt}"  # 允許不驗 Access JWT 的 hostname
API=https://api.cloudflare.com/client/v4

fail() { echo "::error::$*" >&2; exit 1; }

for bin in jq curl; do
  command -v "$bin" >/dev/null || fail "找不到 $bin：Debian/Ubuntu 用 'sudo apt-get install -y $bin'，Windows 用 'winget install jqlang.jq'"
done

cf() {  # cf METHOD PATH [curl 參數...]；失敗時印出 Cloudflare 回的錯誤（GitHub 會把 secrets 遮成 ***）
  local method=$1 path=$2 out; shift 2
  out=$(curl -sS -X "$method" -H "Authorization: Bearer ${CF_API_TOKEN:?}" -H 'Content-Type: application/json' "$@" "$API$path") || return 1
  if ! jq -e '.success == true' <<<"$out" >/dev/null 2>&1; then
    echo "Cloudflare API $method $path 失敗：$(jq -c '.errors // .' <<<"$out" 2>/dev/null || head -c 300 <<<"$out")" >&2
    return 1
  fi
  echo "$out"
}

tunnel_path() { echo "/accounts/${CF_ACCOUNT_ID:?}/cfd_tunnel/${CF_TUNNEL_ID:?}/configurations"; }

live() { cf GET "$(tunnel_path)" | jq -S '.result.config'; }

cmd_export() {
  cf GET "$(tunnel_path)" | jq -S '{config: .result.config}' > "$FILE"
  echo "wrote $FILE"
  jq -r '.config.ingress[] | "\(.hostname // "(catch-all)")\t\(.service)"' "$FILE"
}

cmd_check() {
  [ -f "$FILE" ] || fail "$FILE 不存在：先用 'gateway/tunnel-sync.sh export' 匯出線上設定"
  jq -e '.config.ingress | type == "array" and length > 0' "$FILE" >/dev/null \
    || fail "config.ingress 不能是空的"
  jq -e '.config.ingress[-1] | has("hostname") | not' "$FILE" >/dev/null \
    || fail "最後一條必須是不帶 hostname 的 catch-all（例如 {\"service\":\"http_status:404\"}）"
  jq -e '.config.ingress[:-1] | all(has("hostname") and has("service"))' "$FILE" >/dev/null \
    || fail "除了最後一條，每條都要有 hostname 與 service"

  local dup
  dup=$(jq -r '[.config.ingress[] | select(has("hostname")) | (.hostname + (.path // ""))] | group_by(.) | map(select(length > 1) | .[0]) | .[]' "$FILE")
  [ -z "$dup" ] || fail "重複的 hostname/path：$dup"

  # 預設每個對外 hostname 都要在 cloudflared 這層驗 Access JWT；刻意公開的列在 public-hosts.txt
  local open public=""
  open=$(jq -r '.config.ingress[] | select(has("hostname")) | select((.originRequest.access.required // false) != true) | .hostname' "$FILE")
  [ -f "$PUBLIC_FILE" ] && public=$(grep -vE '^[[:space:]]*(#|$)' "$PUBLIC_FILE" | tr -d ' \t\r' || true)
  if [ -n "$public" ] && [ -n "$open" ]; then
    open=$(grep -vxF -f <(printf '%s\n' "$public") <<<"$open" || true)
  fi
  [ -z "$open" ] || fail "這些 hostname 沒開 Enforce Access JWT validation（originRequest.access.required）：$open"

  local holder
  holder=$(jq -r '.. | strings | select(test("^<.*>$"))' "$FILE")
  [ -z "$holder" ] || fail "還有沒換掉的佔位符：$holder"

  echo "check ok: $(jq '[.config.ingress[] | select(has("hostname"))] | length' "$FILE") 個 hostname"
}

cmd_diff() {
  local current out
  current=$(live) || fail "讀不到線上設定（CF_API_TOKEN、CF_ACCOUNT_ID、CF_TUNNEL_ID 對嗎？）"
  if out=$(diff -u --label live --label "$FILE" <(echo "$current") <(jq -S '.config' "$FILE")); then
    echo "no change"
  else
    echo "$out"
    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
      printf '### Tunnel 設定差異\n\n```diff\n%s\n```\n' "$out" >> "$GITHUB_STEP_SUMMARY"
    fi
  fi
}

cmd_apply() {
  cmd_check
  local body
  body=$(jq -c '{config: .config}' "$FILE")
  cf PUT "$(tunnel_path)" --data "$body" | jq -e '.success' >/dev/null || fail "更新 Tunnel 設定失敗"
  echo "tunnel config applied"

  local target="${CF_TUNNEL_ID}.cfargotunnel.com" h rec
  for h in $(jq -r '.config.ingress[].hostname // empty' "$FILE" | sort -u); do
    # 只看會和 CNAME 衝突的位址類記錄：裸網域上的 MX、TXT（信箱、網域驗證）不相干，不能當成「已存在」
    rec=$(cf GET "/zones/${CF_ZONE_ID:?}/dns_records?name=$h" \
      | jq -c '[.result[] | select(.type == "CNAME" or .type == "A" or .type == "AAAA")][0] // empty')
    if [ -z "$rec" ]; then
      cf POST "/zones/$CF_ZONE_ID/dns_records" \
        --data "$(jq -nc --arg n "$h" --arg c "$target" '{type: "CNAME", name: $n, content: $c, proxied: true}')" \
        | jq -e '.success' >/dev/null || fail "建立 DNS $h 失敗"
      echo "DNS created: $h -> $target"
    elif [ "$(jq -r '.content' <<<"$rec")" = "$target" ]; then
      echo "DNS ok: $h"
    elif jq -e '.type == "CNAME" and (.content | endswith(".cfargotunnel.com"))' <<<"$rec" >/dev/null; then
      # 指向別條（例如已刪除、重建前的）Tunnel：改指到這條。指向 Tunnel 以外的記錄不動
      cf PATCH "/zones/$CF_ZONE_ID/dns_records/$(jq -r '.id' <<<"$rec")" \
        --data "$(jq -nc --arg c "$target" '{content: $c, proxied: true}')" \
        | jq -e '.success' >/dev/null || fail "更新 DNS $h 失敗"
      echo "DNS moved: $h -> $target（原本 $(jq -r '.content' <<<"$rec")）"
    else
      fail "DNS $h 已存在但指向 $(jq -r '"\(.type) \(.content)"' <<<"$rec")，不是這個 Tunnel；請手動處理"
    fi
  done
}

case "${1:-}" in
  export) cmd_export ;;
  check)  cmd_check ;;
  diff)   cmd_diff ;;
  apply)  cmd_apply ;;
  *) echo "usage: $0 export|check|diff|apply" >&2; exit 2 ;;
esac
