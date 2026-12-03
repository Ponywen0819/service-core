#!/usr/bin/env bash
# quadlet-install.sh 在複製單元檔之前呼叫：檢查 secret、把 nginx 站台設定同步到 /srv/gateway。可以重複執行。
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
src="$here/../nginx/conf.d"
dst=/srv/gateway/nginx/conf.d

podman secret exists tunnel_token || {
  echo "缺少 podman secret tunnel_token：先執行  printf '%s' '<TUNNEL_TOKEN>' | podman secret create tunnel_token -" >&2
  exit 1
}

# ---- 入口網站（repo 的 portal/）：用 node 容器建置，放到 /srv/gateway/portal 給 gateway-nginx 提供 ----
# 放在同步站台設定之前：建置失敗就整個停下，線上什麼都不變。原始碼沒變（雜湊相同）就不重建。
portal_src=$(cd "$here/../../portal" && pwd)
portal_dst=/srv/gateway/portal
portal_hash_file=/srv/gateway/portal.build-hash
portal_hash=$(cd "$portal_src" && find . \( -path ./node_modules -o -path ./dist \) -prune -o -type f -print0 \
  | sort -z | xargs -0 sha256sum | sha256sum | cut -d' ' -f1)
install -d -m 755 "$portal_dst"
if [[ -f $portal_hash_file && $(<"$portal_hash_file") == "$portal_hash" && -f $portal_dst/index.html ]]; then
  echo "portal 沒有變更，略過建置"
else
  out=$(mktemp -d)
  trap 'rm -rf "$out"' EXIT
  # 本機的 node_modules、dist 不帶進去，一律照 package-lock.json 重裝
  podman run --rm -v "$portal_src:/src:ro" -v "$out:/out" docker.io/library/node:22-alpine sh -euc '
    mkdir /build && cd /src && tar --exclude=./node_modules --exclude=./dist -cf - . | tar -xf - -C /build
    cd /build && npm ci --no-audit --no-fund && npm run build && cp -r dist/. /out/'
  [[ -f $out/index.html ]] || { echo "portal 建置失敗：沒有產生 index.html" >&2; exit 1; }
  # 原地更新（gateway-nginx 掛的是這個目錄，換掉目錄本身容器看不到）：先蓋上新檔，再刪掉新版沒有的舊檔
  cp -r "$out/." "$portal_dst/"
  (cd "$portal_dst" && find . -type f) | while read -r f; do [[ -e $out/$f ]] || rm -f "$portal_dst/$f"; done
  find "$portal_dst" -mindepth 1 -type d -empty -delete
  chmod -R u=rwX,go=rX "$portal_dst"
  echo "$portal_hash" >"$portal_hash_file"
  echo "portal 已建置到 $portal_dst"
fi

install -d -m 755 "$dst"
find "$dst" -mindepth 1 -delete
find "$src" -maxdepth 1 -type f -name '*.conf' -exec install -m 644 {} "$dst/" \;
# podman 沒有 Docker 的 127.0.0.11：DNS 是各網路閘道上的 aardvark-dns。
# 對 gateway-edge 的閘道查詢，也查得到 nginx 所在的其他 gw-* 網路上的容器（aardvark 依查詢者所在的網路回答）
cat > "$dst/01-resolver.conf" <<'CONF'
# prepare.sh 產生（podman）：覆蓋 repo 裡給 Docker 用的版本
resolver 172.31.0.1 valid=10s ipv6=off;
resolver_timeout 5s;
CONF
chmod 644 "$dst/01-resolver.conf"
