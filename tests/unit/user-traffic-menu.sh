#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
export SBCTL_TESTING=1 SBCTL_CONFIG_DIR="$work" SBCTL_TRAFFIC_FILE="$work/db" SBCTL_META_FILE="$work/meta" SBCTL_LOCK_FILE="$work/lock" SBCTL_SING_BOX_BIN="$work/fake" SBCTL_TRAFFIC_NOW='2026-02-15 11:30:00'
source ./sbctl.sh
trap 'rm -rf "$work"' EXIT
cat >"$SING_BOX_BIN" <<'CORE'
#!/bin/sh
if [ "$1" = sbctl-stats-version ]; then echo 2; exit; fi
echo '{}'
CORE
chmod +x "$SING_BOX_BIN"
traffic_timer_install() { :; }
service_is_active() { return 1; }
traffic_user_confirm() { echo "$1"; }
write_default_config
jq '.inbounds=[{tag:"shared",type:"socks",users:[{username:"alice"},{username:"长用户名-test-123"}]},{tag:"solo",type:"anytls",users:[{name:"one"}]}]' "$CONFIG_FILE" >"$work/c"
mv "$work/c" "$CONFIG_FILE"
traffic_limit_menu <<<'1
2
1
1
2
100
20
09:30
0
0' >"$work/menu"
grep -Fq '2) 管理用户额度' "$work/menu"
grep -Fq '1) 设置/修改额度' "$work/menu"
grep -Fq '2) 重置用户流量' "$work/menu"
grep -Fq '3) 取消用户额度' "$work/menu"
grep -Fq '周期：2月15日 11:30 ～ 2月20日 09:30' "$work/menu"
jq -e '.userTraffic.accounts[1].quota==107374182400 and .userTraffic.accounts[0].quota==0' "$TRAFFIC_FILE"
jq '.userTraffic.accounts[1].up=26843545600' "$TRAFFIC_FILE" >"$work/db2"
mv "$work/db2" "$TRAFFIC_FILE"
traffic_limit_menu <<<$'2\n1\n1\n2\n100\n\n\n2\n2\n3\n2\n0\n0' >"$work/menu"
grep -Fq '█████░░░░░ 50%' "$work/menu"
grep -Fq '清零 shared / 长用户名-test-123 的用户流量和当前额度周期？' "$work/menu"
grep -Fq '取消 shared / 长用户名-test-123 的用户额度？' "$work/menu"
jq -e '.userTraffic.accounts[1] | .quota==0 and .up==0 and .day==1 and .clock=="00:00:00" and .next=="2026-03-01 00:00:00"' "$TRAFFIC_FILE"
traffic_limit_menu <<<$'2\n2\n1\n3\n\n\n0\n0' >"$work/menu"
! grep -Fq '选择用户' "$work/menu"
jq -e '.userTraffic.accounts[2]|.quota==3221225472 and .day==15 and .clock=="11:30:00"' "$TRAFFIC_FILE"
grep -Fq '重置：每月 1 日 00:00' "$work/menu"
# A legacy unlimited account and a newly cancelled one share the same boundary.
jq '.userTraffic.accounts[0].up=12 |
    .userTraffic.accounts[2].down=34' "$TRAFFIC_FILE" >"$work/db2"
mv "$work/db2" "$TRAFFIC_FILE"
user_traffic_command set shared alice 5 15 08:00 >/dev/null
user_traffic_command remove solo one >/dev/null
jq -e '.userTraffic.accounts[2] | .down==34 and .quota==0 and .next=="2026-03-01 00:00:00"' "$TRAFFIC_FILE"
jq '.userTraffic.accounts[1] |= (.up=12 | .start="2026-01-25 08:00:00" | .day=25 | .clock="08:00:00" | .next="2026-02-25 08:00:00")' "$TRAFFIC_FILE" >"$work/db2"
mv "$work/db2" "$TRAFFIC_FILE"
SBCTL_TRAFFIC_NOW='2026-02-28 23:59:59' traffic_collect
jq -e '.userTraffic.accounts | .[1].up==12 and .[1].next=="2026-03-01 00:00:00" and .[2].down==34' "$TRAFFIC_FILE"
SBCTL_TRAFFIC_NOW='2026-03-01 00:00:00' traffic_collect
jq -e '.userTraffic.accounts | .[0].up==12 and .[0].next=="2026-03-15 08:00:00" and .[1].up==0 and .[2].down==0' "$TRAFFIC_FILE"
echo 'user traffic menu checks passed'
