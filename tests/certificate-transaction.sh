#!/usr/bin/env bash

set -Eeuo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TEST_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/sbctl-cert-transaction.XXXXXX")
cleanup() { rm -rf "$TEST_ROOT"; }
trap cleanup EXIT

export SBCTL_TESTING=1
export SBCTL_CONFIG_DIR="$TEST_ROOT/config"
export SBCTL_META_FILE="$TEST_ROOT/meta.json"
export SBCTL_CERT_DIR="$TEST_ROOT/certs"
export SBCTL_TMP_DIR="$TEST_ROOT/tmp"
export SBCTL_CERTBOT_CONFIG_DIR="$TEST_ROOT/letsencrypt"

mkdir -p "$SBCTL_CONFIG_DIR" "$SBCTL_CERT_DIR" "$SBCTL_TMP_DIR"
printf '%s\n' '{"schema":2,"inbounds":{},"certificates":{"example.com":{"source":"old"}},"managedResources":{},"migrations":{}}' >"$SBCTL_META_FILE"
printf 'old certificate\n' >"$SBCTL_CERT_DIR/example.com.crt"
printf 'old key\n' >"$SBCTL_CERT_DIR/example.com.key"

grep -Fq 'apk) install_packages python3 py3-pip py3-virtualenv' "$ROOT/src/certificate/certbot.sh"

source "$ROOT/sbctl.sh"
trap - ERR

ensure_dependencies() { :; }
test_http_webroot() (
  local CERTBOT_BIN webroot_dir="$TEST_ROOT/www with spaces" expected_id expected_subject_args
  mkdir -p "$webroot_dir" "$CERT_DIR"
  CERTBOT_BIN=$(type -P true)
  ensure_certbot_environment() { touch "$TEST_ROOT/webroot-prepared"; }
  setup_certbot_renewal_timer() { :; }
  detect_port80_owner() { touch "$TEST_ROOT/webroot-port-checked"; printf other; }
  service_stop() { exit 1; }
  service_is_active() { return 1; }
  sync_managed_certificate() { printf -v "$3" '%s' 0; }
  restart_sing_box_if_certificate_changed() { [[ $1 == 0 ]]; }
  certbot_cmd() {
    local IFS=' '
    case $1 in
      certonly)
        [[ $2 == --webroot && $3 == --webroot-path && $4 == "$webroot_dir" ]] || exit 1
        [[ $* == *"--cert-name $expected_id"* && $* == *"$expected_subject_args" ]] || exit 1
        ;;
      renew)
        [[ $# == 4 && $2 == --cert-name && $3 == "$expected_id" && $4 == --quiet ]] || exit 1
        touch "$TEST_ROOT/webroot-renewed"
        ;;
      *) exit 1;;
    esac
  }

  if issue_certificate webroot.example owner@example.com <<<4; then exit 1; fi
  [[ ! -e $TEST_ROOT/webroot-prepared ]]

  expected_id=webroot.example
  expected_subject_args='-d webroot.example'
  issue_certificate "$expected_id" owner@example.com <<<"$(
    printf '4\nrelative/path\n%s\n' "$webroot_dir"
  )"
  [[ $(meta_cert_get_field "$expected_id" validation) == http-webroot ]]
  [[ $(meta_cert_auto_renew_certs) == "$expected_id" ]]
  renew_managed_certificates
  [[ -f $TEST_ROOT/webroot-renewed ]]
  rm "$TEST_ROOT/webroot-renewed"

  expected_id=$(certificate_identifier_for_subject '2001:db8::1')
  expected_subject_args='--preferred-profile shortlived --ip-address 2001:db8::1'
  issue_certificate '2001:db8::1' owner@example.com <<<"$(printf '2\n%s\n' "$webroot_dir")"
  [[ $(meta_cert_get_field "$expected_id" validation) == http-webroot ]]
  renew_certificate_command "$expected_id"
  [[ -f $TEST_ROOT/webroot-renewed && ! -e $TEST_ROOT/webroot-port-checked ]]

  _issue_ip_certificate() { [[ $1 == 192.0.2.1 && $2 == owner@example.com ]]; }
  issue_certificate 192.0.2.1 owner@example.com </dev/null
  [[ $(meta_cert_get_field "$(certificate_identifier_for_subject 192.0.2.1)" validation) == http-standalone ]]
)
META_FILE="$TEST_ROOT/webroot-meta.json" CERT_DIR="$TEST_ROOT/webroot-certs" test_http_webroot

validate_certificate_pair() { :; }
certificate_server_names() { printf 'example.com\n'; }
replace_certificate_pair() {
  printf 'new certificate\n' >"$3"
  printf 'new key\n' >"$4"
  printf -v "$5" '%s' 1
}
meta_cert_set() { return 1; }
if import_certificate example.com ignored.crt ignored.key; then
  printf 'metadata failure unexpectedly succeeded\n' >&2
  exit 1
fi
[[ $(<"$SBCTL_CERT_DIR/example.com.crt") == 'old certificate' ]]
[[ $(<"$SBCTL_CERT_DIR/example.com.key") == 'old key' ]]
[[ $(jq -r '.certificates["example.com"].source' "$SBCTL_META_FILE") == old ]]

chmod 640 "$SBCTL_CERT_DIR/example.com.crt" "$SBCTL_CERT_DIR/example.com.key"
snapshot=''
certificate_transaction_snapshot snapshot "$SBCTL_CERT_DIR/example.com.crt" "$SBCTL_CERT_DIR/example.com.key"
printf 'new certificate\n' >"$SBCTL_CERT_DIR/example.com.crt"
printf 'new key\n' >"$SBCTL_CERT_DIR/example.com.key"
printf '%s\n' '{"schema":2,"inbounds":{},"certificates":{"example.com":{"source":"new"}},"managedResources":{},"migrations":{}}' >"$SBCTL_META_FILE"
certificate_transaction_rollback "$snapshot" "$SBCTL_CERT_DIR/example.com.crt" "$SBCTL_CERT_DIR/example.com.key"
[[ $(<"$SBCTL_CERT_DIR/example.com.crt") == 'old certificate' ]]
[[ $(<"$SBCTL_CERT_DIR/example.com.key") == 'old key' ]]
[[ $(jq -r '.certificates["example.com"].source' "$SBCTL_META_FILE") == old ]]
[[ $(stat -c %a "$SBCTL_CERT_DIR/example.com.crt") == 640 && $(stat -c %a "$SBCTL_CERT_DIR/example.com.key") == 640 ]]

rm -f "$SBCTL_CERT_DIR/example.com.crt" "$SBCTL_CERT_DIR/example.com.key" "$SBCTL_META_FILE"
snapshot=''
certificate_transaction_snapshot snapshot "$SBCTL_CERT_DIR/example.com.crt" "$SBCTL_CERT_DIR/example.com.key"
printf 'new certificate\n' >"$SBCTL_CERT_DIR/example.com.crt"
printf 'new key\n' >"$SBCTL_CERT_DIR/example.com.key"
printf '%s\n' '{"schema":2,"inbounds":{},"certificates":{},"managedResources":{},"migrations":{}}' >"$SBCTL_META_FILE"
certificate_transaction_rollback "$snapshot" "$SBCTL_CERT_DIR/example.com.crt" "$SBCTL_CERT_DIR/example.com.key"
[[ ! -e $SBCTL_CERT_DIR/example.com.crt ]]
[[ ! -e $SBCTL_CERT_DIR/example.com.key ]]
[[ ! -e $SBCTL_META_FILE ]]

# An unavailable Certbot or a no-op renewal must leave the service running.
# A failed post-hook must remain visible to the outer recovery trap.
meta_cert_exists() { :; }
meta_cert_get_field() { case $2 in certName) printf example.com;; validation) printf http-standalone;; esac; }
detect_port80_owner() { printf sing-box; }
init_system() { printf systemd; }
active=1
service_is_active() { [[ $active == 1 ]]; }
service_stop() { printf 'stop\n' >>"$TEST_ROOT/actions"; active=0; }
service_start() {
  printf 'start\n' >>"$TEST_ROOT/actions"
  [[ ${START_FAIL:-0} == 0 ]] || return 1
  active=1
}
CERTBOT_BIN="$TEST_ROOT/missing-certbot"
CERT_STOPPED_SERVICE=0
if renew_one_certificate example.com; then exit 1; fi
[[ ! -e $TEST_ROOT/actions && $CERT_STOPPED_SERVICE == 0 ]]

CERTBOT_BIN="$TEST_ROOT/certbot"
touch "$CERTBOT_BIN"
chmod +x "$CERTBOT_BIN"
sync_managed_certificate() { printf -v "$3" '%s' 0; }
certbot_cmd() {
  [[ $# == 8 && $1 == renew && $2 == --cert-name && $3 == example.com && $4 == --quiet &&
    $5 == --pre-hook && $6 == "systemctl stop '$SERVICE_NAME'" &&
    $7 == --post-hook && $8 == "systemctl start '$SERVICE_NAME'" ]] || exit 1
}
result=''
renew_one_certificate example.com result
[[ $result == unchanged && ! -e $TEST_ROOT/actions && $CERT_STOPPED_SERVICE == 0 ]]

certbot_cmd() { service_stop; return 1; }
if renew_one_certificate example.com; then exit 1; fi
[[ $(<"$TEST_ROOT/actions") == $'stop\nstart' && $active == 1 && $CERT_STOPPED_SERVICE == 0 ]]
START_FAIL=1
if renew_one_certificate example.com; then exit 1; fi
[[ $CERT_STOPPED_SERVICE == 1 ]]
START_FAIL=0
cleanup_action_on_exit

certificate_server_names() { printf '%s\n' '*.example.com'; }
chosen_sni=''
prompt_certificate_server_name chosen_sni ignored.crt <<'INPUT'
wrong.test
deep.node.example.com
node.EXAMPLE.com
INPUT
[[ $chosen_sni == node.EXAMPLE.com ]]

printf 'certificate transactions restore certificate pairs and metadata\n'
