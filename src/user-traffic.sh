# shellcheck shell=bash
user_traffic_enabled() {
  [[ -s $TRAFFIC_FILE ]] && jq -e '.userTraffic.enabled==true' "$TRAFFIC_FILE" >/dev/null
}

# The r2 core resets counters on read. Under the traffic lock, drain the
# previous sample before reading again or changing any account identities.
user_traffic_flush_pending() {
  local pending="${TRAFFIC_FILE}.pending" tmp
  [[ -e $pending ]] || return 0
  tmp=$(traffic_state_candidate) || return 1
  # Commit the receipt with the totals. Retrying after a crash between the
  # database rename and journal removal must not add the sample twice.
  if ! jq -es --slurpfile db "$TRAFFIC_FILE" '
    (if length!=1 or (.[0].id|type)!="string" or (.[0].stats|type)!="object"
    or any(.[0].stats[]; type!="number" or .<0) then error("invalid pending sample") else .[0] end) as $sample |
    $db[0] |
    if .userTraffic.lastSampleId==$sample.id then . else
      .userTraffic.lastSampleId=$sample.id |
      .userTraffic.lastSample=$sample.time |
      .userTraffic.accounts |= map(
        if .duplicate then . else
          ("user>>>"+(.counter // .name)+">>>traffic>>>") as $key |
          .up+=($sample.stats[$key+"uplink"] // 0) |
          .down+=($sample.stats[$key+"downlink"] // 0)
        end)
    end
  ' "$pending" >"$tmp" || ! traffic_write_file "$tmp"; then
    rm -f "$tmp"
    warn "用户流量写入失败，已保留待入账记录，下次采集前重试。"
    return 1
  fi
  rm -f "$tmp" "$pending"
}

user_traffic_sample() {
  local tmp now id
  user_traffic_flush_pending || return 1
  tmp=$(traffic_state_candidate) || return 1
  now=$(traffic_now)
  id=$(cat /proc/sys/kernel/random/uuid) || { rm -f "$tmp"; return 1; }
  if ! "$SING_BOX_BIN" sbctl-stats | jq -es --arg time "$now" --arg id "$id" '
    if length!=1 or (.[0]|type)!="object" or any(.[0][]; type!="number" or .<0)
    then error("invalid stats") else {id:$id,time:$time,stats:.[0]} end
  ' >"$tmp" || ! mv -f "$tmp" "${TRAFFIC_FILE}.pending"; then
    rm -f "$tmp"; warn "用户采集或暂存失败，保留上次记录及限制。"; return 1
  fi
  user_traffic_flush_pending
}

# Candidate accounts follow config identity changes. A deleted identity cannot
# transfer quota or history to a newly created account with the same name.
user_traffic_plan() {
  local config=$1 op=$2 tag=$3 name=$4 quota=$5 day=$6 clock=$7 now
  now=$(traffic_now)
  jq -ce --slurpfile cfg "$config" --arg now "$now" --arg op "$op" --arg tag "$tag" --arg name "$name" \
    --arg fromTag "${UT_FROM_TAG-}" --arg toTag "${UT_TO_TAG-}" --arg fromUser "${UT_FROM_USER-}" --arg toUser "${UT_TO_USER-}" \
    --argjson quota "$quota" --argjson day "$day" --arg clock "$clock" '
    def pad: tostring | if length==1 then "0"+. else . end;
    def boundary($offset):
      (($now[:4]|tonumber)*12+($now[5:7]|tonumber)-1+$offset) as $n |
      ($n/12|floor) as $y | ($n%12) as $m |
      (if $y%400==0 or ($y%4==0 and $y%100!=0) then 29 else 28 end) as $feb |
      ($y|tostring)+"-"+($m+1|pad)+"-"+([.day, [31,$feb,31,30,31,30,31,31,30,31,30,31][$m]]|min|pad)+" "+.clock;
    def upcoming: boundary(0) as $b | if $b>$now then $b else boundary(1) end;
    def calendar_month: .day=1 | .clock="00:00:00" | .next=upcoming;
    def target: .tag==$tag and .name==$name;
    (.userTraffic // {enabled:false,accounts:[]}) |
    if $op=="enable" then .enabled=true elif $op=="disable" then .enabled=false else . end |
    [.accounts[] | if .tag==$fromTag then
      if $fromUser=="" then .tag=$toTag elif .name==$fromUser then .name=$toUser else . end
    else . end] as $old |
    [$cfg[0].inbounds[] | .tag as $t | .users[]? | (.username // .name) as $u |
      select(($u|type)=="string" and $u!="") | {tag:$t,name:$u}] as $users |
    ($users|group_by([.tag,.name])|map({key:([.[0].tag,.[0].name]|tojson),value:length})|from_entries) as $counts |
    ($old|INDEX([.tag,.name]|tojson)) as $index |
    .accounts=[$users[] |
      ($index[[.tag,.name]|tojson] // (. + {up:0,down:0,quota:0,day:1,clock:"00:00:00"})) |
      .duplicate=($counts[[.tag,.name]|tojson]>1) |
      .counter=((.tag|@base64)+":"+(.name|@base64)) |
      # Older releases kept the custom schedule after removing a quota.
      if .quota==0 and (.day!=1 or .clock!="00:00:00") then
        calendar_month
      else . end |
      if .next==null or .next<=$now then .up=0 | .down=0 | .start=(.next // $now) | .next=upcoming else . end |
      if target then
        if $op=="set" then (if .quota==0 then .start=$now else . end) | .quota=$quota | .day=$day | .clock=$clock | .next=upcoming
        elif $op=="reset" then .up=0 | .down=0 | .start=$now
        elif $op=="remove" then .quota=0 | calendar_month else . end
      else . end] |
    if (["set","remove","reset"]|index($op)) and ([.accounts[]|select(target and (.duplicate|not))]|length)!=1
      then error("账号不存在或同一入站内重名") else . end |
    .enabled as $enabled |
    .accounts |= map(.blocked=($enabled and (.duplicate|not) and .quota>0 and (.up+.down)*2>=.quota)) |
    .api=(if $enabled then {listen:"127.0.0.1:19847",stats:{enabled:true,sbctl_by_inbound:true,users:([.accounts[]|select(.duplicate|not)|.counter]|sort)}} else null end)
  ' "$TRAFFIC_FILE"
}

user_traffic_render() {
  jq -e --slurpfile db "$TRAFFIC_FILE" --slurpfile plan "$2" --arg newTag "${UT_TO_TAG-}" --arg oldTag "${UT_FROM_TAG-}" '
    def rules: [.accounts[]? | select(.blocked) |
      {inbound:[.tag],auth_user:[.name],action:"reject",method:"default",no_drop:true}];
    $db[0].userTraffic as $prev | $plan[0] as $next |
    if ($prev.enabled or $next.enabled) and .experimental.v2ray_api!=$prev.api then error("已有或已变更的 V2Ray API，拒绝覆盖") else . end |
    if $next.enabled then .experimental.v2ray_api=$next.api elif $prev.enabled then del(.experimental.v2ray_api) else . end |
    ($prev|rules | map(if .inbound==[$oldTag] and $newTag!="" then .inbound=[$newTag] else . end)) as $old |
    ($next|rules) as $new |
    reduce $old[] as $rule (.; (.route.rules // [] | index([$rule])) as $i |
      if $i==null then . else del(.route.rules[$i]) end) |
    if ($new|length)>0 then .route.rules=($new+(.route.rules // [])) else . end
  ' "$1"
}

user_traffic_commit() {
  local tmp rc=0
  tmp=$(traffic_state_candidate) || return 1
  jq -e --slurpfile plan "$1" '.userTraffic=$plan[0]' "$TRAFFIC_FILE" >"$tmp" && traffic_write_file "$tmp" || rc=1
  rm -f "$tmp"; return "$rc"
}

user_traffic_locked() {
  local input=$1 meta=$2 listeners=$3 op=$4 plan=$5 rendered=$6
  shift 6
  user_traffic_flush_pending || return 1
  if user_traffic_enabled && service_is_active; then
    if [[ $op == disable ]]; then
      if ! user_traffic_sample; then
        [[ ! -e ${TRAFFIC_FILE}.pending ]] || return 1
        warn "关闭统计前未能保存最后一次采样。"
      fi
    else
      user_traffic_sample || return 1
    fi
  fi
  user_traffic_plan "$input" "$op" "$@" >"$plan" || return 1
  user_traffic_render "$input" "$plan" >"$rendered" || return 1
  if [[ $op != config ]] && jq -e --slurpfile new "$rendered" '.==$new[0]' "$CONFIG_FILE" >/dev/null; then
    if [[ $op == collect ]] && jq -e --slurpfile new "$plan" '.userTraffic==$new[0]' "$TRAFFIC_FILE" >/dev/null; then
      return 0
    fi
    user_traffic_commit "$plan"
  else
    apply_config_transaction "$rendered" "$meta" "$listeners" "$plan"
  fi
}

user_traffic_transaction() {
  local plan rendered rc=0
  plan=$(temp_file) || return 1
  rendered=$(temp_file) || { rm -f "$plan"; return 1; }
  if traffic_lock_acquire; then
    user_traffic_locked "$1" "$2" "$3" "$4" "$plan" "$rendered" "${5-}" "${6-}" "${7:-0}" "${8:-1}" "${9:-00:00:00}" || rc=1
    traffic_lock_release
  else rc=1; fi
  rm -f "$plan" "$rendered"; return "$rc"
}

user_traffic_show() {
  if user_traffic_enabled; then info "用户统计已开启。"; else info "用户统计未开启，历史记录仅供参考。"; fi
  [[ -s $TRAFFIC_FILE ]] || return 0
  jq -r '
    def size: if .<1024 then "\(.) B" elif .<1048576 then "\(./1024*100|round/100) KiB"
      elif .<1073741824 then "\(./1048576*100|round/100) MiB" else "\(./1073741824*100|round/100) GiB" end;
    .userTraffic | "上次采集  "+(.lastSample // "暂无"),
    "入站\t用户\t上传\t下载\t计费用量\t额度\t下次重置\t状态",
    (.accounts[]? | [.tag,.name,(.up|size),(.down|size),((.up+.down)*2|size),
      (if .quota==0 then "不限" else .quota|size end),.next,
      (if .duplicate then "重名暂停" elif .blocked then "已限制" else "正常" end)]|@tsv)
  ' "$TRAFFIC_FILE"
}

user_traffic_command() {
  local op=${1:-show} tag=${2-} name=${3-} quota=0 day=1 clock=00:00:00
  require_root traffic
  case $op in
    show) user_traffic_show; return;;
    enable)
      refresh_binary_path
      stats_core_supported "$SING_BOX_BIN" || { warn "请先运行 sbctl install stats 安装统计版核心。"; return 1; }
      ensure_config; traffic_init_file || return 1
      if ! user_traffic_enabled && jq -e '.experimental.v2ray_api!=null' "$CONFIG_FILE" >/dev/null; then
        warn "已有 V2Ray API，拒绝覆盖。"; return 1
      fi
      ;;
    disable|collect|remove|set|reset)
      user_traffic_enabled || { warn "请先启用用户统计。"; return 1; }
      if [[ $op == set ]]; then
        [[ ${4-} =~ ^[0-9]{1,7}([.][0-9]+)?$ ]] || { warn "请输入有效的 GiB 额度。"; return 1; }
        quota=$(traffic_limit_quota_bytes "${4-}") || { warn "额度必须为正数。"; return 1; }
        day=${5-}; clock=${6:-00:00}:00
        [[ $day =~ ^[0-9]{1,2}$ ]] && traffic_limit_first_cycle_end "$(traffic_now)" "$day" "$clock" >/dev/null ||
          { warn "请指定 1–31 的重置日及 HH:MM 时间。"; return 1; }
        day=$((10#$day))
      elif [[ $op == reset && ${4-} != --yes ]]; then warn "清零需传入 --yes。"; return 1; fi;;
    *) warn "未知用户流量命令。"; return 1;;
  esac
  local previously_enabled=0
  user_traffic_enabled && previously_enabled=1
  user_traffic_transaction "$CONFIG_FILE" "" 0 "$op" "$tag" "$name" "$quota" "$day" "$clock" || return 1
  if [[ $op == enable ]] && ! traffic_timer_install; then
    if ((previously_enabled == 0)); then
      user_traffic_transaction "$CONFIG_FILE" "" 0 disable || warn "无法撤销用户统计，请检查服务。"
      traffic_timer_remove || true
    fi
    warn "用户采集任务安装失败。"; return 1
  fi
  if [[ $op == disable ]]; then traffic_timer_remove || return 1; fi
  if [[ $op == enable ]]; then traffic_migrate_legacy || return 1; fi
  if [[ $op != collect && ${traffic_interactive:-0} != 1 ]]; then user_traffic_show; fi
}

# Both screens use the same snapshot in configuration order. Keep labels in
# JSON for selection so clipping or escaping never changes the target account.
traffic_user_rows() {
  local state=/dev/null
  [[ ! -s $TRAFFIC_FILE ]] || state=$TRAFFIC_FILE
  jq -r --arg filter "${1-}" --slurpfile db "$state" '
    ($db[0].userTraffic // {}) as $s |
    ($s.accounts // [] | INDEX([.tag,.name]|tojson)) as $accounts |
    .inbounds[]? | select($filter=="" or .tag==$filter) | .tag as $tag |
    ([.users[]? | (.username // .name) | select(type=="string" and length>0)]) as $names |
    (if ($names|length)==0 then null else $names[] end) as $name |
    ($accounts[[$tag,$name]|tojson] // {}) as $a |
    [$tag, (if $name==null then "-" else ($name|@base64) end), (if $name==null then "-" else $name end),
     ((($a.up // 0)+($a.down // 0))*2), ($a.quota // 0), ($a.duplicate // false),
     ($a.day // 1), ($a.clock // "00:00:00"), ($a.start // "-"), ($a.next // "-"),
     ($s.enabled==true and $a.name!=null)] | @tsv
  ' "$CONFIG_FILE" | awk -F '\t' '
    BEGIN { split("B KB MB GB TB PB",units," ") }
    function size(n, i) {
      for(i=1; n>=1024 && i<6; i++) n/=1024
      return sprintf(i==1 ? "%d %s" : "%.2f %s",n,units[i])
    }
    {printf "%s\t%s\t%s\n",$0,size($4),size($5)}'
}

traffic_user_overview() {
  local tag key label used quota conflict day clock start end ready amount limit
  local solid empty current="" status color bar pct fill width rows
  ui_section "流量限制"
  [[ -r $CONFIG_FILE ]] || { info "用户流量统计尚未配置。"; return 0; }
  rows=$(traffic_user_rows) || return 1
  [[ -n $rows ]] || { info "没有可显示的入站。"; return 0; }
  while IFS=$'\t' read -r tag key label used quota conflict day clock start end ready amount limit; do
    if [[ $tag != "$current" ]]; then
      printf '\n  %s▸ %s%s\n' "$C_BOLD$C_CYAN" "$tag" "$C_RESET"
      printf '  %s用户名称        已用流量 / 月度额度    状态      占用%s\n' "$C_DIM" "$C_RESET"
      current=$tag
    fi
    if [[ $key == - ]]; then
      printf '  %s○ 此入站没有可统计的认证账号%s\n' "$C_DIM" "$C_RESET"; continue
    fi
    status=正常; color=$C_GREEN; bar=""
    if [[ $conflict == true ]]; then
      status=冲突; color=$C_YELLOW; amount=统计冲突
    elif [[ $ready != true ]]; then amount=未统计
    elif ((quota>0)); then
      if ((used>=quota)); then status=超额; color=$C_RED; pct=100
      else pct=$((used*100/quota)); fi
      fill=$((pct/10))
      printf -v solid '%*s' "$fill" ''
      printf -v empty '%*s' "$((10-fill))" ''
      bar="${solid// /█}${empty// /░} ${pct}%"
    fi
    if ((quota==0)); then limit=∞; bar="${C_DIM}不限额度${C_RESET}"; fi
    printf '  '; print_table_cell_clipped "$label" 12
    display_width width "$amount"
    printf '  %*s%s / ' "$((width<10 ? 10-width : 0))" '' "$amount"
    if [[ $limit == ∞ ]]; then printf "∞         "; else print_table_cell "$limit" 10; fi
    printf '  %s● %s%s    %s\n' "$color" "$status" "$C_RESET" "$bar"
  done <<<"$rows"
}

traffic_user_pause() {
  [[ -t 0 ]] || return 0
  read -r -p "  按回车键继续..." _ || true
}

traffic_user_confirm() {
  local answer
  [[ -t 0 ]] || return 1
  printf '\n' >&2
  read -r -p "  $1 [Y/N]: " answer || { cancel_input; return 1; }
  [[ $answer =~ ^[Yy]$ ]]
}

traffic_user_width() {
  local width=${COLUMNS:-}
  if [[ ! $width =~ ^[1-9][0-9]{0,3}$ ]]; then
    width=72
    if [[ -t 1 ]]; then width=$(tput cols 2>/dev/null || echo 72); fi
  fi
  ((width>=64)) || width=64
  ((width<=78)) || width=78
  printf '%s' "$width"
}

traffic_user_rule() {
  local width line
  width=$(traffic_user_width)
  printf -v line '%*s' "$((width-2))" ''
  printf '  %s%s%s\n' "$C_DIM" "${line// /─}" "$C_RESET"
}

traffic_user_options() {
  local group=$1 option index=1
  shift
  printf '\n  %s%s%s\n' "$C_DIM" "$group" "$C_RESET"
  for option in "$@"; do
    printf '    %s%s)%s %s\n' "$C_BOLD$C_CYAN" "$index" "$C_RESET" "$option"
    ((index+=1))
  done
  printf '\n'
  traffic_user_rule
  printf '    %s0)%s 返回\n' "$C_DIM$C_BOLD" "$C_RESET"
}

traffic_user_page() {
  clear_screen
  printf '\n  %s首页 › 流量限制%s%s\n' "$C_DIM" "${1:+ › $1}" "$C_RESET"
  traffic_user_rule
}

traffic_limit_menu() {
  local choice last refresh_failed=0 traffic_interactive=1
  while true; do
    traffic_user_page
    if ((refresh_failed)); then warn "流量刷新未完成，请查看当前记录或重试。"; fi
    if [[ -r $TRAFFIC_FILE ]]; then
      last=$(jq -r '.userTraffic.lastSample // empty' "$TRAFFIC_FILE") || last=""
      [[ -z $last ]] || ui_field "上次用户流量采集" "$last"
    fi
    traffic_user_overview || true
    if ! user_traffic_enabled; then
      if stats_core_supported "$SING_BOX_BIN"; then
        info "选择「刷新流量」初始化用户统计，可能重启 sing-box。"
      else info "用户统计需要统计版核心，请先运行 sbctl install stats。"; fi
    fi
    traffic_user_options "配额管理" "刷新流量" "管理用户额度"
    read -r -p "  请选择: " choice || { cancel_input; return 0; }
    refresh_failed=0
    case $choice in
      1)
        info "正在刷新流量…"
        if ! user_traffic_enabled && stats_core_supported "$SING_BOX_BIN"; then
          ( user_traffic_command enable ) || refresh_failed=1
        fi
        ( traffic_collect ) || refresh_failed=1;;
      2) traffic_user_menu;;
      0) return 0;;
      *) warn "无效选项。"; traffic_user_pause;;
    esac
  done
}

traffic_user_edit() {
  local choice=$1 tag=$2 label=$3 gb day clock now traffic_interactive=1
  if [[ $4 == true ]]; then warn "同一入站内账号名称重复，请先重命名其中一个账号。"; return 0; fi
  case $choice in
    1)
      while true; do
        read -r -p "  每月流量额度（GB）: " gb || { cancel_input; return 0; }
        if [[ $gb =~ ^[0-9]{1,7}([.][0-9]+)?$ ]] && traffic_limit_quota_bytes "$gb" >/dev/null; then break; fi
        warn "请输入大于 0 的数字。"
      done
      now=$(traffic_now)
      if (($5>0)); then day=$6; clock=${7:0:5}
      else day=$((10#${now:8:2})); clock=${now:11:5}; fi
      prompt_value day '  每月重置日期（1-31）' "$day" || return 0
      [[ $day =~ ^[0-9]{1,2}$ ]] && ((10#$day>=1 && 10#$day<=31)) || { warn "重置日期无效。"; return 1; }
      prompt_value clock '  每月重置时间（HH:MM，服务器本地时间）' "$clock" || return 0
      traffic_validate_timestamp "2026-01-01 ${clock}:00" || { warn "重置时间无效。"; return 1; }
      user_traffic_command set "$tag" "$label" "$gb" "$day" "$clock" || return 1
      info "已设置 ${tag} / ${label} 的用户额度，已用流量保留。";;
    2)
      traffic_user_confirm "清零 ${tag} / ${label} 的用户流量和当前额度周期？" || return 0
      user_traffic_command reset "$tag" "$label" --yes || return 1
      info "已清零 ${tag} / ${label} 的用户流量。";;
    3)
      (($5>0)) || { warn "该用户没有流量额度。"; return 0; }
      traffic_user_confirm "取消 ${tag} / ${label} 的用户额度？" || return 0
      user_traffic_command remove "$tag" "$label" || return 1
      info "已取消 ${tag} / ${label} 的用户额度。";;
  esac
}

traffic_user_menu() {
  local tag choice rows row key label used quota conflict day clock start end ready amount limit status selected i rule
  local -a labels=() entries=()
  select_inbound tag '^(anytls|hysteria2|socks|http|mixed)$' || return 0
  if ! jq -e --arg tag "$tag" 'any(.inbounds[] | select(.tag==$tag) | .users[]?; (.username // .name // "")!="")' "$CONFIG_FILE" >/dev/null; then
    warn "该入站没有可统计的认证用户。"; traffic_user_pause; return 0
  fi
  if ! user_traffic_enabled; then
    info "用户流量统计尚未就绪，请选择「刷新流量」初始化。"; traffic_user_pause; return 0
  fi
  while true; do
    rows=$(traffic_user_rows "$tag") || return 1
    labels=(); entries=()
    traffic_user_page "$tag"
    printf -v rule '%*s' "$(traffic_user_width)" ''
    while IFS= read -r row; do
      IFS=$'\t' read -r _ key label used quota conflict day clock start end ready amount limit <<<"$row"
      [[ -n $key && $key != - ]] || continue
      labels+=("$label"); entries+=("$row")
      printf '用户：%s\n' "$label"
      if [[ $conflict == true ]]; then
        printf '流量：统计冲突\n状态：身份冲突\n\n'
      elif ((quota>0)); then
        status=正常; if ((used>=quota)); then status=超额; fi
        printf '流量：%s / %s\n重置：每月 %s 日 %s\n' "$amount" "$limit" "$day" "${clock:0:5}"
        if traffic_validate_timestamp "$start" && traffic_validate_timestamp "$end"; then
          printf '周期：%s月%s日 %s ～ %s月%s日 %s\n' "$((10#${start:5:2}))" "$((10#${start:8:2}))" "${start:11:5}" "$((10#${end:5:2}))" "$((10#${end:8:2}))" "${end:11:5}"
        fi
        printf '状态：%s\n' "$status"
      else
        printf '流量：%s / ∞\n重置：每月 1 日 00:00\n状态：正常\n' "$amount"
      fi
      printf '%s%s%s\n' "$C_DIM" "${rule// /─}" "$C_RESET"
    done <<<"$rows"
    if ((${#labels[@]}==0)); then warn "该入站没有可统计的认证用户。"; traffic_user_pause; return 0; fi
    traffic_user_options "用户额度操作" "设置/修改额度" "重置用户流量" "取消用户额度"
    read -r -p "  请选择: " choice || { cancel_input; return 0; }
    case $choice in 0) return 0;; 1|2|3) ;; *) warn "无效选项。"; traffic_user_pause; continue;; esac
    selected=1
    if ((${#labels[@]}>1)); then
      printf '\n选择用户\n'
      for i in "${!labels[@]}"; do printf '  %s) %s\n' "$((i+1))" "${labels[$i]}"; done
      while true; do
        read -r -p "  输入用户序号: " selected || { cancel_input; return 0; }
        if [[ $selected =~ ^[0-9]{1,6}$ ]] && ((10#$selected>=1 && 10#$selected<=${#labels[@]})); then break; fi
        warn "无效的用户序号。"
      done
    fi
    IFS=$'\t' read -r _ key _ _ quota conflict day clock _ <<<"${entries[$((10#$selected-1))]}"
    label=$(jq -nr --arg key "$key" '$key|@base64d') || return 1
    run_menu_action traffic_user_edit "$choice" "$tag" "$label" "$conflict" "$quota" "$day" "$clock"
    traffic_user_pause
  done
}
