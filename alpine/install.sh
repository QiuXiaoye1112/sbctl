#!/usr/bin/env sh
set -eu

REPO="QiuXiaoye1112/sbctl"
TARGET="${SBCTL_INSTALL_TARGET:-/usr/local/sbin/sbctl}"
SYMLINK="${SBCTL_INSTALL_SYMLINK:-/usr/local/bin/sbctl}"
DIST_URL="${SBCTL_DIST_URL:-https://raw.githubusercontent.com/${REPO}/refs/heads/main/dist/sbctl}"
CORE="${SBCTL_SING_BOX_BIN:-${SBCTL_SING_BOX_RELEASE_INSTALL_PATH:-/usr/local/bin/sing-box}}"
CONFIG="${SBCTL_CONFIG_FILE:-${SBCTL_CONFIG_DIR:-/etc/sing-box}/config.json}"

info() { printf '[sbctl] %s\n' "$*"; }
die() { printf '[sbctl] 错误: %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || { echo '[sbctl] 请使用 root 运行。' >&2; exit 1; }
[ -f /etc/alpine-release ] || { echo '[sbctl] 此入口仅用于 Alpine Linux。' >&2; exit 1; }
missing=""
for dependency in bash curl jq openssl install; do
  command -v "$dependency" >/dev/null 2>&1 || missing=1
done
if [ -n "$missing" ]; then
  info "正在安装 Alpine 依赖…"
  apk add --no-cache bash curl jq openssl coreutils iproute2 >/dev/null || die "Alpine 依赖安装失败。"
fi

candidate=$(mktemp "${TMPDIR:-/tmp}/sbctl-bootstrap.XXXXXX")
staged=""
cleanup() { rm -f "$candidate"; [ -z "$staged" ] || rm -f "$staged"; }
trap cleanup EXIT INT TERM
info "正在下载 sbctl 管理脚本…"
case $DIST_URL in
  *\?*) fetch_url="${DIST_URL}&sbctl_cache=$(date +%s)" ;;
  *) fetch_url="${DIST_URL}?sbctl_cache=$(date +%s)" ;;
esac
curl -fsSL --proto '=https' --tlsv1.2 --retry 3 --retry-delay 1 --connect-timeout 10 --max-time 60 "$fetch_url" -o "$candidate" \
  || { echo '[sbctl] sbctl 发行版下载失败。' >&2; exit 1; }
grep -Fq '# Built from modular sources by scripts/build.sh.' "$candidate" \
  || { echo '[sbctl] 下载内容不是有效的 sbctl 发行版。' >&2; exit 1; }
bash -n "$candidate" || { echo '[sbctl] sbctl 发行版语法校验失败。' >&2; exit 1; }

[ ! -L "$TARGET" ] || { echo "[sbctl] 目标路径是符号链接：$TARGET" >&2; exit 1; }
if [ -e "$TARGET" ] && ! grep -Fq '# Built from modular sources by scripts/build.sh.' "$TARGET"; then
  echo "[sbctl] 目标路径已存在且不是 sbctl：$TARGET" >&2; exit 1
fi
if [ -e "$SYMLINK" ] && [ ! -L "$SYMLINK" ] && [ "$SYMLINK" != "$TARGET" ]; then
  echo "[sbctl] 快捷命令路径已被其他文件占用：$SYMLINK" >&2; exit 1
fi
mode=install
if [ "$#" -eq 0 ] && [ -f "$TARGET" ] && [ -x "$CORE" ] && [ -f "$CONFIG" ]; then mode=update; fi
mkdir -p "$(dirname "$TARGET")" "$(dirname "$SYMLINK")"
staged=$(mktemp "${TARGET}.tmp.XXXXXX")
install -m 755 "$candidate" "$staged"
mv -f "$staged" "$TARGET"
staged=""
ln -sfn "$TARGET" "$SYMLINK"
if [ "$mode" = update ]; then
  SBCTL_COMMAND_PATH="$TARGET" SBCTL_SYMLINK_PATH="$SYMLINK" bash "$TARGET" internal-upgrade || die "更新未完成，请检查上方错误后重试。"
else
  info "正在安装或修复 sing-box 核心和服务…"
  SBCTL_COMMAND_PATH="$TARGET" SBCTL_SYMLINK_PATH="$SYMLINK" bash "$TARGET" install "${1-}" \
    || die "sing-box 核心安装未完成，请查看上方输出，修正后重新运行安装器。"
fi
info "运行 sbctl 打开管理菜单。"
