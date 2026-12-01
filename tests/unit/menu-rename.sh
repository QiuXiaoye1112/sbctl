#!/usr/bin/env bash
set -Eeuo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
cd "$ROOT"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export SBCTL_TESTING=1 SBCTL_CONFIG_FILE="$TMP/config.json"
source ./sbctl.sh
printf '%s\n' '{"inbounds":[{"tag":"old","type":"anytls","listen_port":1234,"users":[]}],"outbounds":[]}' >"$CONFIG_FILE"
clear_screen() { :; }
pause() { :; }
run_menu_action() {
  if [[ $1 == rename_inbound ]]; then
    jq --arg tag "$3" '.inbounds[0].tag=$tag' "$CONFIG_FILE" >"$TMP/next"
    mv "$TMP/next" "$CONFIG_FILE"
  fi
}
output=$(manage_inbound_menu old <<'INPUT'
3
1
new
0
0
INPUT
)
[[ $output == *'修改入站信息 · new'* ]]
[[ $output == *'主菜单 › 入站管理 › new'* ]]
[[ $output == *'入站 · new'* ]]
printf '%s\n' '{"inbounds":[{"tag":"old","type":"anytls","listen_port":1234,"users":[]}],"outbounds":[]}' >"$CONFIG_FILE"
run_menu_action() { :; }
output=$(manage_inbound_menu old <<'INPUT'
3
1
new
0
0
INPUT
)
[[ $output == *'修改入站信息 · old'* ]]
[[ $output != *'入站 · new'* ]]
[[ $output != *'6) 修改上下行限速'* ]]

printf '%s\n' '{"inbounds":[{"tag":"hy2","type":"hysteria2","listen_port":1234,"up_mbps":80,"users":[]}],"outbounds":[]}' >"$CONFIG_FILE"
run_menu_action() { printf 'action %s %s\n' "$1" "$2"; }
output=$(manage_inbound_menu hy2 <<'INPUT'
3
4
5
6
0
0
INPUT
)
[[ $output == *'80 Mbps / 不限'* && $output == *'4) 修改监听端口'*'5) 端口跳跃'*'6) 修改上下行限速'* ]]
[[ $output == *'action modify_inbound_basic hy2'*'action hy2_hop_configure hy2'* ]]
[[ $output == *'action hy2_modify_bandwidth hy2'* ]]

printf '%s\n' '{"inbounds":[{"tag":"http","type":"http","listen_port":1234,"users":[]}],"outbounds":[]}' >"$CONFIG_FILE"
output=$(manage_inbound_menu http <<'INPUT'
2
3
4
0
0
INPUT
)
[[ $output != *'修改安全方式 / 证书'* && $output != *'action modify_inbound_security'* ]]
[[ $output == *'action modify_inbound_basic http'*'入站 · http'* ]]

printf 'menu rename navigation passed.\n'
