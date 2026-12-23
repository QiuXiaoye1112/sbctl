client_label_field() {
  case $1 in socks|http|mixed) printf username;; *) printf name;; esac
}

client_exists() {
  local tag=$1 name=$2 type field
  type=$(jq -r --arg tag "$tag" '.inbounds[]|select(.tag==$tag)|.type' "$CONFIG_FILE")
  field=$(client_label_field "$type")
  jq -e --arg tag "$tag" --arg name "$name" --arg field "$field" '.inbounds[]|select(.tag==$tag)|.users[]?|select(.[$field]==$name)' "$CONFIG_FILE" >/dev/null
}

add_client() {
  ensure_dependencies client-add; ensure_config
  local tag=${1-} type name password uuid flow user tmp
  [[ -n $tag ]] || select_inbound tag '^(anytls|hysteria2|socks|http|mixed)$' || return 0
  type=$(jq -r --arg tag "$tag" '.inbounds[]|select(.tag==$tag)|.type' "$CONFIG_FILE")
  while true; do
    prompt_value name "用户名称" "user-$(random_hex 2)" || return 1
    client_exists "$tag" "$name" && { warn "用户名称已存在。"; continue; }
    break
  done
  case $type in
    anytls|hysteria2)
      prompt_secret password "密码" "$(random_password)" || return 1
      user=$(jq -n --arg name "$name" --arg password "$password" '{name:$name,password:$password}') ;;
    socks|http|mixed)
      prompt_secret password "密码" "$(random_password)" || return 1
      user=$(jq -n --arg username "$name" --arg password "$password" '{username:$username,password:$password}') ;;
    *) warn "该协议不支持用户管理。"; return 0;;
  esac
  tmp=$(temp_file)
  jq --arg tag "$tag" --argjson user "$user" '(.inbounds[]|select(.tag==$tag)|.users) += [$user]' "$CONFIG_FILE" >"$tmp"
  if apply_candidate "$tmp"; then info "用户 ${name} 已添加。"; print_share "$tag" "$name" || true; else rm -f "$tmp"; return 1; fi
  rm -f "$tmp"
}

list_clients() {
  # Pure display — does NOT call ensure_config.
  [[ -f $CONFIG_FILE ]] || { info "配置不存在。"; return 1; }
  local tag=${1-} context=${2-} type field i=0 name cred
  [[ -n $tag ]] || select_inbound tag || return 0
  type=$(jq -r --arg tag "$tag" '.inbounds[]|select(.tag==$tag)|.type' "$CONFIG_FILE")
  if [[ $context == --menu ]]; then ui_section "用户列表"; else heading "${tag} 用户"; fi
  case $type in
    anytls|hysteria2|socks|http|mixed) field=$(client_label_field "$type") ;;
    *) info "还没有用户。"; return ;;
  esac
  while IFS=$'\t' read -r name cred; do
    if [[ $context == --menu ]] && ((i == 0)); then
      printf '  %s' "$C_DIM"
      print_table_cell "序号" 6
      print_table_cell "名称" 18
      printf '密码%s\n' "$C_RESET"
    fi
    ((i+=1))
    if [[ $context == --menu ]]; then
      printf '  '
      print_table_cell "$i" 6
      print_table_cell_clipped "$name" 16
      printf '  %s\n' "$cred"
    else
      printf ' %-2d) %-20s %s\n' "$i" "$name" "$cred"
    fi
  done < <(jq -r --arg tag "$tag" --arg field "$field" '.inbounds[]|select(.tag==$tag)|.users[]?|[.[$field],.password]|@tsv' "$CONFIG_FILE")
  ((i)) || info "还没有用户。"
}

select_client() {
  local __var=$1 tag=$2 type field
  local names=() _n
  type=$(jq -r --arg tag "$tag" '.inbounds[]|select(.tag==$tag)|.type' "$CONFIG_FILE")
  field=$(client_label_field "$type")
  while IFS= read -r _n; do
    [[ -n $_n ]] && names+=("$_n")
  done < <(jq -r --arg tag "$tag" --arg field "$field" '.inbounds[]|select(.tag==$tag)|.users[]?|.[$field]' "$CONFIG_FILE")
  ((${#names[@]})) || { warn "该入站还没有用户。"; return 1; }
  if ((${#names[@]} == 1)); then
    printf -v "$__var" '%s' "${names[0]}"
    return 0
  fi
  local choice
  choose choice "选择用户" "${names[@]}" || return 1
  printf -v "$__var" '%s' "${names[$((choice-1))]}"
}

delete_client() {
  ensure_dependencies client-delete; ensure_config
  local tag=${1-} name=${2-} assume_yes=${3:-0} type field tmp count
  [[ -n $tag ]] || select_inbound tag || return 0
  type=$(jq -r --arg tag "$tag" '.inbounds[]|select(.tag==$tag)|.type' "$CONFIG_FILE")
  field=$(client_label_field "$type")
  if [[ -z $name ]]; then
    select_client name "$tag" || return 0
  fi
  client_exists "$tag" "$name" || die "找不到用户：${name}"
  count=$(jq --arg tag "$tag" '[.inbounds[]|select(.tag==$tag)|.users[]?]|length' "$CONFIG_FILE")
  if ((count <= 1)) && [[ $type == socks || $type == http || $type == mixed ]]; then
    warn "不能删除最后一个代理用户，否则入站会变为无认证。"; return 1
  fi
  [[ $assume_yes == 1 ]] || confirm "删除用户 ${name}？" N || return 0
  tmp=$(temp_file)
  jq --arg tag "$tag" --arg name "$name" --arg field "$field" "$(_sbctl_scoped_rule_filter)"'
    (.inbounds[] | select(.tag==$tag) | .users) |= map(select(.[$field]!=$name)) |
    if .route.rules then
      .route.rules |= map(select((.inbound==[$tag] and .auth_user==[$name] and
        (sbctl_user_default_rule or sbctl_user_domain_rule)) | not))
    else . end
  ' "$CONFIG_FILE" >"$tmp" || { rm -f "$tmp"; return 1; }
  if ! _apply_user_template_identity_change "$tmp" "$tag" "$name" ""; then rm -f "$tmp"; return 1; fi
  rm -f "$tmp"
}

rotate_client_credential() {
  ensure_dependencies client-rotate; ensure_config
  local tag=${1-} name=${2-} type field value tmp
  [[ -n $tag ]] || select_inbound tag || return 0
  type=$(jq -r --arg tag "$tag" '.inbounds[]|select(.tag==$tag)|.type' "$CONFIG_FILE")
  field=$(client_label_field "$type")
  [[ -n $name ]] || { select_client name "$tag" || return 0; }
  client_exists "$tag" "$name" || die "找不到用户：${name}"
  value=$(random_password) || { warn "无法生成新密码，未修改凭据。"; return 1; }
  [[ -n $value ]] || { warn "无法生成新密码，未修改凭据。"; return 1; }
  if [[ $type == socks ]]; then
    prompt_secret value "新密码" "$value" || return 1
  fi
  tmp=$(temp_file)
  jq --arg tag "$tag" --arg name "$name" --arg field "$field" --arg value "$value" '(.inbounds[]|select(.tag==$tag)|.users[]|select(.[$field]==$name)|.password)=$value' "$CONFIG_FILE" >"$tmp"
  if apply_candidate "$tmp"; then info "新凭据：${value}"; else rm -f "$tmp"; return 1; fi
  rm -f "$tmp"
}

client_json_for_anytls() {
  local tag=$1 name=$2 host port password sni public sid
  host=$(public_host_for_tag "$tag") || return 1
  port=$(jq -r --arg tag "$tag" '.inbounds[]|select(.tag==$tag)|.listen_port' "$CONFIG_FILE")
  password=$(jq -r --arg tag "$tag" --arg name "$name" '.inbounds[]|select(.tag==$tag)|.users[]|select(.name==$name)|.password' "$CONFIG_FILE")
  sni=$(jq -r --arg tag "$tag" '.inbounds[]|select(.tag==$tag)|.tls.server_name // empty' "$CONFIG_FILE")
  jq -e --arg tag "$tag" '.inbounds[]|select(.tag==$tag)|.tls.enabled==true' "$CONFIG_FILE" >/dev/null || { warn "AnyTLS 入站未启用 TLS，sbctl 不生成不受支持的客户端配置。"; return 0; }
  if jq -e --arg tag "$tag" '.inbounds[]|select(.tag==$tag)|.tls.reality.enabled==true' "$CONFIG_FILE" >/dev/null; then
    public=$(reality_public_key "$tag") || { warn "REALITY 公钥元数据缺失或与当前私钥不匹配；请重新创建该 REALITY 入站。"; return 1; }
    sid=$(jq -r --arg tag "$tag" '.inbounds[]|select(.tag==$tag)|.tls.reality.short_id[0]' "$CONFIG_FILE")
    jq -n --arg host "$host" --argjson port "$port" --arg password "$password" --arg sni "$sni" --arg public "$public" --arg sid "$sid" '{type:"anytls",tag:"proxy",server:$host,server_port:$port,password:$password,tls:{enabled:true,server_name:$sni,utls:{enabled:true,fingerprint:"chrome"},reality:{enabled:true,public_key:$public,short_id:$sid}}}'
  else
    jq -n --arg host "$host" --argjson port "$port" --arg password "$password" --arg sni "$sni" '{type:"anytls",tag:"proxy",server:$host,server_port:$port,password:$password,tls:{enabled:true,server_name:$sni}}'
  fi
}

rename_client() {
  ensure_dependencies client-rename; ensure_config
  local tag=${1-} old=${2-} new=${3-} type field tmp
  [[ -n $tag ]] || select_inbound tag || return 0
  inbound_exists "$tag" || die "找不到入站：$tag"
  type=$(jq -r --arg tag "$tag" '.inbounds[]|select(.tag==$tag)|.type' "$CONFIG_FILE")
  field=$(client_label_field "$type")
  if [[ -z $old ]]; then select_client old "$tag" || return 0; fi
  client_exists "$tag" "$old" || die "找不到用户：$old"
  if [[ -z $new ]]; then prompt_value new "新用户名称" "$old" || return 1; fi
  [[ $new == "$old" ]] && { info "名称未更改。"; return 0; }
  client_exists "$tag" "$new" && die "用户名称已存在：$new"
  tmp=$(temp_file)
  jq --arg tag "$tag" --arg old "$old" --arg new "$new" --arg field "$field" "$(_sbctl_scoped_rule_filter)"'
    (.inbounds[] | select(.tag==$tag) | .users[] | select(.[$field]==$old) | .[$field])=$new |
    (.route.rules[]? | select(.inbound==[$tag] and .auth_user==[$old] and
      (sbctl_user_default_rule or sbctl_user_domain_rule)) | .auth_user)=[$new]
  ' "$CONFIG_FILE" >"$tmp" || { rm -f "$tmp"; return 1; }
  if UT_FROM_TAG="$tag" UT_FROM_USER="$old" UT_TO_USER="$new" _apply_user_template_identity_change "$tmp" "$tag" "$old" "$new"; then
    info "用户已重命名：${old} -> ${new}"
  else rm -f "$tmp"; return 1; fi
  rm -f "$tmp"
}

# Canonical print_share lives in share.sh
