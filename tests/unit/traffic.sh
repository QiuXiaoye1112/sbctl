#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
export SBCTL_TESTING=1 SBCTL_CONFIG_DIR="$work" SBCTL_TRAFFIC_FILE="$work/db" SBCTL_META_FILE="$work/meta" SBCTL_LOCK_FILE="$work/lock"
source ./sbctl.sh
trap 'rm -rf "$work"' EXIT
[[ $(traffic_limit_first_cycle_end '2028-02-01 10:00:00' 31 09:00:00) == '2028-02-29 09:00:00' ]]
[[ $(traffic_limit_first_cycle_end '2026-02-28 09:00:00' 31 09:00:00) == '2026-03-31 09:00:00' ]]
write_default_config
traffic_init_file
jq -e '.schema==2 and (has("inbounds")|not)' "$TRAFFIC_FILE"
cat >"$TRAFFIC_FILE" <<'DB'
{"schema":1,"backend":"nft","enabled":true,"limitsEnabled":true,"inbounds":{"s":{"limit":{"usedBytes":987},"daily":{"2026-02-01":456}}},"userTraffic":{"enabled":false,"accounts":[]}}
DB
cp "$TRAFFIC_FILE" "$work/before"
nft() {
  local IFS=" "
  case "$*" in
    '-j list tables') echo '{"nftables":[{"table":{"family":"inet","name":"sbctl_traffic"}}]}';;
    '-j list table inet sbctl_traffic') printf '{"nftables":[{"rule":{"comment":"%s"}}]}\n' "$marker";;
    'delete table inet sbctl_traffic') echo "$*" >>"$work/actions";;
    *) exit 1;;
  esac
}
marker=unmanaged
if traffic_migrate_legacy; then exit 1; fi
cmp "$TRAFFIC_FILE" "$work/before"
[[ ! -f $work/actions ]]
marker=sbctl-traffic:block:s
traffic_migrate_legacy
traffic_migrate_legacy
[[ $(wc -l <"$work/actions") == 1 ]]
jq -e --slurpfile before "$work/before" '.schema==2 and .legacyInbound==($before[0]|del(.userTraffic)) and .userTraffic==$before[0].userTraffic and .backend==null' "$TRAFFIC_FILE"
jq '.backend="iptables"' "$work/before" >"$TRAFFIC_FILE"
command_exists() { [[ $1 == iptables ]]; }
iptables() {
  case $3 in
    -S) [[ -n ${4-} ]] || return 0
        [[ ! -e $work/$4 ]] || return 1
        echo "-A $4 -m comment --comment $marker -j RETURN";;
    -C) return 1;;
    -F) echo "$4" >>"$work/flushed";;
    -X) touch "$work/$4";;
    *) exit 1;;
  esac
}
marker=foreign
if traffic_migrate_legacy; then exit 1; fi
[[ ! -e $work/flushed ]]
marker=sbctl-traffic:count:s
traffic_migrate_legacy
[[ $(cat "$work/flushed") == $'SBCTL_TRAFFIC_IN\nSBCTL_TRAFFIC_OUT' ]]
traffic_collect
if (dispatch traffic limit show) >/dev/null 2>&1; then exit 1; fi
echo 'legacy migration and ownership checks passed'
