# sbctl

`sbctl` 是面向 Linux 的 sing-box 终端管理器。交互思路参考 `xrayctl`，但配置、服务和协议实现均针对 sing-box。

当前版本：`1.0`

## 支持环境

- systemd Linux：Debian、Ubuntu、RHEL 系、Arch、openSUSE 等
- Alpine Linux / OpenRC
- sing-box `1.12.0+`

### 与 xrayctl 共存

sbctl 可以与 xrayctl/Xray 同时安装。两者使用独立的命令、服务、配置、metadata、备份和 Certbot 环境。创建或修改 sing-box 入站及 Hysteria2 内部监听端口时，sbctl 只依据自身配置和 `ss`/`netstat` 的实时监听结果避开端口，不读取 xrayctl 配置，也不为已停止的 Xray 服务预留端口。sbctl 和 xrayctl 的自动端口都会固定避开 Hysteria2 默认跳跃范围 `30000-50000`；Hysteria2 跳跃范围会检查同一目标 IP 上的其他跳跃范围及已占用的 UDP 端口。

BBR 是主机全局开关，sbctl 与 xrayctl 都读取内核当前状态，也都可以开启或关闭。关闭时会清理两者的已知持久化文件，避免重启后被另一份配置重新开启；第三方 sysctl 配置不会被修改。两套证书环境保持隔离，但 Certbot 操作会通过 `/run/lock/certbot.lock` 串行执行，避免同时操作 80 端口/nginx；同一个域名仍建议只交给一个工具自动签发和续期，避免重复申请。

## 主要能力

- AnyTLS、Hysteria2、SOCKS5、HTTP 入站
- REALITY 与证书 TLS
- 用户新增、重命名、删除和凭据轮换
- SOCKS5 / HTTP / 本地地址出站与入站绑定
- 按认证用户设置默认出站、域名分流和模板
- 按入站和用户名分别统计流量、设置月度额度、超额阻断及到期恢复
- 配置候选校验、事务应用和失败回滚
- Let's Encrypt 域名证书、公网 IP 证书、证书导入
- Cloudflare DNS 自动验证/续期（账号邮箱 + Global API Key）
- HTTP 自动验证/续期与 DNS 手动 TXT 验证
- 独立 Certbot 环境和多 Certbot 账户选择
- 托管证书 metadata、证书/私钥匹配校验、原子替换和安全删除
- config / metadata / certs 整体备份与事务恢复
- systemd / OpenRC 服务管理和运行时硬化
- BBR 能力检测和受限容器保护
- 主菜单彻底删除、残留扫描和资源归属保护

### 入站地址与共用端口

新建入站时从本机地址列表选择一个 IPv4 或 IPv6，单栈主机直接显示对应地址列表。所选 IP 用于监听和分享链接，TLS 证书名称或 REALITY 的 SNI 单独配置。修改连接地址和监听端口各有独立菜单，旧入站的监听和分享地址会保留到手动修改为止。

绑定不同 IP 的入站可以共用监听端口。启用端口跳跃的 Hysteria2 入站也可以在不同 IP 上使用同一段 UDP 端口，各自转发到对应的监听端口。不同入站的同名用户各自计量。旧的通配监听仍可使用，并会与覆盖范围重叠的端口设置冲突。

### 本机 IP 出站

添加入站或用户域名规则、应用模板或修改模板出站时，选本机 IPv6 后，回退列表依次列出本机 IPv4、已添加的 SOCKS5/HTTP 出站和「不回退」。选最后一项「不回退」仅使用 IPv6，选具体地址则优先使用 IPv6，允许 sing-box 通过所选 IPv4 回退（TCP 回退延迟 300 ms）。选择代理时仅在域名没有 IPv6 解析结果且有 IPv4 地址时通过代理连接。已有 AAAA 但连接失败时不会切换代理，也不会从本机 IPv4 直连。HTTP 代理仅支持 TCP。无可选回退目标时直接使用 IPv6。默认出站仍绑定单个地址。不同地址组合独立保存，不改变已有规则。

## 安装

通用 Linux（需要 root）：

```bash
curl -fsSL https://raw.githubusercontent.com/QiuXiaoye1112/sbctl/main/install.sh | bash
```

Alpine Linux（以 root 运行）：

```sh
wget -qO- https://raw.githubusercontent.com/QiuXiaoye1112/sbctl/main/alpine/install.sh | sh
```

Linux AMD64 和 ARM64 默认安装固定的 sing-box 1.14.10 统计版 r2，同时开启每分钟一次的用户采集。重新运行上面的安装命令会更新脚本，旧核心会一次性升级并重启服务，已有 r2 不会重复下载。显式关闭的用户统计保持关闭。其他架构仍可安装官方核心，但不支持用户统计。使用 `sbctl install 版本号` 可指定官方版本。

**升级提醒** 旧入站共享额度停止生效，旧版计数和额度保存在 `traffic.json` 的 `legacyInbound` 中，不会分摊到账号上。原用户额度和已记录用量继续保留。尚未设置个人额度的用户默认不限量。升级会清理 sbctl 自有计数和封禁规则，保留 Hysteria2 端口跳跃。若发现第三方规则则提示并保留相关表或链，检查后重新运行安装命令。

## 常用命令

```bash
sbctl status
sbctl restart
sbctl logs 100
sbctl traffic                         # 查看用户用量和额度
sbctl traffic user set anytls alice 100 15 09:30
sbctl traffic user set hy2 alice 50 1 00:00

sbctl inbound list
sbctl inbound add
sbctl inbound show TAG
sbctl inbound rename OLD NEW
sbctl inbound modify TAG
sbctl inbound security TAG
sbctl inbound transport TAG   # TCP / WebSocket（REALITY 使用 TCP）
sbctl inbound delete TAG

sbctl outbound list
sbctl outbound add
sbctl outbound assign TAG OUTBOUND
sbctl outbound delete OUTBOUND
sbctl outbound rule list [TAG]
sbctl outbound rule add TAG suffix openai.com OUTBOUND
sbctl outbound rule delete [TAG]
sbctl outbound user list TAG
sbctl outbound user set TAG USER OUTBOUND
sbctl outbound user unset TAG USER
sbctl outbound user rule list TAG USER
sbctl outbound user rule add TAG USER suffix openai.com OUTBOUND
sbctl outbound user rule delete TAG USER suffix openai.com
sbctl outbound user restore TAG USER --yes

sbctl client list TAG
sbctl client add TAG
sbctl client rename TAG OLD NEW
sbctl client rotate TAG USER
sbctl client delete TAG USER --yes

sbctl link TAG
sbctl subscription [标签]     # Base64 编码的订阅链接，每行一个；可指定入站
sbctl config check
sbctl config migrate-tags  # 显式为旧配置中未命名的入站和出站补全标签

sbctl cert list
sbctl cert issue example.com you@example.com
sbctl cert cloudflare
sbctl cert import example.com /path/fullchain.pem /path/privkey.pem
sbctl cert renew example.com
sbctl cert renew-auto
sbctl cert delete example.com

sbctl backup
sbctl restore /path/to/backup.tar.gz

```

## 用户分流

打开「出站管理 → 设置入站出站 → 选择入站 → 用户出站管理」，选择一个认证用户后，可指定默认出站、添加精确域名或后缀规则、绑定域名模板。支持 AnyTLS、Hysteria2 以及启用了认证的 SOCKS5、HTTP 和 Mixed 入站。同名用户在不同入站里可以使用不同的出站。

在「设置默认出站」中选择「跟随入站」可保留专属域名规则和模板。需要全部清除时，运行 `sbctl outbound user restore <入站> <用户>` 并确认。

分流依次匹配用户域名规则、入站公共域名规则、用户默认出站、入站默认出站。域名规则优先匹配精确域名，其次匹配更具体的后缀。`unset` 仅取消用户默认出站，`restore` 会清除该用户的默认出站、专属域名规则和模板绑定。模板库中的域名变更会同步到绑定的入站和用户。若自定义终止路由可能与用户规则冲突，sbctl 会提示先检查现有路由配置。

## 用户流量与额度

主菜单按 4 进入「流量限制」。按 1 刷新，按 2 管理用户额度。选择入站后按 1 设置或修改、2 重置用户流量、3 取消额度。只有一个用户时自动选中，多个用户时再输入序号。按 0 返回。

统计版使用固定的 sing-box 1.14.10，支持 Linux AMD64、ARM64。它基于上游源码编译，启用 QUIC、uTLS、ACME、Clash API、V2Ray API 和 purego，增加本机查询命令。它仅包含所选构建功能。安装程序先检查已有配置，无法通过检查时保留旧核心。

以 root 运行。在线安装使用 `stats-v1.14.10-r2`，离线核心包可用下面注释中的命令安装。安装或改变限制可能重启 sing-box，请选择合适的时间。

```bash
sbctl install stats
# 本地包解压后，在包含 dist 和 stats-release 的目录中用此命令代替上一行
# SBCTL_STATS_DIR="$PWD/stats-release" bash dist/sbctl install stats
sbctl traffic user enable
sbctl traffic user show
sbctl traffic user set anytls alice 100 15 09:30
sbctl traffic user collect
sbctl traffic user remove anytls alice
sbctl traffic user reset anytls alice --yes
sbctl traffic user disable
```

- 支持 AnyTLS、Hysteria2、认证 SOCKS5 和 HTTP。匿名连接不计入账号。统计版 r2 使用入站标签和用户名共同标识账号。不同入站可以使用同一用户名，分别累计、封禁和重置，无需更改登录凭据。同一入站内用户名须唯一。旧版因重名暂停统计期间的用量无法补计。通过 sbctl 改名保留用量，删除账号会删除其用户记录。
- 上传、下载显示代理载荷，计费用量按（上传 + 下载）× 2 估算，不包含握手和重传。新用户默认不限量。不限量用户（含已取消额度的用户）按服务器本地时间每月 1 日 00:00 重置，采集时生效。设置额度时依次输入入站标签、用户名、GiB、每月重置日及可选本机时间（默认 00:00）。短月取当月最后一天。修改或移除额度保留用量，清零保留额度。
- 配额超限会在路由前插入仅匹配入站与认证用户的 reject 规则。到期、清零或取消额度时移除。规则变化通过配置事务重启服务，其他连接可能短暂中断。每分钟检查一次，可能超额。跨重置时刻的采样按上一周期处理。采集失败时沿用上一次限制状态。
- 核心读出即清零。采样成功后先暂存到流量数据库旁的 `traffic.json.pending`。写库失败时请保留此文件，修复写入问题后再次采集即可自动补记。重复重试不会重复计费。若暂存本身失败，已从核心读出的流量仍可能丢失。
- 采集器通过本机 `127.0.0.1:19847` 读取并清空内存计数，结果保存在 traffic.json 的 userTraffic 字段中。API 无认证，请只在可信主机使用，避免向外转发端口或允许不可信客户端代理访问本机服务。手动调用核心查询命令也会清空计数。核心意外重启、采集后落盘失败可能丢失本次未保存的流量。已有 V2Ray API 配置不会被覆盖。
- 管理脚本可单独更新。已安装统计版时，`sbctl install` 沿用固定版。切回官方核心前先关闭用户统计，再显式指定官方版本。关闭后保留账号记录和额度。

### 维护统计版核心

在 GitHub Actions 手动运行 “Build pinned sing-box with user statistics”。默认只生成构建产物。在 main 分支勾选 publish 才会创建 Release，不会追随上游自动更新。更新版本时同步修改构建脚本的固定提交和版本、工作流、安装器及对应测试。留意上游安全公告。源码包包含上游代码、额外命令和构建脚本。自行构建需要干净的上游 Git 检出、Go 1.26、tar 和 sha256sum。

```bash
git clone https://github.com/SagerNet/sing-box.git upstream
git -C upstream checkout b6687472371b340a3eb800beeba34d899c5df659
bash scripts/build-stats-core.sh upstream amd64
bash scripts/build-stats-core.sh upstream arm64
export STATS_CORE="$PWD/stats-release/sing-box-1.14.10-linux-amd64-musl/sing-box"
bash tests/integration/user-traffic.sh
bash tests/real-user-stats.sh
```

## v0.4 可靠性与成熟度设计

### 配置与 metadata 事务

所有托管配置先生成候选文件并执行：

```bash
sing-box check -c <candidate>
```

涉及入站状态的操作同时生成 config 和 metadata 候选；两者作为一个事务提交。若文件替换失败或原本运行中的 sing-box 重启失败，会同时恢复旧 config 和旧 metadata。

事务覆盖：

- 新增入站
- 分别修改客户端连接地址和监听端口
- 修改 TLS / REALITY
- 入站重命名
- 入站删除

删除入站时会清理 route 中所有对该 tag 的引用；共享规则会只移除被删 tag，仍有其他 inbound 的规则继续保留。

### 服务硬化

systemd 由 sbctl 创建的 unit 使用 root 运行以保持 sing-box 网络能力和现有配置兼容，但增加运行时隔离：

- `UMask=0077`
- `NoNewPrivileges=true`
- `PrivateTmp=true`
- `ProtectSystem=strict`
- `ProtectHome=read-only`
- `ProtectKernelTunables=true`
- `ProtectKernelModules=true`
- `ProtectKernelLogs=true`
- `ProtectControlGroups=true`
- `ProtectHostname=true`
- `RestrictSUIDSGID=true`
- `LockPersonality=true`
- `RestrictRealtime=true`
- 仅放行 sing-box 数据目录写入

OpenRC 使用 `supervise-daemon`、自动 respawn 和 `umask 077`，避免旧的简单后台进程模式。

### Certbot 多账户

sbctl 的 Certbot 数据独立保存于 `/var/lib/sbctl/letsencrypt/`。当存在多个 Let's Encrypt / Certbot account 时：

1. 已有证书续签/重签优先使用其 lineage 中记录的 account；
2. 只有一个 account 时自动使用；
3. 多个 account 且交互运行时要求选择；
4. 非交互模式可指定：

```bash
SBCTL_CERTBOT_ACCOUNT=ACCOUNT_ID sbctl cert issue example.com you@example.com
```

不会因为 Certbot 存在多个账户就把失败误判成 80 端口问题。独立环境同时检查 Certbot 主程序和 `certbot-nginx` 插件完整性，插件损坏或缺失时会修复/明确报错。

### BBR 安全边界

- 先确认内核实际提供 BBR 和 `/proc` 参数可写。
- NAT/LXC/OpenVZ 等受限环境无法写 sysctl 时仅提示，不让整个菜单异常退出。
- sbctl 写入的 BBR 配置带 `# managed by sbctl` 标记并登记 metadata。
- 如果 `/etc/sysctl.d/99-sbctl-bbr.conf` 已存在但不属于 sbctl，启用 BBR 会拒绝覆盖。
- 主菜单的彻底删除 只有确认该配置确实属于 sbctl 时才会回退运行时拥塞控制并删除文件；不会因为系统当前恰好使用 BBR 就修改其他工具或管理员配置的状态。

## TLS 证书

配置 TLS 时可选择托管证书，也可输入外部证书和私钥的绝对路径。选择时会拒绝位于 sbctl 托管证书目录内的外部文件及指向该目录的符号链接；该目录会整体备份和恢复。已有配置不会自动检查，请自行迁移目录内的外部文件。外部文件由用户负责权限、续期和备份，sbctl 不负责复制、续期或删除目录外的这些文件；请确认实际服务身份及服务沙箱能够读取路径，并在更新证书后按需重启服务。选择时会检查证书有效期及密钥匹配。

### 域名签发

```bash
sbctl cert issue example.com you@example.com
```

支持以下验证方式：

- **Cloudflare DNS**：自动验证、自动续期，无需开放 80/TCP。
- **HTTP 自动验证**：使用 Standalone 或 nginx 插件，支持自动续期，需要公网 80/TCP 可达。
- **DNS 手动 TXT**：通用 DNS 服务商可用，但不会登记为自动续期。
- **HTTP Webroot**：填写现有网站根目录的绝对路径，如 `/var/www/html`。现有 HTTP 服务需要通过公网 80 端口为证书域名提供 `/.well-known/acme-challenge/` 文件。签发和续期由现有服务响应，Certbot 会保存该目录供续期使用。

### Cloudflare DNS

```bash
sbctl cert cloudflare
```

使用 Certbot `certbot-dns-cloudflare` 标准 Global API Key 格式：

```ini
dns_cloudflare_email = you@example.com
dns_cloudflare_api_key = YOUR_GLOBAL_API_KEY
```

默认路径：

```text
/var/lib/sbctl/letsencrypt/cloudflare.ini
```

文件权限固定为 `600`。Global API Key 不写入 metadata，也不进入 sbctl 备份。删除凭据时若有证书依赖它续期，会先明确警告。

### 公网 IP 证书

公网 IP 使用 Certbot `5.4+` 的 `shortlived` profile，可选 HTTP Standalone 或 HTTP Webroot。使用 Webroot 时，通过该 IP 直接访问的站点也需要提供 `/.well-known/acme-challenge/` 文件。

### Certbot 默认路径

| 内容 | 默认路径 |
| --- | --- |
| Certbot venv | `/opt/sbctl/certbot/` |
| Let's Encrypt account / lineage | `/var/lib/sbctl/letsencrypt/` |
| Cloudflare 凭据 | `/var/lib/sbctl/letsencrypt/cloudflare.ini` |
| work | `/var/lib/sbctl/certbot-work/` |
| logs | `/var/log/sbctl/certbot/` |

### 证书安全

- 导入/同步前校验证书可解析、未过期、私钥可解析且公私钥匹配。
- 证书替换使用临时文件与回滚，避免只换 cert 或只换 key。
- 被 TLS 入站引用的证书禁止直接删除。
- 删除 sbctl 签发的证书会同步删除对应 sbctl Certbot lineage。
- 旧版证书会登记为 `legacy`，不会擅自假设可以自动续期。
- 备份保存托管证书副本和流量记录，但不保存 Certbot account/lineage 或 Cloudflare Key；恢复后缺失续期数据会明确告警。

## 备份与恢复

```bash
sbctl backup
sbctl restore /path/to/backup.tar.gz
```

恢复前会检查 tar.gz 和路径穿越，再用 sing-box 校验备份配置。恢复 config、metadata、certs、traffic 后若服务或相关运行时无法恢复，会整体回滚，而不是只恢复 config。恢复时保留本机已有的受管理资源归属登记，避免旧备份或其他主机的资源路径覆盖本机安装信息。

## 服务管理与删除

服务菜单提供启动、停止、重启、自启和日志。主菜单“卸载”进入彻底删除确认，需输入 `DELETE`；删除包括受管理资源和备份，并检查残留。资源归属和路径检查仍会保护无关数据。

## 项目结构

```text
sbctl.sh                         开发入口、路径初始化与集中模块加载
src/core.sh                      日志、交互、validator、临时文件与表格输出
src/platform.sh                  平台探测、包管理、网络和 systemd/OpenRC 抽象
src/state.sh                     config/meta、migration、事务、备份与恢复
src/security.sh                  TLS/REALITY 构造与密钥读取
src/certificate/                 证书生命周期、Certbot 与 Cloudflare
src/protocols.sh                 普通协议 capability 与 JSON builder
src/hysteria2.sh                 Hysteria2 builder、端口跳跃与 nft/iptables
src/inbound.sh                   入站生命周期
src/inbound/clients.sh           入站用户 CRUD
src/outbound.sh                  出站、公共路由和域名模板
src/user-routing.sh              用户出站与专属域名路由
src/share.sh                     分享 URI / 客户端 JSON（只读）
src/traffic.sh                   用户采集任务和旧版入站规则清理
src/user-traffic.sh              用户统计、额度和封禁
src/service.sh                   服务管理、BBR 与资源归属辅助
src/uninstall.sh                 彻底删除与资源归属保护
src/menu.sh                      菜单、CLI dispatch 与 help
scripts/build.sh                 生成单文件 dist/sbctl
scripts/lint.sh                  语法、ShellCheck 与 diff 校验
scripts/test.sh                  可移植的单元/集成/冒烟安全网
dist/sbctl                       服务器实际安装的单文件发行版
architecture-audit.md            重构前架构、重复函数与写入点审计
```

模块依赖集中声明在 `sbctl.sh` 与 `scripts/build.sh`；`src/` 内模块不会自行 `source` 其他模块。正式函数名在整个 `src/` 中只能定义一次，architecture test 会在新增重复实现时直接失败。

### 构建发行版

```bash
bash scripts/build.sh
bash -n dist/sbctl
SBCTL_TESTING=1 bash dist/sbctl version
```

构建顺序固定，`dist/sbctl` 完全来自当前工作树中的入口与领域源码。CI 会重新构建并要求生成结果与仓库中的发行版一致。

## 测试

GitHub Actions 会：

- 对主脚本、模块和测试执行 Bash/POSIX shell 语法检查；
- 运行 ShellCheck 和 `git diff --check`；
- 安装当前稳定 sing-box，以真实 `sing-box check` 执行协议回归；
- 固定下载并校验 sing-box `1.13.18`，校验单地址出站配置，并测试旧版双栈配置的 TCP 回退兼容性；
- 测试证书、Cloudflare、备份/恢复、路由、事务回滚、Certbot 多账户、卸载和 BBR 安全边界；
- 在 Alpine 容器再次运行生命周期/Cloudflare/成熟度测试，覆盖 musl/OpenRC 兼容面。

本地常用：

```bash
bash scripts/build.sh
bash scripts/lint.sh
bash scripts/test.sh

# Linux 上的完整兼容回归
SBCTL_TESTING=1 TERM=xterm bash tests/smoke-current.sh
SBCTL_TESTING=1 TERM=xterm bash tests/lifecycle.sh
SBCTL_TESTING=1 TERM=xterm bash tests/cloudflare.sh
SBCTL_TESTING=1 TERM=xterm bash tests/maturity.sh
```
