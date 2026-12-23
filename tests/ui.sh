#!/usr/bin/env bash
set -Eeuo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
fixture=$(mktemp -d)
export SBCTL_TESTING=1
export SBCTL_SRC_DIR="$ROOT/src"
export SBCTL_CONFIG_FILE="$fixture/config.json" SBCTL_META_FILE="$fixture/meta.json"
# shellcheck disable=SC1090
source "$ROOT/sbctl.sh"
trap 'cleanup_session_on_exit; rm -rf "$fixture"' EXIT

width=""
display_width width "标签"
[[ $width == 4 ]]

width=""
display_width width "anytls-test"
[[ $width == 11 ]]

(
  export LC_ALL=C
  width=""
  display_width width "匹配"
  [[ $width == 4 ]]
  width=""
  display_width width "子域名"
  [[ $width == 6 ]]
)

out=$(print_table_cell "标签" 8)
[[ $out == "标签    " ]]

out=$(print_table_cell "子域名" 6)
[[ $out == "子域名" ]]

out=$(print_table_cell_clipped "子域名" 6)
[[ $out == "子域名" ]]

out=$(print_table_cell_clipped "abcdefghijkl" 8)
[[ $out == "abcd... " ]]

out=$(print_table_cell_clipped "abcdefghijklmnopqrstuvwx" 24)
[[ $out == "abcdefghijklmnopqrstuvwx" ]]

cat >"$CONFIG_FILE" <<'JSON'
{"inbounds":[{"tag":"edge-quic","type":"hysteria2","listen_port":443,"tls":{"enabled":true},"users":[{"name":"alice"}]}],"outbounds":[]}
JSON
printf '%s\n' '{"certificates":{"edge.example":{}}}' >"$META_FILE"
_service_summary_all() { printf '已停止\t已开启\t1.13.18'; }
bbr_state_summary() { printf '未启用'; }

out=$(COLUMNS=80 main_menu <<<"0" 2>&1)
[[ $out == *'sbctl · sing-box 管理控制台'* && $out == *'服务 ○ 已停止'* && $out == *'托管证书 1 张'* ]]
[[ $out == *'代理与路由'*'1) 入站管理'*'2) 出站管理'*'3) TLS 证书'*'4) 流量限制'*'5) 服务管理'*'6) 卸载'*'0) 退出'* ]]
[[ $out != *'[警告]'* && $out != *'[错误]'* && $out != *$'\033'* ]]
[[ $out == *'标签'*'协议'*'端口'*'edge-quic'*'Hysteria2'*'443'* ]]

out=$(COLUMNS=42 main_menu <<<"0" 2>&1)
[[ $out == *'edge-quic'*$'\n    Hysteria2 · tls · quic\n    端口 443 · 用户 1'* ]]
[[ $out == *'服务 / 自启'*'已停止 / 已开启'* ]]

out=$(COLUMNS=80 service_menu <<<"0")
[[ $out == *'1) 启动服务'*'6) BBR 启用 / 关闭'*'0) 返回主菜单'* ]]
_service_summary_all() { printf '运行中\t已开启\t1.13.18'; }
out=$(COLUMNS=80 service_menu <<<"0")
[[ $out == *'1) 停止服务'* ]]

TRAFFIC_FILE="$fixture/traffic.json"
SING_BOX_BIN="$fixture/no-core"
traffic_limits_show() { :; }
traffic_limits_are_enabled() { return 1; }
traffic_is_enabled() { return 1; }
traffic_collect() { return 1; }
traffic_limits_enable() { printf 'enabled quota\n'; }
toggle_bbr() { printf 'changed BBR\n'; }
out=$(main_menu 2>&1 <<'INPUT'
4
1
0
5
6
0
0
INPUT
)
[[ $out == *'首页 › 流量限制'*'0) 返回'*'sbctl · sing-box 管理控制台'* ]]
[[ $out == *'1) 刷新流量'*'2) 管理用户额度'*'流量刷新未完成'*'2) 管理用户额度'* ]]
legacy=$(dispatch traffic limit menu <<<$'4\n0')
[[ $legacy == *'月度流量限制'*'4) 启用入站流量限制'*'enabled quota'* ]]
[[ $out != *'流量信息'* && $out != *'统计操作'* ]]
[[ $out == *'6) BBR 启用 / 关闭'*'changed BBR'*'6) BBR 启用 / 关闭'* ]]

assign_outbound() { printf 'assigned outbound for %s\n' "$1"; }
list_domain_templates() { printf 'templateA\t1\t0\n'; }
list_inbound_template_bindings() { printf 'templateA\tdirect\n'; }
domain_template_exists() { [[ $1 == templateA ]]; }
out=$(outbound_menu <<'INPUT'
1
2
1
0
0
1
0
2
2
1
0
0
0
INPUT
)
[[ $out == *'出站管理 · edge-quic'*'域名分流 · edge-quic'*'入站模板 · edge-quic'* ]]
[[ $out == *'入站模板 · edge-quic'*'域名分流 · edge-quic'*'出站管理 · edge-quic'*'assigned outbound for edge-quic'* ]]
[[ $out == *'域名模板库'*'1) 新建模板'*'2) 管理模板'*'3) 删除模板'*'模板 · templateA'*'0) 返回'*'1) 新建模板'* ]]

clear_screen() { printf '[clear]\n'; }
add_inbound() { printf 'inbound wizard\n'; }
modify_inbound_certificate() { printf 'certificate source %s\n' "$2"; }
install_or_update_sing_box() { printf 'core installation progress\n'; }
out=$(main_menu <<'INPUT'
1
1
2
4
1
2
0
0
0
3
5
0
0
5
5
0
6
n
0
INPUT
)
[[ $out == *'4) 删除入站'*'0) 返回主菜单'$'\ninbound wizard\n[clear]'*'入站管理'*'入站 · edge-quic'* ]]
[[ $out == *'证书管理 · edge-quic'*'1) 更换托管证书'*'2) 使用证书文件'*'0) 返回入站'$'\ncertificate source managed\n[clear]'*'证书管理 · edge-quic'*'0) 返回入站'$'\ncertificate source files\n[clear]'*'证书管理 · edge-quic'*'入站 · edge-quic'* ]]
[[ $out == *"Let's Encrypt 自动签发"*'[clear]'*'Cloudflare DNS 凭据'*'[clear]'*'TLS 证书'* ]]
[[ $out == *'5) 安装 / 更新 sing-box'*'0) 返回主菜单'$'\ncore installation progress\n[clear]'*'服务管理'* ]]
[[ $out == *'[clear]'*'卸载清理'*'输入 DELETE 确认'*'已取消卸载'*'[clear]'*'sbctl · sing-box 管理控制台'* ]]

printf 'sbctl UI tests passed.\n'
