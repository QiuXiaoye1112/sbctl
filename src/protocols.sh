# shellcheck shell=bash
# Builders for ordinary inbound protocols. Interaction and persistence belong
# to inbound.sh; these functions only construct sing-box JSON objects.

protocol_list() {
  printf '%s\n' anytls hysteria2 socks http
}

protocol_display_name() {
  local display_name
  case ${1-} in
    anytls) display_name='AnyTLS' ;;
    hysteria2) display_name='Hysteria2' ;;
    socks) display_name='SOCKS5' ;;
    http) display_name='HTTP' ;;
    *) return 1 ;;
  esac
  if [[ -n ${2-} ]]; then printf -v "$2" '%s' "$display_name"; else printf '%s' "$display_name"; fi
}

protocol_capability() {
  local type=${1-} capability=${2-}
  case "$type:$capability" in
    anytls:users|anytls:tls|anytls:reality|anytls:certificate|anytls:tcp|anytls:share|\
    hysteria2:users|hysteria2:tls|hysteria2:certificate|hysteria2:udp|hysteria2:share|hysteria2:port_hopping|\
    socks:users|socks:tcp|socks:share|\
    http:users|http:tcp|http:share)
      return 0
      ;;
    *) return 1 ;;
  esac
}

protocol_build_anytls() {
  local __out=$1 tag=$2 listen=$3 port=$4 name=$5 password=$6 tls=$7
  printf -v "$__out" '%s' "$(jq -n --arg tag "$tag" --arg listen "$listen" --argjson port "$port" --arg name "$name" --arg password "$password" --argjson tls "$tls" \
    '{type:"anytls",tag:$tag,listen:$listen,listen_port:$port,users:[{name:$name,password:$password}],tls:$tls}')"
}

protocol_build_proxy() {
  local __out=$1 type=$2 tag=$3 listen=$4 port=$5 username=${6-} password=${7-}
  if [[ -n $username ]]; then
    printf -v "$__out" '%s' "$(jq -n --arg type "$type" --arg tag "$tag" --arg listen "$listen" --argjson port "$port" --arg user "$username" --arg pass "$password" \
      '{type:$type,tag:$tag,listen:$listen,listen_port:$port,users:[{username:$user,password:$pass}]}')"
  else
    printf -v "$__out" '%s' "$(jq -n --arg type "$type" --arg tag "$tag" --arg listen "$listen" --argjson port "$port" \
      '{type:$type,tag:$tag,listen:$listen,listen_port:$port,users:[]}')"
  fi
}
