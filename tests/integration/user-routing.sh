#!/usr/bin/env bash
set -Eeuo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
WORK=$(mktemp -d)
export SBCTL_TESTING=1 SBCTL_CONFIG_DIR="$WORK" SBCTL_CONFIG_FILE="$WORK/config.json"
export SBCTL_META_FILE="$WORK/meta.json" SBCTL_CERT_DIR="$WORK/certs" SBCTL_LOCK_FILE="$WORK/lock"
export SBCTL_SING_BOX_BIN="${SBCTL_REAL_SING_BOX_BIN:-$WORK/sing-box}"
mkdir -p "$SBCTL_CERT_DIR"
if [[ -z ${SBCTL_REAL_SING_BOX_BIN:-} ]]; then
  cat >"$SBCTL_SING_BOX_BIN" <<'MOCK'
#!/usr/bin/env bash
case $1 in
  version) printf 'sing-box version 1.13.18\n';;
  check) jq -e . "$3" >/dev/null;;
  *) exit 1;;
esac
MOCK
  chmod +x "$SBCTL_SING_BOX_BIN"
fi

source "$ROOT/sbctl.sh"
trap 'rm -rf "$WORK"' EXIT
service_is_active() { return 1; }
confirm() { return 0; }
hy2_hop_sync() { :; }
traffic_after_config_change() { :; }

cat >"$CONFIG_FILE" <<'JSON'
{
  "inbounds":[
    {"type":"socks","tag":"a","listen":"127.0.0.1","listen_port":19080,
     "users":[{"username":"alice","password":"secret"},{"username":"bob","password":"secret"}]},
    {"type":"socks","tag":"b","listen":"127.0.0.1","listen_port":19081,
     "users":[{"username":"alice","password":"secret"}]},
    {"type":"socks","tag":"anonymous","listen":"127.0.0.1","listen_port":19082}
  ],
  "outbounds":[
    {"type":"direct","tag":"direct"},
    {"type":"http","tag":"one","server":"127.0.0.1","server_port":19083},
    {"type":"http","tag":"two","server":"127.0.0.1","server_port":19084}
  ],
  "route":{"final":"direct","rules":[{"domain":["deny.example"],"action":"reject"}]}
}
JSON

# Menu rendering must not launch another jq for each user or rule.
(
  CONFIG_FILE="$WORK/display.json"
  ensure_dependencies() { :; }
  ensure_config() { :; }
  jq() { printf '.\n' >>"$WORK/queries"; command jq "$@"; }
  for n in 2 25; do
    command jq -n --argjson n "$n" '{
      inbounds:[{type:"http",tag:"x",users:([range($n)|{username:"u\(.)"}]+[{username:"dup"},{username:"dup"}])}],
      outbounds:[{tag:"direct"},{tag:"ip",inet4_bind_address:"192.0.2.3"}],
      route:{final:"direct",rules:[
        {action:"route",inbound:["x"],auth_user:["u0"],outbound:"ip"},
        {action:"route",inbound:["x"],auth_user:["u0"],outbound:"direct"},
        (range($n)|{action:"route",inbound:["x"],auth_user:["u0"],domain:["d\(.).example"],outbound:"ip"})
      ]}}' >"$CONFIG_FILE"
    : >"$WORK/queries"
    overview=$(_inbound_routing_overview x)
    [[ $overview == *'默认出站：192.0.2.3'*"分流规则：$n 条"*'跟随入站（direct）'* && $overview != *dup* ]]
    listing=$(outbound_user_list x)
    [[ $listing == *'u0 · 默认出站：192.0.2.3'* && $listing == *'u1 · 默认出站：跟随入站（direct）'* && $listing != *dup* ]]
    domains=$(outbound_user_domain_list x u0)
    [[ $domains == *"d$((n-1)).example → 192.0.2.3"* ]]
    calls=$(wc -l <"$WORK/queries")
    if ((n==2)); then baseline=$calls; else ((calls == baseline)); fi
  done
)

dispatch outbound user set a alice one >/dev/null
dispatch outbound user set a bob two >/dev/null
dispatch outbound user set b alice two >/dev/null
# Add public routing after the user defaults already exist.
add_domain_rule a suffix example.com two >/dev/null
dispatch outbound user rule add a alice suffix private.example.com two >/dev/null
dispatch outbound user rule add a alice exact 'private.example.com,EXTRA.EXAMPLE.COM' one >/dev/null
assign_outbound a direct >/dev/null

users=$(dispatch outbound user list a)
[[ $users == *alice*one* && $users == *bob*two* && $users != *secret* ]]
rules=$(dispatch outbound user rule list a alice)
[[ $rules == *private.example.com*one* && $rules == *extra.example.com* ]]
menu=$(inbound_outbound_detail_menu a <<< $'3\n1\n0\n0')
[[ $menu == *'入站公共策略'*'分流规则：1 条'*'用户：'*alice*'分流规则：3 条'*bob*'3) 用户出站管理'* ]]
[[ $menu == *'用户出站管理 · alice'*'精确 → one'*'子域名 → two'*'1) 设置默认出站'*'2) 管理模板'*'3) 添加规则'*'4) 删除规则'* ]]
[[ $menu != *secret* && $menu != *'清除用户分流'* ]]
(
  detect_local_ips() { :; }
  pause() { :; }
  confirm() { return 1; }
  before=$(cat "$CONFIG_FILE")
  deletion=$(user_domain_delete_menu a alice <<<1)
  [[ $deletion == *'选择要删除的域名规则'*'（精确 → one）'*'将要删除：'* && $deletion != *'exact'* ]]
  [[ $(cat "$CONFIG_FILE") == "$before" ]]
  run_menu_action() { printf '<%s>' "$@"; }
  selection=$(user_outbound_detail_menu a alice <<< $'1\n1\n0')
  [[ $selection == *'1) 跟随入站（direct）'*'2) direct'*'<outbound_user_default><a><alice><>'* ]]
)
if dispatch outbound user set anonymous alice one >/dev/null 2>&1; then exit 1; fi

# Model sing-box's first-match order, including the existing reject rule.
jq -e '
  .route.rules[0].action=="reject" and
  ([.route.rules[] | select(.inbound==["a"] and
    (.auth_user==["alice"] or (has("auth_user")|not))) |
    (.domain[0] // .domain_suffix[0] // "default")+":"+(.outbound // "")] ==
    ["extra.example.com:one","private.example.com:one","private.example.com:two","example.com:two","default:one"])
' "$CONFIG_FILE" >/dev/null

if [[ -n ${SBCTL_REAL_SING_BOX_BIN:-} ]]; then
  python3 "$ROOT/tests/helpers/user_routing_lab.py" "$SBCTL_REAL_SING_BOX_BIN" "$CONFIG_FILE" "$WORK"
fi

assign_outbound a two >/dev/null
commit_metadata_mutation _meta_template_add shared
add_domain_template_domains shared exact private.example.com >/dev/null
apply_domain_template a shared one >/dev/null
apply_domain_template a shared two alice >/dev/null
apply_domain_template b shared one alice >/dev/null
add_domain_template_domains shared suffix template.example.net >/dev/null
jq -e '
  any(.route.rules[]; .inbound==["a"] and .auth_user==["alice"] and .domain_suffix==["template.example.net"] and .outbound=="two") and
  any(.route.rules[]; .inbound==["a"] and .auth_user==null and .domain_suffix==["template.example.net"] and .outbound=="one") and
  any(.route.rules[]; .inbound==["b"] and .auth_user==["alice"] and .domain_suffix==["template.example.net"] and .outbound=="one")
' "$CONFIG_FILE" >/dev/null
overview=$(_inbound_routing_overview a)
[[ $overview == *'shared → one'*'用户：'*'shared → two'* ]]
detail=$(user_outbound_detail_menu a alice <<< $'2\n0\n0')
[[ $detail == *'shared → two'*'用户模板 · alice'*'1) 应用模板'*'2) 移除模板'* && $detail != *template.example.net* ]]
if dispatch outbound user rule delete a alice suffix template.example.net >/dev/null 2>&1; then exit 1; fi
dispatch outbound user rule delete a alice exact private.example.com,extra.example.com >/dev/null
jq -e 'any(.route.rules[]; .inbound==["a"] and .auth_user==["alice"] and
  .domain==["private.example.com"] and .outbound=="two")' "$CONFIG_FILE" >/dev/null
dispatch outbound user unset a alice >/dev/null
[[ $(dispatch outbound user list a) == *'跟随入站（two）'* ]]
[[ $(dispatch outbound user rule list a alice) == *private.example.com* ]]

rename_client a alice renamed >/dev/null
rename_inbound a renamed-in >/dev/null
jq -e 'any(.route.rules[]; .inbound==["renamed-in"] and .auth_user==["renamed"] and .outbound=="two") and
       any(.route.rules[]; .inbound==["b"] and .auth_user==["alice"])' "$CONFIG_FILE" >/dev/null
jq -e 'any(.domainTemplates.bindings[]; .inbound=="renamed-in" and .user=="renamed")' "$META_FILE" >/dev/null

# An unsuccessful restart rolls back both the route and the template binding.
cp "$CONFIG_FILE" "$WORK/before-config"
cp "$META_FILE" "$WORK/before-meta"
service_is_active() { return 0; }
restart_service_checked() { return 1; }
service_restart() { :; }
if delete_domain_template shared >/dev/null 2>&1; then exit 1; fi
cmp "$CONFIG_FILE" "$WORK/before-config"
cmp "$META_FILE" "$WORK/before-meta"
if update_domain_template_outbound renamed-in shared one renamed >/dev/null 2>&1; then exit 1; fi
cmp "$CONFIG_FILE" "$WORK/before-config"
cmp "$META_FILE" "$WORK/before-meta"
service_is_active() { return 1; }

commit_metadata_mutation _meta_template_add backup
add_domain_template_domains backup suffix template.example.net >/dev/null
apply_domain_template renamed-in backup one renamed >/dev/null
apply_domain_template renamed-in shared two renamed >/dev/null
(
  CONFIG_FILE="$WORK/delete-config.json"
  META_FILE="$WORK/delete-meta.json"
  cp "$SBCTL_CONFIG_FILE" "$CONFIG_FILE"
  cp "$SBCTL_META_FILE" "$META_FILE"
  ( confirm() { return 1; }; delete_domain_template shared )
  cmp "$CONFIG_FILE" "$SBCTL_CONFIG_FILE"
  cmp "$META_FILE" "$SBCTL_META_FILE"
  delete_domain_template shared >/dev/null
  jq -e 'all(.domainTemplates.templates[]; .name!="shared") and
    all(.domainTemplates.bindings[]; .template!="shared")' "$META_FILE" >/dev/null
  jq -e 'any(.route.rules[]; .auth_user==["renamed"] and .domain_suffix==["template.example.net"] and .outbound=="one") and
    any(.route.rules[]; .auth_user==["renamed"] and .domain_suffix==["private.example.com"]) and
    all(.route.rules[]; .auth_user==["renamed"] or .domain_suffix!=["template.example.net"])' "$CONFIG_FILE" >/dev/null
)
delete_outbound two >/dev/null
jq -e 'all(.route.rules[]; .outbound!="two") and any(.route.rules[]; .auth_user==["renamed"] and
  .domain_suffix==["template.example.net"] and .outbound=="one")' "$CONFIG_FILE" >/dev/null

dispatch outbound user set renamed-in bob one >/dev/null
delete_client renamed-in bob 1 >/dev/null
jq -e 'all(.route.rules[]; .auth_user!=["bob"])' "$CONFIG_FILE" >/dev/null
dispatch outbound user restore renamed-in renamed --yes >/dev/null
jq -e 'all(.route.rules[]; .inbound!=["renamed-in"] or .auth_user==null) and
       any(.route.rules[]; .inbound==["renamed-in"] and .domain_suffix==["template.example.net"])' "$CONFIG_FILE" >/dev/null
jq -e 'all((.domainTemplates.bindings + .domainTemplates.managed)[]; .inbound!="renamed-in" or .user==null)' "$META_FILE" >/dev/null

# A terminal custom rule for this inbound is neither moved nor overridden.
jq '.route.rules += [{inbound:"b",network:"tcp",action:"route",outbound:"one"}]' "$CONFIG_FILE" >"$WORK/custom"
cp "$WORK/custom" "$CONFIG_FILE"
if dispatch outbound user set b alice one >/dev/null 2>&1; then exit 1; fi
cmp "$CONFIG_FILE" "$WORK/custom"
printf 'sbctl user routing checks passed.\n'
