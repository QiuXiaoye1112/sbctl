#!/usr/bin/env bash
set -Eeuo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
src=$(realpath "${1:?upstream checkout}")
arch=${2:?amd64 or arm64}
case "$arch" in amd64|arm64) ;; *) exit 2;; esac
version=1.14.10
[[ $(git -C "$src" rev-parse HEAD) == b6687472371b340a3eb800beeba34d899c5df659 ]]
[[ -z $(git -C "$src" status --porcelain) ]]
out="$PWD/stats-release"
name="sing-box-$version-linux-$arch-musl"
mkdir -p "$out/$name"
git -C "$src" apply --unidiff-zero "$root/packaging/scoped-stats.patch"
trap 'rm -f "$src/cmd/sing-box/sbctl_stats.go"; git -C "$src" apply --unidiff-zero -R "$root/packaging/scoped-stats.patch"' EXIT
cp "$root/packaging/sbctl_stats.go" "$src/cmd/sing-box/sbctl_stats.go"
(
 cd "$src"
 CGO_ENABLED=0 GOOS=linux GOARCH="$arch" go build -p 6 -mod=readonly \
   -tags with_v2ray_api,with_quic,with_utls,with_clash_api,with_acme,with_purego \
   -ldflags "-s -w -X github.com/sagernet/sing-box/constant.Version=$version" \
   -o "$out/$name/sing-box" ./cmd/sing-box
 cp LICENSE "$out/$name/"
)
cd "$out"
tar czf "$name.tar.gz" "$name"
sha256sum "$name.tar.gz" > "$name.tar.gz.sha256"
