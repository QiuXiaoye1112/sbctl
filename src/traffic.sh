# shellcheck shell=bash
# User traffic runtime. Old table and chain names are for upgrade cleanup only.
TRAFFIC_NFT_TABLE="sbctl_traffic"
TRAFFIC_IPTABLES_IN_CHAIN="SBCTL_TRAFFIC_IN"
TRAFFIC_IPTABLES_OUT_CHAIN="SBCTL_TRAFFIC_OUT"
TRAFFIC_LOCK="${SBCTL_TRAFFIC_LOCK:-${LOCK_FILE}.traffic}"
TRAFFIC_COLLECT_INTERVAL="${SBCTL_TRAFFIC_COLLECT_INTERVAL:-60}"
TRAFFIC_SYSTEMD_SERVICE="${SYSTEMD_UNIT_DIR}/sbctl-traffic-collect.service"
TRAFFIC_SYSTEMD_TIMER="${SYSTEMD_UNIT_DIR}/sbctl-traffic-collect.timer"
TRAFFIC_OPENRC_SERVICE="${OPENRC_INIT_DIR}/sbctl-traffic-collect"

traffic_now() {
  if [[ -n ${SBCTL_TRAFFIC_NOW:-} ]]; then printf '%s' "$SBCTL_TRAFFIC_NOW"; else date '+%Y-%m-%d %H:%M:%S'; fi
}

traffic_validate_date() {
  local value=${1-} year month day max_day
  [[ $value =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2})$ ]] || return 1
  year=$((10#${BASH_REMATCH[1]})); month=$((10#${BASH_REMATCH[2]})); day=$((10#${BASH_REMATCH[3]}))
  ((year >= 1970 && month >= 1 && month <= 12 && day >= 1)) || return 1
  traffic_days_in_month "$year" "$month" max_day
  ((day <= max_day))
}

traffic_validate_timestamp() {
  local value=${1-} date_part hour minute second
  [[ $value =~ ^([0-9]{4}-[0-9]{2}-[0-9]{2})\ ([0-9]{2}):([0-9]{2}):([0-9]{2})$ ]] || return 1
  date_part=${BASH_REMATCH[1]}; hour=$((10#${BASH_REMATCH[2]})); minute=$((10#${BASH_REMATCH[3]})); second=$((10#${BASH_REMATCH[4]}))
  traffic_validate_date "$date_part" && ((hour <= 23 && minute <= 59 && second <= 59))
}

traffic_days_in_month() {
  local year=$((10#$1)) month=$((10#$2))
  local days
  case $month in
    1|3|5|7|8|10|12) days=31 ;;
    4|6|9|11) days=30 ;;
    2)
      if ((year % 400 == 0 || (year % 4 == 0 && year % 100 != 0))); then days=29; else days=28; fi
      ;;
    *) return 1 ;;
  esac
  if [[ -n ${3-} ]]; then printf -v "$3" '%s' "$days"; else printf '%s' "$days"; fi
}

traffic_limit_next_timestamp() {
  local reference=$1 anchor_day=$2 anchor_time=$3 year month total max_day
  traffic_validate_timestamp "$reference" || return 1
  [[ $anchor_day =~ ^[0-9]+$ ]] && ((10#$anchor_day >= 1 && 10#$anchor_day <= 31)) || return 1
  [[ $anchor_time =~ ^([0-9]{2}):([0-9]{2}):([0-9]{2})$ ]] || return 1
  ((10#${BASH_REMATCH[1]} <= 23 && 10#${BASH_REMATCH[2]} <= 59 && 10#${BASH_REMATCH[3]} <= 59)) || return 1
  year=$((10#${reference:0:4})); month=$((10#${reference:5:2}))
  total=$((year * 12 + month))
  year=$((total / 12)); month=$((total % 12 + 1))
  max_day=$(traffic_days_in_month "$year" "$month")
  ((10#$anchor_day <= max_day)) || anchor_day=$max_day
  printf '%04d-%02d-%02d %s' "$year" "$month" "$((10#$anchor_day))" "$anchor_time"
}

traffic_iso_compare() {
  local left=${1//[-: ]/} operator=$2 right=${3//[-: ]/}
  [[ $left =~ ^[0-9]+$ && $right =~ ^[0-9]+$ ]] || return 2
  case $operator in
    lt) ((10#$left < 10#$right)) ;;
    le) ((10#$left <= 10#$right)) ;;
    ge) ((10#$left >= 10#$right)) ;;
    gt) ((10#$left > 10#$right)) ;;
    *) return 2 ;;
  esac
}

traffic_limit_first_cycle_end() {
  local reference=$1 reset_day=$2 reset_time=$3 year month max_day candidate
  traffic_validate_timestamp "$reference" || return 1
  [[ $reset_day =~ ^[0-9]+$ ]] && ((10#$reset_day >= 1 && 10#$reset_day <= 31)) || return 1
  [[ $reset_time =~ ^([0-9]{2}):([0-9]{2}):([0-9]{2})$ ]] || return 1
  ((10#${BASH_REMATCH[1]} <= 23 && 10#${BASH_REMATCH[2]} <= 59 && 10#${BASH_REMATCH[3]} <= 59)) || return 1
  year=$((10#${reference:0:4})); month=$((10#${reference:5:2}))
  max_day=$(traffic_days_in_month "$year" "$month")
  ((10#$reset_day <= max_day)) || reset_day=$max_day
  candidate=$(printf '%04d-%02d-%02d %s' "$year" "$month" "$reset_day" "$reset_time")
  if traffic_iso_compare "$candidate" gt "$reference"; then printf '%s' "$candidate"; else traffic_limit_next_timestamp "$reference" "$2" "$reset_time"; fi
}

traffic_limit_quota_bytes() {
  local value=$1 bytes
  [[ $value =~ ^[0-9]+([.][0-9]+)?$ ]] || return 1
  bytes=$(awk -v value="$value" 'BEGIN {printf "%.0f", value * 1073741824}')
  [[ $bytes =~ ^[0-9]+$ ]] && ((bytes > 0)) || return 1
  printf '%s' "$bytes"
}

traffic_lock_acquire() {
  local attempt=0 owner=""
  mkdir -p "$(dirname "$TRAFFIC_LOCK")"
  while ! mkdir "$TRAFFIC_LOCK" 2>/dev/null; do
    owner=$(cat "$TRAFFIC_LOCK/pid" 2>/dev/null || true)
    if [[ $owner =~ ^[0-9]+$ ]] && ! kill -0 "$owner" 2>/dev/null; then
      rm -f "$TRAFFIC_LOCK/pid" 2>/dev/null || true
      rmdir "$TRAFFIC_LOCK" 2>/dev/null || true
      continue
    fi
    attempt=$((attempt + 1))
    ((attempt < 100)) || return 1
    sleep 0.05
  done
  printf '%s\n' "$$" >"$TRAFFIC_LOCK/pid"
}

traffic_lock_release() {
  local owner
  owner=$(cat "$TRAFFIC_LOCK/pid" 2>/dev/null || true)
  [[ $owner != "$$" ]] || rm -f "$TRAFFIC_LOCK/pid" 2>/dev/null || true
  rmdir "$TRAFFIC_LOCK" 2>/dev/null || true
}

traffic_state_candidate() {
  mktemp "$(dirname "$TRAFFIC_FILE")/.traffic.XXXXXX"
}

traffic_write_file() {
  local source=$1 staging
  staging=$(traffic_state_candidate) || return 1
  if ! install -m 600 "$source" "$staging" || ! mv -f "$staging" "$TRAFFIC_FILE"; then
    rm -f "$staging"
    return 1
  fi
}

traffic_recorded_backend() {
  [[ -f $TRAFFIC_FILE ]] || return 0
  jq -r '.backend // empty' "$TRAFFIC_FILE" 2>/dev/null
}

traffic_clear_nft_rules() {
  command_exists nft || return 1
  local payload
  payload=$(nft -j list tables) || return 1
  jq -e 'any(.nftables[]?.table; .family=="inet" and .name=="sbctl_traffic")' <<<"$payload" >/dev/null || return 0
  payload=$(nft -j list table inet "$TRAFFIC_NFT_TABLE") || return 1
  if ! jq -e '
    (.nftables|type=="array") and
    all(.nftables[]; has("metainfo") or has("table") or
      (has("chain") and (.chain.name=="input" or .chain.name=="output") and .chain.hook==.chain.name and .chain.prio == -5) or
      (has("rule") and ((.rule.comment // "")|test("^sbctl-traffic:(count|block):"))))
  ' <<<"$payload" >/dev/null; then
    warn "nftables 表 ${TRAFFIC_NFT_TABLE} 含有非 sbctl 规则，拒绝删除。"
    return 1
  fi
  nft delete table inet "$TRAFFIC_NFT_TABLE" >/dev/null 2>&1 || return 1
}

traffic_clear_iptables_rules() {
  local command parent chain rules rc=0
  command_exists iptables || command_exists ip6tables || return 1
  for command in iptables ip6tables; do
    command_exists "$command" || continue
    "$command" -t filter -S >/dev/null || return 1
    for chain in "$TRAFFIC_IPTABLES_IN_CHAIN" "$TRAFFIC_IPTABLES_OUT_CHAIN"; do
      rules=$("$command" -t filter -S "$chain" 2>/dev/null) || continue
      if awk -v chain="$chain" '$1=="-A" && $2==chain && $0 !~ /--comment "?sbctl-traffic:(block|count):/ {bad=1} END{exit bad}' <<<"$rules"; then :
      else
        warn "${command} 链 ${chain} 含有非 sbctl 规则，拒绝删除。"
        return 1
      fi
    done
    for parent in INPUT OUTPUT; do
      [[ $parent == INPUT ]] && chain=$TRAFFIC_IPTABLES_IN_CHAIN || chain=$TRAFFIC_IPTABLES_OUT_CHAIN
      while "$command" -t filter -C "$parent" -j "$chain" >/dev/null 2>&1; do
        "$command" -t filter -D "$parent" -j "$chain" >/dev/null 2>&1 || break
      done
      "$command" -t filter -F "$chain" >/dev/null 2>&1 || true
      "$command" -t filter -X "$chain" >/dev/null 2>&1 || true
      "$command" -t filter -S "$chain" >/dev/null 2>&1 && rc=1
    done
  done
  ((rc == 0)) || { warn "iptables 流量统计链仍被其他规则引用，未能安全删除。"; return 1; }
}

traffic_rules_clear() {
  case $(traffic_recorded_backend) in
    nft) traffic_clear_nft_rules;;
    iptables) traffic_clear_iptables_rules;;
  esac
}


traffic_init_file() {
  local tmp
  mkdir -p "$(dirname "$TRAFFIC_FILE")" || return 1
  if [[ -e $TRAFFIC_FILE ]]; then
    jq -e 'type=="object" and ((.inbounds // {})|type=="object")' "$TRAFFIC_FILE" >/dev/null ||
      { error "流量数据库无效，保留原文件。"; return 1; }
    return 0
  fi
  tmp=$(traffic_state_candidate) || return 1
  printf '%s\n' '{"schema":2}' >"$tmp" && mv "$tmp" "$TRAFFIC_FILE"
}

# Keep the original counters and limits as inert history in the same backup.
# Leave backend in place on cleanup failure so the next upgrade can retry.
traffic_migrate_legacy() {
  local tmp rc=0
  [[ -f $TRAFFIC_FILE ]] || return 0
  jq -e '.schema==2 and (has("inbounds")|not) and (.backend // "")==""' "$TRAFFIC_FILE" >/dev/null && return 0
  traffic_lock_acquire || return 1
  tmp=$(traffic_state_candidate) || { traffic_lock_release; return 1; }
  if traffic_rules_clear && jq -e '
    if has("inbounds") or has("limitsEnabled") then
      {schema:2, legacyInbound:del(.userTraffic)} +
        (if has("userTraffic") then {userTraffic} else {} end)
    else .schema=2 | del(.backend) end
  ' "$TRAFFIC_FILE" >"$tmp" && traffic_write_file "$tmp"; then :
  else
    warn "旧入站规则或记录未能安全迁移，请检查并重新运行安装命令。"
    rc=1
  fi
  rm -f "$tmp"; traffic_lock_release; return "$rc"
}

traffic_collect() {
  user_traffic_enabled || return 0
  user_traffic_command collect
}

traffic_timer_install() {
  [[ -x $QUICK_COMMAND ]] || install_quick_command || return 1
  case $(init_system) in
    systemd)
      cat >"$TRAFFIC_SYSTEMD_SERVICE" <<EOF_SERVICE || return 1
[Unit]
Description=Collect sbctl traffic counters
After=network-online.target

[Service]
Type=oneshot
ExecStart=${QUICK_COMMAND} internal-traffic-collect
UMask=0077
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=$(dirname "$TRAFFIC_FILE") $(dirname "$TRAFFIC_LOCK") $CONFIG_DIR
EOF_SERVICE
      cat >"$TRAFFIC_SYSTEMD_TIMER" <<EOF_TIMER || return 1
[Unit]
Description=Collect sbctl traffic every minute

[Timer]
OnBootSec=2min
OnUnitActiveSec=1min
RandomizedDelaySec=5s
Persistent=true

[Install]
WantedBy=timers.target
EOF_TIMER
      systemctl daemon-reload || return 1
      systemctl enable --now sbctl-traffic-collect.timer >/dev/null 2>&1 || return 1
      meta_resource_register trafficService "$TRAFFIC_SYSTEMD_SERVICE" || return 1
      meta_resource_register trafficTimer "$TRAFFIC_SYSTEMD_TIMER" || return 1
      ;;
    openrc)
      cat >"$TRAFFIC_OPENRC_SERVICE" <<EOF_RC || return 1
#!/sbin/openrc-run
name="sbctl traffic collector"
description="Collect sbctl traffic counters"
command="${QUICK_COMMAND}"
command_args="internal-traffic-watch"
command_user="root:root"
supervisor="supervise-daemon"
respawn_delay=3
respawn_max=0
$(printf '%s' 'depend() { need net; after sing-box; }')
EOF_RC
      chmod 755 "$TRAFFIC_OPENRC_SERVICE" || return 1
      rc-update add sbctl-traffic-collect default >/dev/null 2>&1 || return 1
      rc-service sbctl-traffic-collect restart >/dev/null 2>&1 || return 1
      meta_resource_register trafficService "$TRAFFIC_OPENRC_SERVICE"
      ;;
    *) warn "未检测到 systemd 或 OpenRC，无法安装流量采集任务。"; return 1;;
  esac
}

traffic_timer_remove() {
  case $(init_system) in
    systemd)
      if [[ -e $TRAFFIC_SYSTEMD_TIMER ]]; then
        systemctl disable --now sbctl-traffic-collect.timer >/dev/null 2>&1 || return 1
      fi
      if [[ -e $TRAFFIC_SYSTEMD_SERVICE ]]; then
        systemctl stop sbctl-traffic-collect.service >/dev/null 2>&1 || return 1
      fi
      rm -f "$TRAFFIC_SYSTEMD_SERVICE" "$TRAFFIC_SYSTEMD_TIMER" || return 1
      systemctl daemon-reload >/dev/null 2>&1 || return 1
      ;;
    openrc)
      if [[ -e $TRAFFIC_OPENRC_SERVICE ]]; then
        rc-service sbctl-traffic-collect stop >/dev/null 2>&1 || return 1
        rc-update del sbctl-traffic-collect default >/dev/null 2>&1 || return 1
        rm -f "$TRAFFIC_OPENRC_SERVICE" || return 1
      fi
      ;;
  esac
}

traffic_runtime_ensure() {
  traffic_migrate_legacy || return 1
  user_traffic_enabled || return 0
  traffic_timer_install
}

traffic_runtime_stop() {
  traffic_timer_remove || return 1
  traffic_rules_clear
}

traffic_remove_all() {
  traffic_runtime_stop || return 1
  rm -f "$TRAFFIC_FILE" "${TRAFFIC_FILE}.pending"
  rmdir "$(dirname "$TRAFFIC_FILE")" 2>/dev/null || true
}

internal_traffic_collect() { traffic_collect; }

internal_traffic_watch() {
  require_root internal-traffic-watch
  trap 'traffic_collect >/dev/null 2>&1 || true; exit 0' INT TERM
  while user_traffic_enabled; do
    traffic_collect || true
    sleep "$TRAFFIC_COLLECT_INTERVAL" & wait $!
  done
}
