# shellcheck shell=bash
# Certificate selection, validation, and metadata helpers.

managed_certificate_count() { [[ -f $META_FILE ]] || { printf '0'; return; }; jq -r '(.certificates // {}) | length' "$META_FILE" 2>/dev/null || printf '0'; }

select_managed_certificate() {
  local __var=$1 always_choose=${2:-0} id answer
  local ids=()
  while IFS= read -r id; do
    [[ -n $id ]] || continue
    [[ -r "$CERT_DIR/${id}.crt" && -r "$CERT_DIR/${id}.key" ]] && ids+=("$id")
  done < <(meta_cert_list)
  ((${#ids[@]} > 0)) || { warn "请在 TLS 证书设置里导入有效证书。"; return 1; }
  if ((${#ids[@]} == 1)) && [[ $always_choose != 1 ]]; then
    printf -v "$__var" '%s' "${ids[0]}"; return 0
  fi
  choose answer "选择证书" "${ids[@]}" || return 1
  printf -v "$__var" '%s' "${ids[$((answer-1))]}"
}

validate_certificate_pair() {
  local cert=$1 key=$2 cert_pub key_pub
  [[ -r $cert && -r $key ]] || return 1
  openssl x509 -in "$cert" -noout >/dev/null 2>&1 || return 1
  openssl x509 -in "$cert" -checkend 0 -noout >/dev/null 2>&1 || return 1
  openssl pkey -in "$key" -noout >/dev/null 2>&1 || return 1
  cert_pub=$(openssl x509 -in "$cert" -pubkey -noout 2>/dev/null | openssl pkey -pubin -outform DER 2>/dev/null | openssl sha256)
  key_pub=$(openssl pkey -in "$key" -pubout -outform DER 2>/dev/null | openssl sha256)
  [[ -n $cert_pub && $cert_pub == "$key_pub" ]]
}

certificate_server_names() {
  local cert=$1 san concrete
  san=$(openssl x509 -in "$cert" -noout -text 2>/dev/null \
    | awk '/X509v3 Subject Alternative Name/ {getline; print; exit}' | tr ',' '\n' \
    | sed -n -e 's/^[[:space:]]*DNS://p' -e 's/^[[:space:]]*IP Address://p')
  if [[ -n $san ]]; then
    concrete=$(printf '%s\n' "$san" | awk '$0 !~ /^\*\./ && !seen[$0]++')
    if [[ -n $concrete ]]; then printf '%s\n' "$concrete"; else printf '%s\n' "$san" | awk '!seen[$0]++'; fi
    return 0
  fi
  openssl x509 -in "$cert" -noout -subject -nameopt RFC2253 2>/dev/null \
    | sed -n 's/^subject=.*CN=\([^,]*\).*$/\1/p'
}

prompt_certificate_server_name() {
  local __var=$1 cert=$2 answer selected name suffix hostname
  local names=()
  while IFS= read -r name; do [[ -n $name ]] && names+=("$name"); done < <(certificate_server_names "$cert")
  if ((${#names[@]} == 0)); then
    while true; do
      prompt_value selected "TLS serverName/SNI" || return 1
      validate_host "$selected" && break
      warn "SNI 必须是有效域名/IP。"
    done
  elif ((${#names[@]} == 1)); then
    selected=${names[0]}
  else
    choose answer "选择 TLS serverName/SNI" "${names[@]}" || return 1
    selected=${names[$((answer-1))]}
  fi
  if [[ $selected == \*.* ]]; then
    suffix=${selected#*.}
    while true; do
      prompt_value selected "TLS serverName/SNI" "www.${suffix}" || return 1
      hostname=${selected,,}
      if validate_domain "$hostname" && [[ ${hostname#*.} == "${suffix,,}" ]]; then break; fi
      warn "请输入证书覆盖的一级子域名（*.${suffix}）。"
    done
  fi
  printf -v "$__var" '%s' "$selected"
}

# ---- certificate and managed-resource metadata ----
meta_cert_exists() {
  [[ -f $META_FILE ]] || return 1
  jq -e --arg id "$1" '.certificates[$id] != null' "$META_FILE" >/dev/null 2>&1
}

meta_cert_set() {
  local identifier=$1 subject=$2 cert_name=$3 source=$4 validation=$5 auto_renew=${6:-true} tmp
  init_meta; tmp=$(temp_file)
  jq --arg id "$identifier" --arg subject "$subject" --arg certName "$cert_name" \
     --arg source "$source" --arg validation "$validation" --arg autoRenew "$auto_renew" \
     --arg now "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" '
    .certificates[$id]={subject:$subject,certName:$certName,source:$source,validation:$validation,
      autoRenew:($autoRenew=="true"),updatedAt:$now}
  ' "$META_FILE" >"$tmp"
  install -m 600 "$tmp" "$META_FILE"; rm -f "$tmp"
}

meta_cert_delete() {
  local identifier=$1 tmp
  init_meta; tmp=$(temp_file)
  jq --arg id "$identifier" 'del(.certificates[$id])' "$META_FILE" >"$tmp"
  install -m 600 "$tmp" "$META_FILE"; rm -f "$tmp"
}

meta_cert_get_field() {
  [[ -f $META_FILE ]] || return 0
  jq -r --arg id "$1" --arg field "$2" '.certificates[$id][$field] | if . == null then empty else . end' "$META_FILE"
}

meta_cert_list() { [[ -f $META_FILE ]] || return 0; jq -r '(.certificates // {}) | keys[]' "$META_FILE" 2>/dev/null; }
meta_cert_auto_renew_certs() { [[ -f $META_FILE ]] || return 0; jq -r '(.certificates // {}) | to_entries[] | select(.value.autoRenew == true) | .key' "$META_FILE" 2>/dev/null; }

meta_resource_register() {
  local key=$1 value=$2 tmp
  init_meta; tmp=$(temp_file)
  jq --arg key "$key" --arg value "$value" '.managedResources[$key]=$value' "$META_FILE" >"$tmp"
  install -m 600 "$tmp" "$META_FILE"; rm -f "$tmp"
}

meta_resource_get() { [[ -f $META_FILE ]] || return 0; jq -r --arg key "$1" '.managedResources[$key] // empty' "$META_FILE"; }

meta_resource_remove() {
  local key=$1 tmp
  init_meta; tmp=$(temp_file)
  jq --arg key "$key" 'del(.managedResources[$key])' "$META_FILE" >"$tmp"
  install -m 600 "$tmp" "$META_FILE"; rm -f "$tmp"
}
