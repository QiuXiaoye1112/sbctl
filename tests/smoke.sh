#!/usr/bin/env bash
set -Eeuo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

bash -n sbctl.sh
bash -n install.sh
sh -n alpine/install.sh

grep -q '^build_inbound()' src/inbound.sh
grep -q '^restore_backup()' src/state.sh
grep -q '^build_reality_tls()' src/security.sh
grep -q '"AnyTLS" "Hysteria2" "SOCKS5" "HTTP"' src/inbound.sh
grep -q 'META_FILE="${SBCTL_META_FILE:-/var/lib/sbctl/meta.json}"' sbctl.sh
grep -q -- '-c ${CONFIG_FILE}' src/service.sh

MOCK=$(mktemp -d)
trap 'rm -rf "$MOCK"' EXIT
cat >"$MOCK/sing-box" <<'SH'
#!/usr/bin/env bash
set -e
if [[ ${1-} == version ]]; then
  echo 'sing-box version 1.13.12'
elif [[ ${1-} == generate && ${2-} == uuid ]]; then
  echo '11111111-1111-4111-8111-111111111111'
elif [[ ${1-} == generate && ${2-} == reality-keypair ]]; then
  printf 'PrivateKey: priv_test\nPublicKey: pub_test\n'
elif [[ ${1-} == check ]]; then
  jq -e . "$3" >/dev/null
else
  echo "unsupported fake sing-box command: $*" >&2
  exit 1
fi
SH
chmod +x "$MOCK/sing-box"

cat >"$MOCK/systemctl" <<'SH'
#!/usr/bin/env sh
exit 0
SH
chmod +x "$MOCK/systemctl"

INSTALL_CASE="$MOCK/install"
mkdir -p "$INSTALL_CASE"
PATH="$MOCK:$PATH" \
SBCTL_TESTING=1 \
SBCTL_SING_BOX_BIN="$MOCK/sing-box" \
SBCTL_CONFIG_DIR="$INSTALL_CASE/cfg" \
SBCTL_CONFIG_FILE="$INSTALL_CASE/cfg/config.json" \
SBCTL_META_FILE="$INSTALL_CASE/meta.json" \
SBCTL_CERT_DIR="$INSTALL_CASE/certs" \
SBCTL_DATA_DIR="$INSTALL_CASE/data" \
SBCTL_TRAFFIC_FILE="$INSTALL_CASE/traffic.json" \
SBCTL_SYSTEMD_UNIT_DIR="$INSTALL_CASE/systemd" \
SBCTL_COMMAND_PATH="$INSTALL_CASE/bin/sbctl" \
SBCTL_SYMLINK_PATH="$INSTALL_CASE/bin/sbctl-link" \
SBCTL_LOCK_FILE="$INSTALL_CASE/lock" \
bash -c '
  set -Eeuo pipefail
  source ./sbctl.sh
  install_sing_box_release(){
    write_default_config
    create_service_definition
    install_quick_command
  }
  traffic_ensure_backend() { :; }
  traffic_backend() { printf nft; }
  traffic_backend_conflicts() { return 1; }
  traffic_rules_restore_serialized() { :; }
  traffic_timer_install() { touch "$TRAFFIC_FILE.timer"; }
  install_or_update_sing_box
  traffic_is_enabled
  traffic_limits_are_enabled
  [[ -f $TRAFFIC_FILE.timer ]]
  traffic_limits_disable
  traffic_runtime_ensure() { :; }
  install_or_update_sing_box
  if traffic_limits_are_enabled; then exit 1; fi
  traffic_set_enabled false
  traffic_limits_enable
  traffic_is_enabled
  traffic_limits_are_enabled
  [[ -x $QUICK_COMMAND ]]
  [[ -L $QUICK_SYMLINK ]]
  [[ -s $CONFIG_FILE ]]
  [[ -s $SYSTEMD_UNIT_DIR/${SERVICE_NAME}.service ]]
  "$SING_BOX_BIN" check -c "$CONFIG_FILE"
'

BASE="$MOCK/base"
mkdir -p "$BASE"
PATH="$MOCK:$PATH" \
SBCTL_TESTING=1 \
SBCTL_SING_BOX_BIN="$MOCK/sing-box" \
SBCTL_CONFIG_DIR="$BASE/cfg" \
SBCTL_CONFIG_FILE="$BASE/cfg/config.json" \
SBCTL_META_FILE="$BASE/meta.json" \
SBCTL_CERT_DIR="$BASE/certs" \
SBCTL_DATA_DIR="$BASE/data" \
SBCTL_SYSTEMD_UNIT_DIR="$BASE/systemd" \
SBCTL_CERTBOT_HOOK_DIR="$BASE/hooks" \
SBCTL_LOCK_FILE="$BASE/lock" \
bash -c '
  set -Eeuo pipefail
  source ./sbctl.sh
  write_default_config
  jq -e ".inbounds==[] and .outbounds[0].type==\"direct\" and .route.final==\"direct\"" "$CONFIG_FILE" >/dev/null
  "$SING_BOX_BIN" check -c "$CONFIG_FILE"
  create_service_definition
  unit="$SYSTEMD_UNIT_DIR/${SERVICE_NAME}.service"
  grep -Fq "ExecStart=${SING_BOX_BIN} run -D ${DATA_DIR} -c ${CONFIG_FILE}" "$unit"
  ! grep -Fq " -C " "$unit"
  write_certbot_hook example.com
  test -x "$CERTBOT_HOOK_DIR/sbctl-example.com"
'

VALUE_TEST="$MOCK/value-test"
mkdir -p "$VALUE_TEST"
SBCTL_SING_BOX_BIN="$MOCK/sing-box" bash -c '
  set -Eeuo pipefail
  source ./sbctl.sh
  result=""
  prompt_optional_positive_int result "Mbps" <<EOF
abc
0
100
EOF
  [[ $result == 100 ]]
'

CLIENT="$MOCK/client"
mkdir -p "$CLIENT"
SBCTL_TESTING=1 \
SBCTL_SING_BOX_BIN="$MOCK/sing-box" \
SBCTL_CONFIG_DIR="$CLIENT/cfg" \
SBCTL_CONFIG_FILE="$CLIENT/cfg/config.json" \
SBCTL_META_FILE="$CLIENT/meta.json" \
SBCTL_CERT_DIR="$CLIENT/certs" \
SBCTL_LOCK_FILE="$CLIENT/lock" \
bash -c '
  set -Eeuo pipefail
  source ./sbctl.sh
  print_share(){ :; }
  write_default_config
  tmp=$(temp_file)
  jq ".inbounds += [{type:\"anytls\",tag:\"anytls-test\",listen:\"::\",listen_port:24446,users:[{name:\"base\",password:\"pass-base\"}],tls:{enabled:true,server_name:\"example.com\"}}]" "$CONFIG_FILE" >"$tmp"
  mv "$tmp" "$CONFIG_FILE"
  meta_set_host anytls-test 1.2.3.4
  add_client anytls-test <<'EOF'
alice
secretpass
EOF
  client_exists anytls-test alice
  old=$(jq -r ".inbounds[]|select(.tag==\"anytls-test\")|.users[]|select(.name==\"alice\")|.password" "$CONFIG_FILE")
  [[ -n $old ]]
  tmp=$(temp_file)
  jq "(.inbounds[]|select(.tag==\"anytls-test\")|.users[]|select(.name==\"alice\")|.password)=\"new-password\"" "$CONFIG_FILE" >"$tmp"
  mv "$tmp" "$CONFIG_FILE"
  rotate_client_credential anytls-test alice
  [[ $(jq -r ".inbounds[]|select(.tag==\"anytls-test\")|.users[]|select(.name==\"alice\")|.password" "$CONFIG_FILE") != "new-password" ]]
  confirm(){ return 0; }
  delete_client anytls-test alice
  ! client_exists anytls-test alice

  tmp=$(temp_file)
  jq ".inbounds += [{type:\"anytls\",tag:\"reality-test\",listen:\"::\",listen_port:24447,users:[{name:\"u\",password:\"p\"}],tls:{enabled:true,server_name:\"www.microsoft.com\",reality:{enabled:true,handshake:{server:\"www.microsoft.com\",server_port:443},private_key:\"priv_test\",short_id:[\"0123abcd\"]}}}]" "$CONFIG_FILE" >"$tmp"
  mv "$tmp" "$CONFIG_FILE"
  meta_set_inbound reality-test 1.2.3.4 pub_test
  [[ $(reality_public_key reality-test) == pub_test ]]
  tmp=$(temp_file)
  jq "(.inbounds[]|select(.tag==\"reality-test\")|.tls.reality.private_key)=\"priv_changed\"" "$CONFIG_FILE" >"$tmp"
  mv "$tmp" "$CONFIG_FILE"
  if reality_public_key reality-test >/dev/null 2>&1; then
    echo "stale REALITY public key was accepted" >&2
    exit 1
  fi
'

RESTORE="$MOCK/restore"
mkdir -p "$RESTORE"
SBCTL_SING_BOX_BIN="$MOCK/sing-box" \
SBCTL_TESTING=1 \
SBCTL_CONFIG_DIR="$RESTORE/cfg" \
SBCTL_CONFIG_FILE="$RESTORE/cfg/config.json" \
SBCTL_META_FILE="$RESTORE/meta.json" \
SBCTL_TRAFFIC_FILE="$RESTORE/traffic.json" \
SBCTL_CERT_DIR="$RESTORE/certs" \
SBCTL_BACKUP_DIR="$RESTORE/backups" \
SBCTL_LOCK_FILE="$RESTORE/lock" \
bash -c '
  set -Eeuo pipefail
  source ./sbctl.sh
  write_default_config
  meta_set_host backup-tag backup.example
  printf old >"$CERT_DIR/kept.crt"
  printf old >"$CERT_DIR/kept.key"
  traffic_init_file
  tmp=$(temp_file)
  jq ".inbounds.test={protocol:\"anytls\",port:12345,deleted:false,daily:{\"2026-08-24\":4096}}" "$TRAFFIC_FILE" >"$tmp"
  install -m 600 "$tmp" "$TRAFFIC_FILE"; rm -f "$tmp"
  archive="$SBCTL_BACKUP_DIR/test.tar.gz"
  backup_all "$archive"
  meta_set_host backup-tag changed.example
  printf stale >"$CERT_DIR/stale.crt"
  printf stale >"$CERT_DIR/stale.key"
  tmp=$(temp_file); jq ".inbounds.test.daily[\"2026-08-24\"]=1" "$TRAFFIC_FILE" >"$tmp"; install -m 600 "$tmp" "$TRAFFIC_FILE"; rm -f "$tmp"
  confirm(){ return 0; }
  restore_backup "$archive"
  [[ $(jq -r ".inbounds[\"backup-tag\"].host" "$META_FILE") == backup.example ]]
  [[ -f $CERT_DIR/kept.crt && ! -e $CERT_DIR/stale.crt ]]
  [[ $(jq -r ".inbounds.test.daily[\"2026-08-24\"]" "$TRAFFIC_FILE") == 4096 ]]
'

run_generated_case() {
  local name=$1 input=$2 assertion=$3 expected_share=$4 case_dir
  case_dir="$MOCK/$name"
  mkdir -p "$case_dir"
  SBCTL_SING_BOX_BIN="$MOCK/sing-box" \
  SBCTL_CONFIG_DIR="$case_dir/cfg" \
  SBCTL_CONFIG_FILE="$case_dir/cfg/config.json" \
  SBCTL_META_FILE="$case_dir/meta.json" \
  SBCTL_CERT_DIR="$case_dir/certs" \
  SBCTL_LOCK_FILE="$case_dir/lock" \
  TEST_INPUT="$input" TEST_ASSERTION="$assertion" TEST_SHARE="$expected_share" \
  bash -c '
    set -Eeuo pipefail
    source ./sbctl.sh
    detect_local_ips() { printf "IPv4\t127.0.0.1\tlo\n"; }
    add_inbound <<<"$TEST_INPUT"
    tag=$(jq -r .inbounds[0].tag "$CONFIG_FILE")
    jq -e "$TEST_ASSERTION" "$CONFIG_FILE" >/dev/null
    [[ $(jq -r --arg tag "$tag" ".inbounds[\$tag].host" "$META_FILE") == 127.0.0.1 ]]
    share=$(print_share "$tag" "")
    grep -Fq "$TEST_SHARE" <<<"$share"
  '
}

run_generated_case anytls $'1\n1\n\n\n\n1\n24443\n\n\n' \
  '.inbounds[0].type=="anytls" and .inbounds[0].tls.reality.enabled==true' \
  '"type": "anytls"'

run_generated_case socks $'3\n\n1\n24449\nalice\n\n' \
  '.inbounds[0].type=="socks" and .inbounds[0].users[0].username=="alice"' \
  '@127.0.0.1:24449'

run_generated_case http $'4\n\n1\n24450\n\n' \
  '.inbounds[0].type=="http" and (.inbounds[0].users|length)==0' \
  'http://127.0.0.1:24450'

HY="$MOCK/hy2"
mkdir -p "$HY/certs"
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=example.com' \
  -keyout "$HY/certs/example.com.key" -out "$HY/certs/example.com.crt" >/dev/null 2>&1
SBCTL_TESTING=1 \
SBCTL_SING_BOX_BIN="$MOCK/sing-box" \
SBCTL_CONFIG_DIR="$HY/cfg" \
SBCTL_CONFIG_FILE="$HY/cfg/config.json" \
SBCTL_META_FILE="$HY/meta.json" \
SBCTL_CERT_DIR="$HY/certs" \
SBCTL_LOCK_FILE="$HY/lock" \
bash -c '
  set -Eeuo pipefail
  source ./sbctl.sh
  detect_local_ips() { printf "IPv4\t127.0.0.1\tlo\n"; }
  add_inbound <<EOF2
2

1
1
24445




2

EOF2
  tag=$(jq -r .inbounds[0].tag "$CONFIG_FILE")
  jq -e ".inbounds[0].type==\"hysteria2\" and .inbounds[0].tls.enabled==true and .inbounds[0].obfs.type==\"salamander\"" "$CONFIG_FILE" >/dev/null
  share=$(print_share "$tag" "")
  grep -Fq "hysteria2://" <<<"$share"
'

if command -v sing-box >/dev/null 2>&1; then
  REAL=$(mktemp -d)
  trap 'rm -rf "$MOCK" "$REAL"' EXIT
  mkdir -p "$REAL/certs"
  openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=example.com' -keyout "$REAL/certs/example.com.key" -out "$REAL/certs/example.com.crt" >/dev/null 2>&1
  KEYS=$(sing-box generate reality-keypair)
  PRIVATE=$(awk '/PrivateKey/ {print $NF; exit}' <<<"$KEYS" | tr -d '"')
  [[ -n $PRIVATE ]]
  UUID=$(sing-box generate uuid)
  SID=0123abcd
  cat >"$REAL/anytls-reality.json" <<JSON
{"log":{"level":"warn","timestamp":true},"inbounds":[{"type":"anytls","tag":"anytls-in","listen":"::","listen_port":24443,"users":[{"name":"test","password":"test-password"}],"tls":{"enabled":true,"server_name":"www.microsoft.com","reality":{"enabled":true,"handshake":{"server":"www.microsoft.com","server_port":443},"private_key":"$PRIVATE","short_id":["$SID"]}}}],"outbounds":[{"type":"direct","tag":"direct"}],"route":{"final":"direct"}}
JSON
  cat >"$REAL/hy2-tls.json" <<JSON
{"log":{"level":"warn","timestamp":true},"inbounds":[{"type":"hysteria2","tag":"hy2-in","listen":"::","listen_port":24445,"users":[{"name":"test","password":"test-password"}],"obfs":{"type":"salamander","password":"obfs-password"},"tls":{"enabled":true,"server_name":"example.com","certificate_path":"$REAL/certs/example.com.crt","key_path":"$REAL/certs/example.com.key"}}],"outbounds":[{"type":"direct","tag":"direct"}],"route":{"final":"direct"}}
JSON
  for cfg in "$REAL"/*.json; do
    echo "checking $(basename "$cfg")"
    sing-box check -c "$cfg"
  done
fi

echo 'sbctl smoke tests passed.'
