#!/usr/bin/env bash
set -Eeuo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
cd "$ROOT"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

SBCTL_TESTING=1 \
SBCTL_TRAFFIC_NOW='2026-08-24 12:00:00' \
SBCTL_CONFIG_DIR="$TMP/cfg" \
SBCTL_CONFIG_FILE="$TMP/cfg/config.json" \
SBCTL_META_FILE="$TMP/meta.json" \
SBCTL_TRAFFIC_FILE="$TMP/traffic.json" \
SBCTL_CERT_DIR="$TMP/cfg/certs" \
SBCTL_BACKUP_DIR="$TMP/backups" \
SBCTL_LOCK_FILE="$TMP/lock" \
bash <<'BASH'
set -Eeuo pipefail
source ./sbctl.sh

write_default_config
candidate=$(temp_file)
jq '.inbounds=[
  {"type":"anytls","tag":"anytls","listen":"0.0.0.0","listen_port":17225,"users":[]},
  {"type":"socks","tag":"socks","listen":"0.0.0.0","listen_port":5000,"users":[]},
  {"type":"hysteria2","tag":"hy2","listen":"0.0.0.0","listen_port":24443,"users":[]}
]' "$CONFIG_FILE" >"$candidate"
mv -f "$candidate" "$CONFIG_FILE"

# Calendar-month retention clamps missing dates at month end.
[[ $(traffic_months_ago 2026-08-24 3) == 2026-05-24 ]]
[[ $(traffic_months_ago 2024-05-31 3) == 2024-02-29 ]]
[[ $(traffic_months_ago 2025-05-31 3) == 2025-02-28 ]]
[[ $(traffic_limit_next_timestamp '2026-08-07 18:00:00' 7 '18:00:00') == '2026-09-07 18:00:00' ]]
[[ $(traffic_limit_next_timestamp '2026-01-31 18:00:00' 31 '18:00:00') == '2026-02-28 18:00:00' ]]
[[ $(traffic_limit_next_timestamp '2026-02-28 18:00:00' 31 '18:00:00') == '2026-03-31 18:00:00' ]]
[[ $(traffic_limit_first_cycle_end '2026-08-10 12:00:00' 15 '12:34:56') == '2026-08-15 12:34:56' ]]
[[ $(traffic_limit_first_cycle_end '2026-08-20 12:00:00' 15 '12:34:56') == '2026-09-15 12:34:56' ]]
[[ $(traffic_limit_first_cycle_end '2026-01-20 12:00:00' 31 '12:34:56') == '2026-01-31 12:34:56' ]]
traffic_iso_compare '2026-01-31 12:34:56' gt '2026-01-20 12:00:00'
traffic_iso_compare 2026-08-24 ge 2026-08-24
! traffic_iso_compare 2026-08-23 ge 2026-08-24
traffic_validate_date 2024-02-29
! traffic_validate_date 2025-02-29
! traffic_validate_date 2026-13-01
traffic_validate_timestamp '2026-08-07 18:00:00'
! traffic_validate_timestamp '2026-08-07 24:00:00'

SBCTL_TRAFFIC_TODAY=2026-08-24
traffic_validate_range 2026-08-01 2026-08-24
traffic_validate_range 2026-08-24 2026-08-24
! traffic_validate_range 2026-07-31 2026-08-24
! traffic_validate_range 2026-08-20 2026-08-19
! traffic_validate_range 2026-08-20 2026-08-25
range_start=old; range_end=old
traffic_prompt_range range_start range_end <<< $'\n\n'
[[ $range_start == 2026-08-01 && $range_end == 2026-08-24 ]]

# Existing 0.5 traffic files gain the quota switch in the disabled state.
printf '%s\n' '{"schema":1,"enabled":false,"backend":"","lastCollectedAt":"","inbounds":{}}' >"$TRAFFIC_FILE"
traffic_init_file
jq -e '.limitsEnabled==false' "$TRAFFIC_FILE" >/dev/null

# Existing client-side totals are converted once, including quota usage.
tmp=$(temp_file)
jq '.periodsSeeded=true | .inbounds.anytls={protocol:"anytls",port:17225,daily:{"2026-08-24":100},cycles:{"2026-08-01 00:00:00":100},limit:{quotaBytes:1000,usedBytes:30}}' "$TRAFFIC_FILE" >"$tmp"
install -m 600 "$tmp" "$TRAFFIC_FILE"; rm -f "$tmp"
traffic_sync_inventory
traffic_sync_inventory
jq -e '.accountingMultiplier==2 and .inbounds.anytls.daily["2026-08-24"]==200 and .inbounds.anytls.cycles["2026-08-01 00:00:00"]==200 and .inbounds.anytls.limit.usedBytes==60 and .inbounds.anytls.limit.quotaBytes==1000' "$TRAFFIC_FILE" >/dev/null
tmp=$(temp_file); traffic_default_json >"$tmp"
install -m 600 "$tmp" "$TRAFFIC_FILE"; rm -f "$tmp"

# Collection adds one sample to the current daily bucket and resets rules only
# after the file was committed. Backend functions are mocked at this boundary.
traffic_set_enabled true
MOCK_COUNTERS=$'anytls\t1073741824\nsocks\t2048\nhy2\t4096'
RESTORE_CALLS=0
traffic_read_counters() { printf '%s\n' "$MOCK_COUNTERS"; }
traffic_rules_restore() { RESTORE_CALLS=$((RESTORE_CALLS + 1)); }
traffic_collect
[[ $RESTORE_CALLS == 1 ]]
jq -e '
  .enabled==true and
  .limitsEnabled==false and
  .accountingMultiplier==2 and
  .inbounds.anytls.daily["2026-08-24"]==2147483648 and
  .inbounds.socks.daily["2026-08-24"]==4096 and
  .inbounds.hy2.daily["2026-08-24"]==8192
' "$TRAFFIC_FILE" >/dev/null
last=$(jq -r .lastCollectedAt "$TRAFFIC_FILE")
traffic_sync_inventory
[[ $(jq -r .lastCollectedAt "$TRAFFIC_FILE") == "$last" ]]

output=$(traffic_show 2026-08-01 2026-08-24)
! grep -Fq '统计口径' <<<"$output"
grep -Fq '统计范围：2026-08-01 ～ 2026-08-24' <<<"$output"
grep -Fq '2.00 GB' <<<"$output"
grep -Fq '全部入站：2.00 GB' <<<"$output"
anytls_line=$(grep -n '^anytls[[:space:]]' <<<"$output" | cut -d: -f1)
socks_line=$(grep -n '^socks[[:space:]]' <<<"$output" | cut -d: -f1)
hy2_line=$(grep -n '^hy2[[:space:]]' <<<"$output" | cut -d: -f1)
[[ $anytls_line -lt $socks_line && $socks_line -lt $hy2_line ]]
# jq 1.6 parses `end` as a keyword, so date range filters must not expose it
# as a jq variable even though newer jq releases accept it in some contexts.
! grep -Eq -- '--arg(json)?[[:space:]]+end([[:space:]]|$)' src/traffic.sh

# Entries before the current period are removed, while the current period remains queryable.
tmp=$(temp_file)
jq '.inbounds.anytls.daily += {"2026-07-31":100,"2026-08-01":200}' "$TRAFFIC_FILE" >"$tmp"
install -m 600 "$tmp" "$TRAFFIC_FILE"; rm -f "$tmp"
traffic_sync_inventory
jq -e '
  (.inbounds.anytls.daily["2026-07-31"] == null) and
  .inbounds.anytls.daily["2026-08-01"]==200
' "$TRAFFIC_FILE" >/dev/null

# A rename preserves and merges daily history under the new inbound tag.
tmp=$(temp_file)
jq '(.inbounds[]|select(.tag=="anytls")|.tag)="anytls-new"' "$CONFIG_FILE" >"$tmp"
mv -f "$tmp" "$CONFIG_FILE"
traffic_sync_inventory
traffic_rename_records anytls anytls-new
jq -e '
  (.inbounds.anytls == null) and
  .inbounds["anytls-new"].daily["2026-08-24"]==2147483648 and
  .inbounds["anytls-new"].daily["2026-08-01"]==200
' "$TRAFFIC_FILE" >/dev/null

# Deleted inbounds keep their retained history and are marked for display.
tmp=$(temp_file)
jq '.inbounds |= map(select(.tag!="socks"))' "$CONFIG_FILE" >"$tmp"
mv -f "$tmp" "$CONFIG_FILE"
traffic_sync_inventory
jq -e '.inbounds.socks.deleted==true and .inbounds.socks.daily["2026-08-24"]==4096' "$TRAFFIC_FILE" >/dev/null

# Clearing a selected inbound also offers retained records for inbounds that
# have already been removed from the current config.
selection_output=$(temp_file)
selected=""
traffic_select_record_tag selected <<<"3" >"$selection_output"
[[ $selected == socks ]]
grep -Fq '3) socks(已删除)' "$selection_output"
rm -f "$selection_output"
confirm() { return 0; }
traffic_clear_tag_records "$selected" >/dev/null
jq -e '.inbounds.socks.daily|length==0' "$TRAFFIC_FILE" >/dev/null

[[ $(traffic_format_bytes 0) == '0 B' ]]
[[ $(traffic_format_bytes 1024) == '1.00 KB' ]]
[[ $(traffic_format_percent 0 107374182400) == '0.00%' ]]
[[ $(traffic_format_percent 1 107374182400) == '<0.01%' ]]
[[ $(traffic_format_cycle '2026-08-24 11:10:16' '2026-09-24 11:10:16') == '2026-08-24 11:10 → 09-24 11:10' ]]
[[ $(traffic_format_cycle '2026-12-24 11:10:16' '2027-01-24 11:10:16') == '2026-12-24 11:10 → 2027-01-24 11:10' ]]

# Backups include the retained traffic file and restore it atomically with the
# rest of sbctl state.
traffic_set_enabled false
archive="${TRAFFIC_FILE%/*}/traffic-backup.tar.gz"
backup_all "$archive" >/dev/null
tmp=$(temp_file)
jq '.inbounds["anytls-new"].daily["2026-08-24"]=1' "$TRAFFIC_FILE" >"$tmp"
install -m 600 "$tmp" "$TRAFFIC_FILE"; rm -f "$tmp"
confirm() { return 0; }
restart_service_checked() { return 0; }
hy2_hop_sync() { return 0; }
validate_candidate() { return 0; }
restore_backup "$archive" >/dev/null
jq -e '.inbounds["anytls-new"].daily["2026-08-24"]==2147483648' "$TRAFFIC_FILE" >/dev/null
BASH

# Monthly limits start at the exact creation time, retain that anchor when the
# quota changes, block only at the quota, and roll over at the next timestamp.
SBCTL_TESTING=1 \
SBCTL_TRAFFIC_BACKEND=nft \
SBCTL_TRAFFIC_TODAY=2026-08-07 \
SBCTL_TRAFFIC_NOW='2026-08-07 18:00:00' \
SBCTL_CONFIG_DIR="$TMP/limits/cfg" \
SBCTL_CONFIG_FILE="$TMP/limits/cfg/config.json" \
SBCTL_META_FILE="$TMP/limits/meta.json" \
SBCTL_TRAFFIC_FILE="$TMP/limits/traffic.json" \
SBCTL_CERT_DIR="$TMP/limits/cfg/certs" \
SBCTL_LOCK_FILE="$TMP/limits/lock" \
bash <<'BASH_LIMITS'
set -Eeuo pipefail
source ./sbctl.sh
write_default_config
tmp=$(temp_file)
jq '.inbounds=[{"type":"anytls","tag":"anytls","listen":"0.0.0.0","listen_port":17225,"users":[]}]' "$CONFIG_FILE" >"$tmp"
mv -f "$tmp" "$CONFIG_FILE"
traffic_set_backend nft
traffic_set_enabled true
traffic_sync_inventory
! traffic_limits_are_enabled
MOCK_COUNTERS=""
traffic_read_counters() { printf '%s' "$MOCK_COUNTERS"; }
traffic_rules_restore() { :; }
traffic_limits_enable >/dev/null
traffic_limits_are_enabled
traffic_limits_disable >/dev/null
! traffic_limits_are_enabled
traffic_limits_enable >/dev/null
traffic_limit_set anytls 1 7 >/dev/null
jq -e '
  .limitsEnabled==true and
  .inbounds.anytls.limit.quotaBytes==1073741824 and
  .inbounds.anytls.limit.usedBytes==0 and
  .inbounds.anytls.limit.cycleStart=="2026-08-07 18:00:00" and
  .inbounds.anytls.limit.cycleEnd=="2026-09-07 18:00:00"
' "$TRAFFIC_FILE" >/dev/null
output=$(traffic_limits_show)
grep -Fq '功能：已启用  ·  已设置：1  ·  已禁用：0' <<<"$output"
grep -Fq '流量  0 B / 1.00 GB  (0.00%)' <<<"$output"
grep -Fq '周期  2026-08-07 18:00 → 09-07 18:00' <<<"$output"

MOCK_COUNTERS=$'anytls\t268435456\n'
traffic_collect
! traffic_limit_is_blocked anytls
MOCK_COUNTERS=$'anytls\t268435456\n'
traffic_collect
traffic_limit_is_blocked anytls
output=$(traffic_limits_show)
grep -Fq '已设置：1  ·  已禁用：1' <<<"$output"
grep -Fq '100.00%' <<<"$output"
grep -Fq '已禁用' <<<"$output"
output=$(traffic_show)
grep -Fq '流量限制：已启用' <<<"$output"
! grep -Fq '已禁用入站' <<<"$output"
MOCK_COUNTERS=""
traffic_limits_disable >/dev/null
! traffic_limits_are_enabled
! traffic_limit_is_blocked anytls
jq -e '.inbounds.anytls.limit.usedBytes==1073741824' "$TRAFFIC_FILE" >/dev/null
traffic_limits_enable >/dev/null
traffic_limit_is_blocked anytls
! traffic_disable 2>/dev/null
traffic_is_enabled

# Changing only the quota must not restart the billing cycle.
SBCTL_TRAFFIC_NOW='2026-08-20 12:34:56'
SBCTL_TRAFFIC_TODAY=2026-08-20
MOCK_COUNTERS=""
traffic_limit_set anytls 2 7 >/dev/null
jq -e '
  .inbounds.anytls.limit.quotaBytes==2147483648 and
  .inbounds.anytls.limit.usedBytes==1073741824 and
  .inbounds.anytls.limit.cycleStart=="2026-08-07 18:00:00" and
  .inbounds.anytls.limit.cycleEnd=="2026-09-07 18:00:00"
' "$TRAFFIC_FILE" >/dev/null

# Changing the schedule keeps usage while updating the next reset.
traffic_limit_set anytls 2 31 09:30 >/dev/null
jq -e '.inbounds.anytls.limit | .usedBytes==1073741824 and .anchorTime=="09:30:00" and .cycleEnd=="2026-08-31 09:30:00"' "$TRAFFIC_FILE" >/dev/null
! traffic_limit_set anytls 2 31 25:00 >/dev/null 2>&1
traffic_limit_set anytls 2 7 18:00 >/dev/null

SBCTL_TRAFFIC_NOW='2026-09-07 17:59:59'
SBCTL_TRAFFIC_TODAY=2026-09-07
traffic_sync_inventory
jq -e '.inbounds.anytls.limit.usedBytes==1073741824' "$TRAFFIC_FILE" >/dev/null
SBCTL_TRAFFIC_NOW='2026-09-07 18:00:00'
traffic_sync_inventory
jq -e '
  .inbounds.anytls.limit.usedBytes==0 and
  .inbounds.anytls.limit.cycleStart=="2026-09-07 18:00:00" and
  .inbounds.anytls.limit.cycleEnd=="2026-10-07 18:00:00"
' "$TRAFFIC_FILE" >/dev/null
# Only explicit refresh, a confirmed clear, or a change of the actual block
# rules may sample. A recoverable rebuild failure leaves live counters intact.
event_file="$TRAFFIC_FILE.events"
traffic_read_counters() {
  printf 'read\n' >>"$event_file"
  [[ ${read_failure:-0} == 0 ]] || return 1
  printf '%s\n' "$MOCK_COUNTERS"
}
traffic_rules_restore() {
  printf 'restore\n' >>"$event_file"
  [[ ${restore_failure:-0} == 0 ]]
}
: >"$event_file"
before=$(cat "$TRAFFIC_FILE")
traffic_menu <<<0 >/dev/null
traffic_limit_menu <<<0 >/dev/null
traffic_limit_set anytls <<<'3' >/dev/null
traffic_clear_all_records <<<N >/dev/null
confirm() { return 1; }
traffic_clear_tag_records anytls >/dev/null
[[ ! -s $event_file && $(cat "$TRAFFIC_FILE") == "$before" ]]
traffic_period_set 4 01:00 >/dev/null
confirm() { return 0; }
traffic_limit_remove anytls >/dev/null
traffic_limit_set anytls 3 7 18:00 >/dev/null
[[ ! -s $event_file ]]

MOCK_COUNTERS=$'anytls\t100'
traffic_limit_menu <<<$'1\n0' >/dev/null
[[ $(cat "$event_file") == $'read\nrestore' ]]
before=$(cat "$TRAFFIC_FILE")
: >"$event_file"
if read_failure=1 traffic_clear_tag_records anytls >/dev/null 2>&1; then exit 1; fi
[[ $(cat "$event_file") == read && $(cat "$TRAFFIC_FILE") == "$before" ]]
: >"$event_file"
if restore_failure=1 traffic_clear_all_records <<<RESET >/dev/null 2>&1; then exit 1; fi
[[ $(cat "$event_file") == $'read\nrestore' && $(cat "$TRAFFIC_FILE") == "$before" ]]

: >"$event_file"
traffic_limit_set anytls 0.00000001 7 18:00 >/dev/null
[[ $(cat "$event_file") == $'read\nrestore' ]]
traffic_limit_is_blocked anytls
jq -e '.inbounds.anytls.limit.usedBytes==400' "$TRAFFIC_FILE" >/dev/null
: >"$event_file"
MOCK_COUNTERS=''
traffic_clear_tag_records anytls >/dev/null
[[ $(cat "$event_file") == $'read\nrestore' ]]
! traffic_limit_is_blocked anytls
jq -e '.inbounds.anytls.daily=={} and .inbounds.anytls.limit.usedBytes==0' "$TRAFFIC_FILE" >/dev/null

BASH_LIMITS

# nft JSON snapshots are grouped by inbound tag across upload/download rules.
SBCTL_TESTING=1 \
SBCTL_CONFIG_DIR="$TMP/nft/cfg" \
SBCTL_CONFIG_FILE="$TMP/nft/cfg/config.json" \
SBCTL_META_FILE="$TMP/nft/meta.json" \
SBCTL_TRAFFIC_FILE="$TMP/nft/traffic.json" \
SBCTL_CERT_DIR="$TMP/nft/cfg/certs" \
SBCTL_LOCK_FILE="$TMP/nft/lock" \
bash <<'BASH_NFT'
set -Eeuo pipefail
source ./sbctl.sh
nft() {
  [[ $1 == -j ]] || return 1
  cat <<'JSON'
{"nftables":[
  {"rule":{"comment":"sbctl-traffic:anytls","expr":[{"counter":{"packets":2,"bytes":100}}]}},
  {"rule":{"comment":"sbctl-traffic:count:anytls","expr":[{"counter":{"packets":3,"bytes":250}}]}},
  {"rule":{"comment":"sbctl-traffic:block:anytls","expr":[{"counter":{"packets":4,"bytes":999}}]}},
  {"rule":{"comment":"unrelated","expr":[{"counter":{"packets":1,"bytes":999}}]}},
  {"rule":{"comment":"sbctl-traffic:socks","expr":[{"counter":{"packets":1,"bytes":50}}]}}
]}
JSON
}
rows=$(traffic_read_nft_counters | sort)
grep -Fxq $'socks\t50' <<<"$rows"
grep -Fxq $'anytls\t350' <<<"$rows"
! traffic_clear_nft_rules 2>/dev/null
BASH_NFT

# Real nft JSON includes table and chain objects alongside rule objects. Those
# non-rule nodes must not be mistaken for foreign rules in an sbctl-owned table.
SBCTL_TESTING=1 \
SBCTL_CONFIG_DIR="$TMP/nft-owned/cfg" \
SBCTL_CONFIG_FILE="$TMP/nft-owned/cfg/config.json" \
SBCTL_META_FILE="$TMP/nft-owned/meta.json" \
SBCTL_TRAFFIC_FILE="$TMP/nft-owned/traffic.json" \
SBCTL_CERT_DIR="$TMP/nft-owned/cfg/certs" \
SBCTL_LOCK_FILE="$TMP/nft-owned/lock" \
CASE_DIR="$TMP/nft-owned" \
bash <<'BASH_NFT_OWNED'
set -Eeuo pipefail
source ./sbctl.sh
mkdir -p "$CASE_DIR"
nft() {
  if [[ ${1-} == -j ]]; then
    cat <<'JSON'
{"nftables":[
  {"metainfo":{"version":"1.0.9"}},
  {"table":{"family":"inet","name":"sbctl_traffic"}},
  {"chain":{"family":"inet","table":"sbctl_traffic","name":"input"}},
  {"chain":{"family":"inet","table":"sbctl_traffic","name":"output"}},
  {"rule":{"family":"inet","table":"sbctl_traffic","chain":"input","comment":"sbctl-traffic:count:anytls","expr":[]}}
]}
JSON
    return 0
  fi
  local IFS=' '; printf '%s\n' "$*" >>"$CASE_DIR/nft-calls"
}
traffic_clear_nft_rules
grep -Fxq 'delete table inet sbctl_traffic' "$CASE_DIR/nft-calls"
BASH_NFT_OWNED

# iptables fallback counts only accounting rules and places DROP rules before
# the counter/RETURN rules for an exhausted inbound.
SBCTL_TESTING=1 \
SBCTL_TRAFFIC_BACKEND=iptables \
SBCTL_TRAFFIC_TODAY=2026-08-24 \
SBCTL_TRAFFIC_NOW='2026-08-24 12:01:00' \
SBCTL_CONFIG_DIR="$TMP/iptables/cfg" \
SBCTL_CONFIG_FILE="$TMP/iptables/cfg/config.json" \
SBCTL_META_FILE="$TMP/iptables/meta.json" \
SBCTL_TRAFFIC_FILE="$TMP/iptables/traffic.json" \
SBCTL_CERT_DIR="$TMP/iptables/cfg/certs" \
SBCTL_LOCK_FILE="$TMP/iptables/lock" \
CASE_DIR="$TMP/iptables" \
bash <<'BASH_IPTABLES'
set -Eeuo pipefail
source ./sbctl.sh
trap - ERR
mkdir -p "$CASE_DIR"
command_exists() { [[ ${1-} == iptables || ${1-} == iptables-save || ${1-} == iptables-restore ]]; }
iptables-save() { printf "*filter\nCOMMIT\n"; }
iptables-restore() { cat >/dev/null; }
write_default_config
tmp=$(temp_file)
jq '.inbounds=[{"type":"anytls","tag":"anytls","listen":"0.0.0.0","listen_port":17225,"users":[]}]' "$CONFIG_FILE" >"$tmp"
mv -f "$tmp" "$CONFIG_FILE"
traffic_init_file
tmp=$(temp_file)
jq '.enabled=true | .limitsEnabled=true | .backend="iptables" |
  .inbounds.anytls={protocol:"anytls",port:17225,deleted:false,daily:{},limit:{enabled:true,quotaBytes:100,
    anchorDay:24,anchorTime:"12:00:00",cycleStart:"2026-08-24 12:00:00",cycleEnd:"2026-09-24 12:00:00",usedBytes:100}}' \
  "$TRAFFIC_FILE" >"$tmp"
install -m 600 "$tmp" "$TRAFFIC_FILE"; rm -f "$tmp"

IPTABLES_MODE=read
iptables() {
  if [[ $IPTABLES_MODE == read && ${3-} == -L ]]; then
    cat <<'TABLE'
Chain mock (1 references)
 pkts bytes target prot opt in out source destination
 1 100 RETURN tcp -- * * 0.0.0.0/0 0.0.0.0/0 /* sbctl-traffic:count:anytls */
 1 999 DROP tcp -- * * 0.0.0.0/0 0.0.0.0/0 /* sbctl-traffic:block:anytls */
TABLE
    return 0
  fi
  if [[ ${3-} == -S || ${3-} == -C ]]; then return 1; fi
  local IFS=' '; printf '%s\n' "$*" >>"$CASE_DIR/iptables-calls"
}
rows=$(traffic_read_iptables_counters)
[[ $(grep -Fc $'anytls\t100' <<<"$rows") == 2 ]]
! grep -Fq $'anytls\t999' <<<"$rows"

IPTABLES_MODE=write
traffic_restore_iptables_rules
drop_line=$(grep -nF -- '--comment sbctl-traffic:block:anytls -j DROP' "$CASE_DIR/iptables-calls" | head -1 | cut -d: -f1)
count_line=$(grep -nF -- '--comment sbctl-traffic:count:anytls -j RETURN' "$CASE_DIR/iptables-calls" | head -1 | cut -d: -f1)
[[ -n $drop_line && -n $count_line && $drop_line -lt $count_line ]]
BASH_IPTABLES

# Rule generation covers TCP, SOCKS TCP+UDP and Hysteria2 UDP, and the
# systemd timer is installed as an sbctl-owned one-minute collector.
mkdir -p "$TMP/runtime/bin" "$TMP/runtime/systemd" "$TMP/runtime/cfg"
printf '#!/usr/bin/env bash\nexit 0\n' >"$TMP/runtime/bin/sbctl"
chmod 755 "$TMP/runtime/bin/sbctl"
SBCTL_TESTING=1 \
SBCTL_TRAFFIC_BACKEND=nft \
SBCTL_CONFIG_DIR="$TMP/runtime/cfg" \
SBCTL_CONFIG_FILE="$TMP/runtime/cfg/config.json" \
SBCTL_META_FILE="$TMP/runtime/meta.json" \
SBCTL_TRAFFIC_FILE="$TMP/runtime/traffic.json" \
SBCTL_CERT_DIR="$TMP/runtime/cfg/certs" \
SBCTL_LOCK_FILE="$TMP/runtime/lock" \
SBCTL_SYSTEMD_UNIT_DIR="$TMP/runtime/systemd" \
SBCTL_COMMAND_PATH="$TMP/runtime/bin/sbctl" \
SBCTL_SYMLINK_PATH="$TMP/runtime/bin/sbctl-link" \
CASE_DIR="$TMP/runtime" \
bash <<'BASH_RUNTIME'
set -Eeuo pipefail
source ./sbctl.sh
write_default_config
tmp=$(temp_file)
jq '.inbounds=[
  {"type":"anytls","tag":"anytls","listen":"0.0.0.0","listen_port":17225,"users":[]},
  {"type":"socks","tag":"socks","listen":"0.0.0.0","listen_port":5000,"users":[]},
  {"type":"hysteria2","tag":"hy2","listen":"0.0.0.0","listen_port":24443,"users":[]}
]' "$CONFIG_FILE" >"$tmp"; mv -f "$tmp" "$CONFIG_FILE"
traffic_set_backend nft
traffic_init_file
tmp=$(temp_file)
jq '.limitsEnabled=true | .inbounds.anytls={protocol:"anytls",port:17225,deleted:false,daily:{},limit:{enabled:true,quotaBytes:100,anchorDay:24,anchorTime:"12:00:00",cycleStart:"2026-08-24 12:00:00",cycleEnd:"2026-09-24 12:00:00",usedBytes:100}}' "$TRAFFIC_FILE" >"$tmp"
install -m 600 "$tmp" "$TRAFFIC_FILE"; rm -f "$tmp"

nft() {
  if [[ $1 == -j ]]; then printf '%s\n' '{"nftables":[]}'; return 0; fi
  if [[ $1 == -f ]]; then cat "$2" >>"$CASE_DIR/nft-calls"; return 0; fi
  local IFS=' '; printf '%s\n' "$*" >>"$CASE_DIR/nft-calls"
}
traffic_rules_restore
grep -Fq 'add rule inet sbctl_traffic input tcp dport 17225 drop comment "sbctl-traffic:block:anytls"' "$CASE_DIR/nft-calls"
grep -Fq 'add rule inet sbctl_traffic output tcp sport 17225 drop comment "sbctl-traffic:block:anytls"' "$CASE_DIR/nft-calls"
grep -Fq 'add rule inet sbctl_traffic input tcp dport 17225 counter comment "sbctl-traffic:count:anytls"' "$CASE_DIR/nft-calls"
grep -Fq 'add rule inet sbctl_traffic input tcp dport 5000 counter comment "sbctl-traffic:count:socks"' "$CASE_DIR/nft-calls"
grep -Fq 'add rule inet sbctl_traffic input udp dport 5000 counter comment "sbctl-traffic:count:socks"' "$CASE_DIR/nft-calls"
grep -Fq 'add rule inet sbctl_traffic input udp dport 24443 counter comment "sbctl-traffic:count:hy2"' "$CASE_DIR/nft-calls"
! grep -Fq 'sbctl-traffic:block:socks' "$CASE_DIR/nft-calls"
! grep -Fq 'udp dport 17225' "$CASE_DIR/nft-calls"
# A rejected batch must not issue a separate destructive delete command.
nft() {
  if [[ $1 == -j ]]; then printf '%s\n' '{"nftables":[]}'; return 0; fi
  if [[ $1 == -f ]]; then cp "$2" "$CASE_DIR/failed-batch"; return 1; fi
  printf 'unexpected operation\n' >>"$CASE_DIR/nft-unexpected"
  return 1
}
if traffic_rules_restore; then exit 1; fi
[[ ! -e $CASE_DIR/nft-unexpected ]]
grep -Fq 'delete table inet sbctl_traffic' "$CASE_DIR/failed-batch"
grep -Fq 'add rule inet sbctl_traffic input tcp dport 17225 drop' "$CASE_DIR/failed-batch"

init_system() { printf systemd; }
systemctl() { local IFS=' '; printf '%s\n' "$*" >>"$CASE_DIR/systemctl-calls"; }
traffic_timer_install
grep -Fxq 'OnUnitActiveSec=1min' "$TRAFFIC_SYSTEMD_TIMER"
grep -Fxq 'NoNewPrivileges=true' "$TRAFFIC_SYSTEMD_SERVICE"
grep -Fxq 'ProtectSystem=strict' "$TRAFFIC_SYSTEMD_SERVICE"
grep -Fxq "ExecStart=$QUICK_COMMAND internal-traffic-collect" "$TRAFFIC_SYSTEMD_SERVICE"
[[ $(meta_resource_get trafficService) == "$TRAFFIC_SYSTEMD_SERVICE" ]]
[[ $(meta_resource_get trafficTimer) == "$TRAFFIC_SYSTEMD_TIMER" ]]
traffic_timer_remove
[[ ! -e $TRAFFIC_SYSTEMD_SERVICE && ! -e $TRAFFIC_SYSTEMD_TIMER ]]
BASH_RUNTIME

# Returning from either quota-menu state is a successful navigation action;
# it must not bubble the preceding boolean probe's status up to traffic_menu.
SBCTL_TESTING=1 bash <<'BASH_MENU_RETURN'
set -Eeuo pipefail
source ./sbctl.sh
clear_screen() { :; }
traffic_is_enabled() { return 0; }
traffic_collect() { :; }
traffic_limits_show() { :; }
traffic_limits_are_enabled() { return 1; }
traffic_limit_menu <<<"0" >/dev/null
traffic_limits_are_enabled() { return 0; }
traffic_limit_menu <<<"0" >/dev/null
BASH_MENU_RETURN

# A shared display period starts at the configured wall-clock time. Existing
# daily data is seeded approximately, while new samples follow the exact
# collection-side boundary; quota anchors are independent.
SBCTL_TESTING=1 \
SBCTL_TRAFFIC_TODAY=2026-08-24 \
SBCTL_TRAFFIC_NOW='2026-08-24 12:00:00' \
SBCTL_CONFIG_DIR="$TMP/period/cfg" \
SBCTL_CONFIG_FILE="$TMP/period/cfg/config.json" \
SBCTL_META_FILE="$TMP/period/meta.json" \
SBCTL_TRAFFIC_FILE="$TMP/period/traffic.json" \
SBCTL_CERT_DIR="$TMP/period/cfg/certs" \
SBCTL_LOG_DIR="$TMP/period/log" \
SBCTL_LOCK_FILE="$TMP/period/lock" \
bash <<'BASH_PERIOD'
set -Eeuo pipefail
source ./sbctl.sh
write_default_config
tmp=$(temp_file)
jq '.inbounds=[{"type":"anytls","tag":"anytls","listen":"0.0.0.0","listen_port":17225,"users":[]}]' "$CONFIG_FILE" >"$tmp"
mv -f "$tmp" "$CONFIG_FILE"
traffic_init_file
tmp=$(temp_file)
jq '.inbounds.anytls={protocol:"anytls",port:17225,deleted:false,daily:{"2026-08-21":100,"2026-08-22":200,"2026-08-24":300},limit:{enabled:true,quotaBytes:1000,resetDay:7,anchorDay:7,anchorTime:"09:00:00",cycleStart:"2026-08-07 09:00:00",cycleEnd:"2026-09-07 09:00:00",usedBytes:600}}' "$TRAFFIC_FILE" >"$tmp"
install -m 600 "$tmp" "$TRAFFIC_FILE"; rm -f "$tmp"
traffic_period_set 22 18:30 >/dev/null
! traffic_period_set 22 18:30:15 2>/dev/null
[[ $(traffic_period_start '2026-08-22 18:29:59') == '2026-07-22 18:30:00' ]]
[[ $(traffic_period_start '2026-08-22 18:30:00') == '2026-08-22 18:30:00' ]]
[[ $(traffic_period_bounds '2026-08-24 12:00:00') == $'2026-08-22 18:30:00\t2026-09-22 18:30:00' ]]
jq -e '.inbounds.anytls.cycles["2026-08-22 18:30:00"]==500 and .inbounds.anytls.limit.anchorDay==7 and .inbounds.anytls.limit.usedBytes==600' "$TRAFFIC_FILE" >/dev/null
output=$(traffic_show)
grep -Fq '统计范围：2026-08-22 18:30:00 ～ 2026-09-22 18:30:00' <<<"$output"
grep -Fq '全部入站：500 B' <<<"$output"
MOCK_COUNTERS=$'anytls\t50'
traffic_read_counters() { printf '%s\n' "$MOCK_COUNTERS"; }
traffic_rules_restore() { :; }
traffic_set_enabled true
tmp=$(temp_file)
jq '.inbounds.anytls.limit.cycleStart="2026-09-07 09:00:00" | .inbounds.anytls.limit.cycleEnd="2026-10-07 09:00:00" | .inbounds.anytls.limit.usedBytes=600' "$TRAFFIC_FILE" >"$tmp"
install -m 600 "$tmp" "$TRAFFIC_FILE"; rm -f "$tmp"
SBCTL_TRAFFIC_NOW='2026-09-22 18:29:59'
SBCTL_TRAFFIC_TODAY=2026-09-22
traffic_collect
SBCTL_TRAFFIC_NOW='2026-09-22 18:30:00'
traffic_collect
jq -e '.inbounds.anytls.cycles["2026-08-22 18:30:00"]==null and .inbounds.anytls.cycles["2026-09-22 18:30:00"]==100 and .inbounds.anytls.daily["2026-09-22"]==100 and (.inbounds.anytls.daily|length)==1 and .inbounds.anytls.limit.usedBytes==800' "$TRAFFIC_FILE" >/dev/null
[[ $(traffic_period_start '2026-02-28 23:59:59') == '2026-02-22 18:30:00' ]]
traffic_period_set 31 00:00 >/dev/null
[[ $(traffic_period_bounds '2026-02-28 23:59:59') == $'2026-02-28 00:00:00\t2026-03-31 00:00:00' ]]
[[ $(traffic_period_bounds '2028-02-29 12:00:00') == $'2028-02-29 00:00:00\t2028-03-31 00:00:00' ]]
[[ $(traffic_period_bounds '2026-04-30 12:00:00') == $'2026-04-30 00:00:00\t2026-05-31 00:00:00' ]]
BASH_PERIOD

# Failures must remain visible even when functions are invoked in conditionals.
SBCTL_TESTING=1 SBCTL_TRAFFIC_FILE="$TMP/failure/traffic.json" bash <<'BASH_FAILURE'
set -Eeuo pipefail
source ./sbctl.sh
mkdir -p "$(dirname "$TRAFFIC_FILE")"
printf '{"backend":"nft"}\n' >"$TRAFFIC_FILE"
traffic_init_file() { :; }
install() { return 1; }
if traffic_set_backend iptables; then exit 1; fi
[[ $(jq -r .backend "$TRAFFIC_FILE") == nft ]]
command_exists() { [[ $1 == iptables ]]; }
traffic_clear_iptables_rules() { :; }
iptables() { return 1; }
if traffic_restore_iptables_rules; then exit 1; fi
BASH_FAILURE

printf 'traffic accounting unit checks passed.\n'
