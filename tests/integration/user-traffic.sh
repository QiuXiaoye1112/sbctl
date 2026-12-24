#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname "$0")/../.."
tmpdir=$(mktemp -d)
export SBCTL_TESTING=1 SBCTL_CONFIG_DIR="$tmpdir/etc" SBCTL_META_FILE="$tmpdir/meta.json" SBCTL_TRAFFIC_FILE="$tmpdir/db" SBCTL_LOCK_FILE="$tmpdir/lock" SBCTL_TRAFFIC_NOW='2026-01-30 12:00:00'
export SBCTL_SING_BOX_BIN="${STATS_CORE:-$tmpdir/fake}"
source ./sbctl.sh
pid=""
stop_test_core() {
  if [[ -n $pid ]]; then kill "$pid" || true; wait "$pid" || true; pid=""; fi
}
trap 'stop_test_core; rm -rf "$tmpdir"' EXIT
traffic_timer_install() { :; }
traffic_timer_remove() { :; }
service_is_active() { return 0; }
service_restart() {
  stop_test_core
  if [[ -n ${STATS_CORE:-} ]]; then
    "$SING_BOX_BIN" run -c "$CONFIG_FILE" &
    pid=$!
    sleep 0.4
    kill -0 "$pid"
  fi
}
restart_service_checked() { service_restart; }
if [[ -z ${STATS_CORE:-} ]]; then
  cat >"$SING_BOX_BIN" <<'FAKE'
#!/bin/sh
if [ "$1" = sbctl-stats-version ]; then echo 2; exit; fi
if [ "$1" = sbctl-stats ]; then
  [ -z "$FAIL_API" ] || exit 1
  echo "$SAMPLE"
fi
FAKE
  chmod +x "$SING_BOX_BIN"
fi
export SAMPLE='{}'
write_default_config
jq '.inbounds=[{type:"socks",tag:"s",listen:"127.0.0.1",listen_port:19671,users:[{username:"alice",password:"abc"},{username:"bob",password:"xyz"}]}]' "$CONFIG_FILE" >"$tmpdir/c"
mv "$tmpdir/c" "$CONFIG_FILE"
user_traffic_command enable
user_traffic_command set s alice 0.00000001 31 13:00
if [[ -n ${STATS_CORE:-} ]]; then
  python3 -m http.server 19672 --bind 127.0.0.1 --directory "$tmpdir" >"$tmpdir/http" 2>&1 &
  web=$!
  trap 'kill "$web"; stop_test_core; rm -rf "$tmpdir"' EXIT
  sleep 0.3
  request() { curl --noproxy "" -fsS --max-time 3 --proxy "socks5://$1@127.0.0.1:19671" http://127.0.0.1:19672/db >/dev/null; }
  request alice:abc
else
  export SAMPLE='{"user>>>cw==:YWxpY2U=>>>traffic>>>uplink":11,"user>>>cw==:YWxpY2U=>>>traffic>>>downlink":23}'
fi
# A failed database write must leave a replayable sample even with r2's
# read-and-reset API. Never query the core over an uncommitted sample.
pending="${TRAFFIC_FILE}.pending"
cp "$TRAFFIC_FILE" "$tmpdir/before"
(
  traffic_write_file() { return 1; }
  if traffic_collect; then exit 1; fi
  cmp "$TRAFFIC_FILE" "$tmpdir/before"
  cp "$pending" "$tmpdir/saved"
  if traffic_collect; then exit 1; fi
  cmp "$pending" "$tmpdir/saved"
)
export SAMPLE='{}'
traffic_collect
[[ ! -e $pending ]]
jq -e --slurpfile saved "$tmpdir/saved" '
  .userTraffic.accounts[0] |
  .up==$saved[0].stats["user>>>cw==:YWxpY2U=>>>traffic>>>uplink"] and
  .down==$saved[0].stats["user>>>cw==:YWxpY2U=>>>traffic>>>downlink"]
' "$TRAFFIC_FILE"
# Simulate termination immediately after the database rename, before unlink.
(
  export SAMPLE='{"user>>>cw==:Ym9i>>>traffic>>>uplink":7}'
  if [[ -n ${STATS_CORE:-} ]]; then request bob:xyz; fi
  traffic_write_file() { install -m 600 "$1" "$TRAFFIC_FILE" || exit 1; return 1; }
  if traffic_collect; then exit 1; fi
  [[ -s $pending ]]
)
before_retry=$(jq -c '.userTraffic.accounts[1]' "$TRAFFIC_FILE")
traffic_collect
[[ ! -e $pending && $(jq -c '.userTraffic.accounts[1]' "$TRAFFIC_FILE") == "$before_retry" ]]
jq -e '.userTraffic.accounts[0]|.blocked and .up>0 and .down>0 and .next=="2026-01-31 13:00:00"' "$TRAFFIC_FILE"
jq -e '.route.rules[0].auth_user==["alice"]' "$CONFIG_FILE"
if [[ -n ${STATS_CORE:-} ]]; then
  if request alice:abc 2>/dev/null; then exit 1; fi
  request bob:xyz
  jq '.inbounds+=[{type:"socks",tag:"other",listen:"127.0.0.1",listen_port:19673,users:[{username:"alice",password:"xyz"}]}]' "$CONFIG_FILE" >"$tmpdir/dup"
  apply_candidate "$tmpdir/dup"
  user_traffic_command set other alice 1 10 12:00
  jq -e '.userTraffic.accounts[2]|.up==0 and .down==0 and (.duplicate|not)' "$TRAFFIC_FILE"
  if request alice:abc 2>/dev/null; then exit 1; fi
  other_request() { curl --noproxy "" -fsS --max-time 3 --proxy socks5://alice:xyz@127.0.0.1:19673 http://127.0.0.1:19672/db >/dev/null; }
  other_request
  traffic_collect
  jq -e '.userTraffic.accounts[2]|.up>0 and .down>0 and (.blocked|not)' "$TRAFFIC_FILE"
  jq -e '.route.rules|length==1 and .[0].inbound==["s"]' "$CONFIG_FILE"
  user_traffic_command reset other alice --yes
  jq -e '.userTraffic.accounts | .[0].blocked and .[0].up>0 and .[2].up==0' "$TRAFFIC_FILE"
  other_request
else
  if FAIL_API=1 traffic_collect; then exit 1; fi
  jq -e '.userTraffic.accounts[0].blocked' "$TRAFFIC_FILE"
  rename_client s alice renamed
  jq -e '.userTraffic.accounts[0]|.name=="renamed" and .up==11 and .down==23 and .blocked' "$TRAFFIC_FILE"
  jq -e '.route.rules|length==1 and .[0].auth_user==["renamed"]' "$CONFIG_FILE"
  rename_client s renamed alice
  jq '.inbounds+=[{type:"http",tag:"another",users:[{username:"alice",password:"secret"}]}]' "$CONFIG_FILE" >"$tmpdir/dup"
  apply_candidate "$tmpdir/dup"
  jq -e '.userTraffic.accounts[0]|(.duplicate|not) and .blocked' "$TRAFFIC_FILE"
  jq -e '(.route.rules|length)==1 and (.experimental.v2ray_api.stats.users|unique|length)==3' "$CONFIG_FILE"
  jq 'del(.inbounds[1])' "$CONFIG_FILE" >"$tmpdir/unique"
  apply_candidate "$tmpdir/unique"
  jq -e '.userTraffic.accounts[0].blocked' "$TRAFFIC_FILE"
  restart_service_checked() { return 1; }
  if user_traffic_command reset s alice --yes; then exit 1; fi
  jq -e '.userTraffic.accounts[0].blocked' "$TRAFFIC_FILE"
  jq -e '.route.rules[0].auth_user==["alice"]' "$CONFIG_FILE"
  restart_service_checked() { service_restart; }
  # Deliberately stopped service must not fail collection or quota edits.
  service_is_active() { return 1; }
  service_restart() { exit 1; }
  FAIL_API=1 traffic_collect
  FAIL_API=1 user_traffic_command set s alice 0.00000001 31 13:00
  FAIL_API=1 user_traffic_command enable
  SBCTL_TRAFFIC_NOW='2026-01-31 13:00:00' FAIL_API=1 traffic_collect
  jq -e '.userTraffic.accounts[0]|(.blocked|not) and .up==0 and .next=="2026-02-28 13:00:00"' "$TRAFFIC_FILE"
  jq -e '.route.rules==[]' "$CONFIG_FILE"
  SBCTL_TRAFFIC_NOW='2026-01-30 12:00:00'
  service_is_active() { return 0; }
  service_restart() { :; }
fi
SBCTL_TRAFFIC_NOW='2026-01-31 13:00:00'
traffic_collect
jq -e '.userTraffic.accounts[0]|(.blocked|not) and .up==0 and .next=="2026-02-28 13:00:00"' "$TRAFFIC_FILE"
if [[ -n ${STATS_CORE:-} ]]; then request alice:abc; other_request; fi
user_traffic_command reset s alice --yes
user_traffic_command remove s alice
user_traffic_command disable
jq -e '.experimental.v2ray_api==null and .route.rules==[]' "$CONFIG_FILE"
