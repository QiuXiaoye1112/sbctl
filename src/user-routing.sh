# shellcheck shell=bash

# shellcheck disable=SC2016
readonly SBCTL_USER_LABELS_JQ='
  def unique_labels($inbound):
    .inbounds[]? | select(.tag==$inbound) |
    (if .type=="anytls" or .type=="hysteria2" then "name"
     elif .type=="socks" or .type=="http" or .type=="mixed" then "username"
     else empty end) as $field |
    [.users[]? | .[$field] | strings | select(length>0)] as $users |
    (reduce $users[] as $u ({}; .[$u]+=1)) as $counts |
    $users[] | select($counts[.]==1);
'

_outbound_user_labels() {
  jq -j --arg inbound "$1" "$SBCTL_USER_LABELS_JQ"'unique_labels($inbound) | .,"\u0000"' "$CONFIG_FILE"
}

_require_outbound_user() {
  local inbound=$1 user=$2 label
  [[ -n $inbound && -n $user ]] || { warn "请提供入站标签和用户名称。"; return 1; }
  inbound_exists "$inbound" || { warn "找不到入站：$inbound"; return 1; }
  while IFS= read -r -d '' label; do
    [[ $label != "$user" ]] || return 0
  done < <(_outbound_user_labels "$inbound")
  warn "入站 ${inbound} 中没有可唯一识别的认证用户：${user}。"
  return 1
}

_outbound_user_rules_safe() {
  local config=$1 inbound=$2 user=$3
  # Keep terminal custom rules from shadowing user routes or being bypassed.
  jq -e --arg inbound "$inbound" --arg user "$user" "$(_sbctl_scoped_rule_filter)"'
    def includes($value):
      (. == null or . == [] or . == $value) or
      (type=="array" and index($value)!=null);
    def managed_public:
      sbctl_scoped_domain($inbound; "") or (.inbound==[$inbound] and sbctl_canonical_default_rule);
    def managed_user:
      .inbound==[$inbound] and (sbctl_user_domain_rule or sbctl_user_default_rule);
    def protected:
      .action=="reject" or .action=="hijack-dns";
    def applicable:
      .type=="logical" or .invert==true or
      ((.inbound | includes($inbound)) and (.auth_user | includes($user)));
    [.route.rules[]? | select(sbctl_pair_helper|not)] as $rules |
    ([$rules | to_entries[] |
      select(.value | managed_public or (managed_user and .auth_user==[$user])) | .key][0] //
      ($rules | length)) as $boundary |
    all($rules | to_entries[];
      .key as $index | .value |
      managed_public or managed_user or (applicable | not) or
      .action=="sniff" or .action=="resolve" or .action=="route-options" or
      (protected and $index < $boundary)) and
    ([$rules[] | select(managed_public) | sbctl_canonical_default_rule] | . == sort)
  ' "$config" >/dev/null || {
    warn "入站 ${inbound} 的自定义路由或公共规则顺序可能影响用户分流，请先检查路由配置。"
    return 1
  }
}

_outbound_user_default_display() {
  local inbound=$1 user=$2 default
  default=$(jq -r --arg inbound "$inbound" --arg user "$user" "$(_sbctl_scoped_rule_filter)"'
    first(.route.rules[]? | select(.inbound==[$inbound] and .auth_user==[$user] and sbctl_user_default_rule) | .outbound) // empty
  ' "$CONFIG_FILE") || return 1
  if [[ -n $default ]]; then
    _outbound_display_name "$default"
  else
    default=$(current_outbound_for_inbound "$inbound") || return 1
    printf '跟随入站（%s）' "$(_outbound_display_name "$default")"
  fi
}

# Render all users in one pass without creating metadata for imported configs.
_inbound_routing_overview() {
  local meta=/dev/null
  [[ ! -f $META_FILE ]] || meta=$META_FILE
  jq -r --arg inbound "$1" --slurpfile meta "$meta" "$(_sbctl_scoped_rule_filter)$SBCTL_DISPLAY_JQ$SBCTL_USER_LABELS_JQ"'
    display_index as $names |
    def display: $names[.] // .;
    ((inbound_defaults[$inbound] | select(.!="")) // fallback | display) as $base |
    (reduce ($meta[0].domainTemplates.bindings[]? | select(.inbound==$inbound)) as $b
      ({}; .[$b.user // ""] += [$b.template+" → "+($b.outbound|display)])) as $bindings |
    def templates($key; $indent):
      ($bindings[$key] // ["无"]) | map($indent+.) | join("\n");
    (reduce (.route.rules[]? | select(.inbound==[$inbound])) as $r ({};
      if ($r | sbctl_managed_domain_rule) then .[""].count+=1
      elif ($r | sbctl_user_domain_rule) then .[$r.auth_user[0]].count+=1
      elif ($r | sbctl_user_default_rule) then .[$r.auth_user[0]].out //= $r.outbound
      else . end)) as $routes |
    "默认出站：\($base)\n分流规则：\($routes[""].count // 0) 条\n模板：",
    templates(""; "  "),
    "\n用户：",
    ([unique_labels($inbound) as $u |
      ($routes[$u].out as $out | if $out then $out|display else "跟随入站（\($base)）" end) as $default |
      "  \($u)\n  默认出站：\($default)\n  分流规则：\($routes[$u].count // 0) 条\n  模板：\n" +
      templates($u; "    ")] | if length==0 then "  无" else join("\n\n") end)
  ' "$CONFIG_FILE"
}

outbound_user_list() {
  local inbound=${1-} rows
  ensure_dependencies outbound-user-list; ensure_config
  [[ -n $inbound ]] && inbound_exists "$inbound" || { warn "请提供有效的入站标签。"; return 1; }
  heading "${inbound} 用户出站"
  rows=$(jq -r --arg inbound "$inbound" "$(_sbctl_scoped_rule_filter)$SBCTL_DISPLAY_JQ$SBCTL_USER_LABELS_JQ"'
    display_index as $names |
    ((inbound_defaults[$inbound] | select(.!="")) // fallback) as $base |
    (reduce (.route.rules[]? | select(.inbound==[$inbound] and sbctl_user_default_rule)) as $r
      ({}; $r.auth_user[0] as $user | .[$user] //= $r.outbound)) as $routes |
    unique_labels($inbound) as $user | $routes[$user] as $out |
    (if $out then ($names[$out] // $out) else "跟随入站（\($names[$base] // $base)）" end) as $display |
    "  \($user) · 默认出站：\($display)"
  ' "$CONFIG_FILE") || return 1
  if [[ -n $rows ]]; then printf '%s\n' "$rows"; else info "该入站没有可识别的认证用户。"; fi
}

_outbound_user_apply() {
  local candidate=$1 message=$2 rc=0
  if ! jq -e --slurpfile new "$candidate" '. == $new[0]' "$CONFIG_FILE" >/dev/null; then
    apply_candidate "$candidate" >/dev/null || rc=$?
  fi
  rm -f "$candidate"
  ((rc == 0)) || return "$rc"
  info "$message"
}

outbound_user_default() {
  local inbound=${1-} user=${2-} outbound=${3-} tmp
  ensure_dependencies outbound-user; require_supported_core; ensure_config
  _require_outbound_user "$inbound" "$user" || return 1
  if [[ -n $outbound ]]; then
    outbound_exists "$outbound" || { warn "找不到出站：$outbound"; return 1; }
    _outbound_user_rules_safe "$CONFIG_FILE" "$inbound" "$user" || return 1
  fi
  tmp=$(temp_file)
  jq --arg inbound "$inbound" --arg user "$user" --arg outbound "$outbound" "$(_sbctl_domain_rule_insert_filter)"'
    def user_default:
      .inbound==[$inbound] and .auth_user==[$user] and sbctl_user_default_rule;
    (.route.rules // []) as $rules |
    if any($rules[]; user_default) or $outbound!="" then
      [$rules[] | select(user_default | not)] as $base |
      .route.rules=(
        if $outbound=="" then $base
        elif ([$rules[] | select(user_default) | .outbound]==[$outbound]) then $rules
        else
          ([$base | to_entries[] | select(.value | sbctl_inbound_default_rule($inbound)) |
            .key][0] // null) as $index |
          sbctl_insert_rule($base; $index;
            sbctl_rule_identity($inbound; $user) + {action:"route",outbound:$outbound})
        end)
    else . end
  ' "$CONFIG_FILE" >"$tmp" || { rm -f "$tmp"; return 1; }
  if [[ -n $outbound ]]; then
    _outbound_user_apply "$tmp" "${inbound} / ${user} 的默认出站已设置为 ${outbound}。"
  else
    _outbound_user_apply "$tmp" "${inbound} / ${user} 的默认出站已恢复跟随入站。"
  fi
}

_outbound_user_domain_rows() {
  local inbound=$1 user=$2 scope=${3-} owned='[]'
  if [[ -f $META_FILE ]]; then
    owned=$(jq -c --arg inbound "$inbound" --arg user "$user" "$(_sbctl_scoped_rule_filter)"'
      [.domainTemplates.managed[]? | select(sbctl_template_scope($inbound; $user)) | .match+":"+.domain]
    ' "$META_FILE") || return 1
  fi
  jq -r --arg inbound "$inbound" --arg user "$user" --arg scope "$scope" --argjson owned "$owned" "$(_sbctl_scoped_rule_filter)$SBCTL_DISPLAY_JQ"'
    (if $scope=="display" or $scope=="direct" then display_index else {} end) as $names |
    (reduce $owned[] as $key ({}; .[$key]=true)) as $templates |
    .route.rules[]? | select(sbctl_scoped_domain($inbound; $user)) |
    (sbctl_rule_key as $key | $templates[$key]==true) as $from_template |
    select($scope!="direct" or ($from_template | not)) |
    (if has("domain_suffix") then ["suffix",.domain_suffix[0]] else ["exact",.domain[0]] end) +
    [($names[.outbound] // .outbound), (if $from_template then "模板" else "独立规则" end)] | @tsv
  ' "$CONFIG_FILE"
}

outbound_user_domain_list() {
  local inbound=${1-} user=${2-} rows match domain outbound source kind
  ensure_dependencies outbound-user-rule-list; ensure_config
  _require_outbound_user "$inbound" "$user" || return 1
  rows=$(_outbound_user_domain_rows "$inbound" "$user" display) || return 1
  [[ -n $rows ]] || { info "该用户暂无专属域名规则。"; return 0; }
  while IFS=$'\t' read -r match domain outbound source; do
    if [[ $match == suffix ]]; then kind="域名及子域名"; else kind="精确域名"; fi
    printf '  %s %s → %s（%s）\n' "$kind" "$domain" "$outbound" "$source"
  done <<<"$rows"
}

outbound_user_domain_change() {
  local operation=$1 inbound=${2-} user=${3-} match=${4-} raw=${5-} outbound=${6-}
  local normalized domains rows existing_match domain source tmp metadata_candidate rebuilt
  ensure_dependencies outbound-user-rule; require_supported_core; ensure_config
  _require_outbound_user "$inbound" "$user" || return 1
  [[ $match == exact || $match == suffix ]] || { warn "匹配方式只能是 suffix 或 exact。"; return 1; }
  normalized=$(_normalize_domain_list "$raw") || return 1
  domains=$(jq -Rsc 'split("\n") | map(select(length>0)) | unique' <<<"$normalized") || return 1
  if [[ $operation == add ]]; then
    outbound_exists "$outbound" || { warn "找不到出站：$outbound"; return 1; }
    _outbound_user_rules_safe "$CONFIG_FILE" "$inbound" "$user" || return 1
  else
    rows=$(_outbound_user_domain_rows "$inbound" "$user") || return 1
    while IFS=$'\t' read -r existing_match domain _ source; do
      if [[ $existing_match == "$match" && $source == 模板 ]] &&
        jq -e --arg domain "$domain" 'index($domain)!=null' <<<"$domains" >/dev/null; then
        warn "域名 ${domain} 由模板管理，请在域名模板库修改，或移除用户模板。"
        return 1
      fi
    done <<<"$rows"
  fi

  tmp=$(temp_file)
  jq --arg inbound "$inbound" --arg user "$user" --arg match "$match" --arg outbound "$outbound" \
    --arg operation "$operation" --argjson domains "$domains" "$(_sbctl_domain_rule_insert_filter)"'
    def matches_domain($domain):
      sbctl_scoped_domain($inbound; $user) and sbctl_rule_key==($match+":"+$domain);
    (.route.rules // []) as $rules |
    (if $operation=="add" then
      reduce $domains[] as $domain ($rules;
        if any(.[]; matches_domain($domain)) then .
        else sbctl_insert_domain(.; $inbound; $user; $match; $domain; $outbound) end)
    else
      [$rules[] | select(. as $rule | any($domains[]; . as $domain |
        $rule | matches_domain($domain)) | not)]
    end) as $next |
    if $next==$rules then . else .route.rules=$next end
  ' "$CONFIG_FILE" >"$tmp" || { rm -f "$tmp"; return 1; }
  if [[ $operation == delete && -n $(list_inbound_template_bindings "$inbound" "$user") ]] &&
    ! jq -e --slurpfile new "$tmp" '. == $new[0]' "$CONFIG_FILE" >/dev/null; then
    metadata_candidate=$(temp_file)
    if ! cp "$META_FILE" "$metadata_candidate" ||
      ! _rebuild_inbound_template_config rebuilt "$tmp" "$inbound" "$metadata_candidate" "$user"; then
      rm -f "$tmp" "$metadata_candidate"
      return 1
    fi
    rm -f "$tmp"
    _commit_template_change "$rebuilt" "$metadata_candidate" "${inbound} / ${user} 的域名规则已删除。"
    return
  fi
  _outbound_user_apply "$tmp" "${inbound} / ${user} 的域名规则已处理。"
}

# Apply the candidate with the same identity change in template metadata.
_apply_user_template_identity_change() {
  local config_candidate=$1 inbound=$2 old=$3 new=$4 metadata_candidate rc=0
  if [[ ! -f $META_FILE ]] || ! jq -e --arg inbound "$inbound" --arg user "$old" "$(_sbctl_scoped_rule_filter)"'
    any(.domainTemplates.bindings[]?, .domainTemplates.managed[]?; sbctl_template_scope($inbound; $user))
  ' "$META_FILE" >/dev/null; then
    apply_candidate "$config_candidate"
    return
  fi
  metadata_candidate=$(temp_file)
  jq --arg inbound "$inbound" --arg user "$old" --arg new "$new" "$(_sbctl_scoped_rule_filter)"'
    def change_user:
      map(if sbctl_template_scope($inbound; $user) then
        if $new=="" then empty else .user=$new end
      else . end);
    .domainTemplates.bindings |= change_user |
    .domainTemplates.managed |= change_user
  ' "$META_FILE" >"$metadata_candidate" || { rm -f "$metadata_candidate"; return 1; }
  apply_candidate_with_meta "$config_candidate" "$metadata_candidate" || rc=$?
  rm -f "$metadata_candidate"
  return "$rc"
}

outbound_user_restore() {
  local inbound=${1-} user=${2-} assume_yes=${3-} tmp rc=0
  ensure_dependencies outbound-user-restore; require_supported_core; ensure_config
  _require_outbound_user "$inbound" "$user" || return 1
  if [[ $assume_yes != --yes ]]; then
    [[ -t 0 ]] || { warn "非交互恢复继承需要添加 --yes。"; return 1; }
    confirm "清除 ${inbound} / ${user} 的独立出站、域名规则和模板，恢复继承？" N || return 0
  fi
  tmp=$(temp_file)
  jq --arg inbound "$inbound" --arg user "$user" "$(_sbctl_scoped_rule_filter)"'
    if .route.rules then
      .route.rules |= map(select((.inbound==[$inbound] and .auth_user==[$user] and
        (sbctl_user_default_rule or sbctl_user_domain_rule)) | not))
    else . end
  ' "$CONFIG_FILE" >"$tmp" || { rm -f "$tmp"; return 1; }
  _apply_user_template_identity_change "$tmp" "$inbound" "$user" "" >/dev/null || rc=$?
  rm -f "$tmp"
  ((rc == 0)) || return "$rc"
  info "${inbound} / ${user} 已恢复继承入站策略。"
}
