# Share output aligned with xrayctl's interaction style.

share_separator() {
  printf '%s\n' '------------------------------------------------------------------------'
}

print_share_entry() {
  local label=$1 field=$2 value=$3
  share_separator
  printf '用户: %s\n%s: %s\n' "$label" "$field" "$value"
}

print_share() {
  # Does NOT call ensure_config — caller validates config once at entry.
  [[ -f $CONFIG_FILE ]] || { warn "配置不存在。"; return 1; }
  local tag=${1-} filter=${2-} type host uri_host port name link json share_port=""
  [[ -n $tag ]] || select_inbound tag || return 0
  inbound_exists "$tag" || die "找不到入站：$tag"
  type=$(jq -r --arg tag "$tag" '.inbounds[]|select(.tag==$tag)|.type' "$CONFIG_FILE")
  protocol_capability "$type" share || { warn "该入站协议不提供 sbctl 分享信息：${type}"; return 0; }
  host=$(public_host_for_tag "$tag") || return 1
  uri_host=$(uri_host "$host")
  port=$(jq -r --arg tag "$tag" '.inbounds[]|select(.tag==$tag)|.listen_port' "$CONFIG_FILE")
  heading "${tag} 分享信息"

  case $type in
    hysteria2)
      jq -e --arg tag "$tag" '.inbounds[]|select(.tag==$tag)|.tls.enabled==true' "$CONFIG_FILE" >/dev/null || { warn "Hysteria2 必须启用 TLS。"; return 0; }
      share_port=$(hy2_hop_client_port_spec "$tag" "$port")
      ;;
    anytls)
      local tls_enabled
      tls_enabled=$(jq -r --arg tag "$tag" '.inbounds[]|select(.tag==$tag)|.tls.enabled // false' "$CONFIG_FILE")
      [[ $tls_enabled == true ]] || { warn "AnyTLS 入站未启用 TLS，无法生成分享信息。"; return 0; }
      if jq -e --arg tag "$tag" '.inbounds[]|select(.tag==$tag)|.tls.reality.enabled==true' "$CONFIG_FILE" >/dev/null; then
        while IFS= read -r name; do
          [[ -z $filter || $name == "$filter" ]] || continue
          json=$(client_json_for_anytls "$tag" "$name") || return 1
          print_share_entry "$name" "客户端 outbound JSON" "$json"
        done < <(jq -r --arg tag "$tag" '.inbounds[]|select(.tag==$tag)|.users[].name' "$CONFIG_FILE")
        share_separator
        return 0
      fi
      ;;
  esac

  # Only the host and port are shared across users. Encode credentials directly
  # from JSON, without launching jq for each component of every link.
  jq -j --arg tag "$tag" --arg filter "$filter" --arg endpoint "$uri_host:${share_port:-$port}" '
    .inbounds[] | select(.tag==$tag) |
    (if .type=="socks" then "socks5" else .type end) as $scheme |
    if ($scheme=="socks5" or $scheme=="http") and ((.users // [])|length)==0 then
      "无认证","\u0000","\($scheme)://\($endpoint)#\($tag|@uri)","\u0000"
    else
      .users[]? as $user |
      (if $scheme=="anytls" or $scheme=="hysteria2" then $user.name else $user.username end) as $name |
      select($filter=="" or $name==$filter) |
      ($user.password|@uri) as $pass |
      (if $scheme=="hysteria2" then
         "hysteria2://\($pass)@\($endpoint)?sni=\(.tls.server_name|@uri)" +
         (if (.obfs.type // "")=="" then "" else
          "&obfs=\(.obfs.type|@uri)&obfs-password=\((.obfs.password // "")|@uri)" end)
       elif $scheme=="anytls" then
         "anytls://\($pass)@\($endpoint)/?sni=\((.tls.server_name // "")|@uri)"
       else "\($scheme)://\($name|@uri):\($pass)@\($endpoint)" end) as $uri |
      # Subscriptions parse one link per line. Escape the display label only.
      ([$name] | @tsv | gsub("\\x00"; "")),"\u0000",($uri + "#" + (($tag+"-"+$name)|@uri)),"\u0000"
    end
  ' "$CONFIG_FILE" | while IFS= read -r -d '' name && IFS= read -r -d '' link; do
    print_share_entry "$name" "链接" "$link"
  done || return 1
  share_separator
}

print_all_share() {
  ensure_config
  local tag failed=0
  if ! jq -e '.inbounds|length>0' "$CONFIG_FILE" >/dev/null; then info "还没有入站。"; return 0; fi
  while IFS= read -r tag; do
    print_share "$tag" "" || failed=1
  done < <(jq -r '.inbounds[].tag' "$CONFIG_FILE")
  return "$failed"
}

print_subscription() {
  ensure_config
  local selected=${1-} tag line output links=''
  if [[ -n $selected ]] && ! jq -e --arg tag "$selected" '.inbounds[] | select(.tag==$tag)' "$CONFIG_FILE" >/dev/null; then
    warn "找不到可订阅的入站：$selected"
    return 1
  fi
  while IFS= read -r tag; do
    output=$(print_share "$tag") || return 1
    while IFS= read -r line; do
      [[ $line == '链接: '* ]] || continue
      links+="${line#链接: }"$'\n'
    done <<<"$output"
  done < <(jq -r --arg selected "$selected" '.inbounds[] | select($selected=="" or .tag==$selected) | .tag' "$CONFIG_FILE")
  [[ -n $links ]] || { warn "没有可生成订阅的链接。"; return 1; }
  printf '%s' "$links" | base64 | tr -d '\n'
  printf '\n'
}
