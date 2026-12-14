#!/usr/bin/env bash
set -eu
cd "$(dirname "$0")/.."
curl() { return 1; }
PG_NODE_SOURCE_ONLY=true source ./pg-node.sh
while read -r address proto maintenance expected; do
    actual=$(node_connection_string "$address" "$proto" 62050 "$maintenance" <<EOF
00010203-0405-0607-0809-0a0b0c0d0e0f
101112131415161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f
EOF
)
    [[ "$actual" == "$expected" ]]
done < <(python3 -c 'import json
for row in json.load(open("tests/node-connections.json")): print(*row)')
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
ENV_FILE="$work/.env"
SSL_CERT_FILE="$work/cert"
SSL_KEY_FILE="$work/key"
NODE_IP=203.0.113.10
generate_self_signed_cert_with_addext "IP:$NODE_IP"
printf 'API_KEY= 00010203-0405-0607-0809-0a0b0c0d0e0f\nSERVICE_PORT= 62050\nSERVICE_PROTOCOL= "grpc"\n' > "$ENV_FILE"
service_installed() { return 1; }
exported=$(export_node_connection "$NODE_IP")
[[ "$exported" == pasarguard://* ]]
JOIN_URL=https://example.invalid
JOIN_SECRET=secret
JOIN_STATUS=status
JOIN_ADDRESS=$NODE_IP
curl() { return 60; }
report_join_progress 1
[[ "$(finish_join)" == *"connection-string $NODE_IP"* ]]
curl() { cat >/dev/null; printf 'registered\n302'; }
[[ "$(finish_join)" == *"connection-string $NODE_IP"* ]]
curl() { cat >/dev/null; printf 'registered\n200'; }
[[ "$(finish_join)" == *"Registration received"* ]]

# Exercise the installer dispatch in a temporary instance without host side effects.
APP_DIR=$work/node
DATA_DIR=$work/data
ENV_FILE=$APP_DIR/.env
COMPOSE_FILE=$APP_DIR/docker-compose.yml
SSL_KEY_FILE=$DATA_DIR/certs/ssl_key.pem
SSL_CERT_FILE=$DATA_DIR/certs/ssl_cert.pem
AUTO_CONFIRM=true
check_running_as_root() { :; }
print_script_execution_header() { :; }
detect_os() { :; }
install_package() { :; }
install_docker() { :; }
ensure_docker_compose() { :; }
install_yq() { :; }
detect_compose() { :; }
validate_node_version() { return 0; }
install_node_script() { :; }
install_completion() { :; }
up_node() { :; }
docker() { echo running; }
show_node_logs() { :; }
install_service_command() { exit 1; }
install_node() {
    mkdir -p "$APP_DIR" "$DATA_DIR/certs"
    gen_self_signed_cert
    printf 'API_KEY= 00010203-0405-0607-0809-0a0b0c0d0e0f\nSERVICE_PORT= %s\nSERVICE_PROTOCOL= "rest"\n' "$INSTALL_SERVICE_PORT" >"$ENV_FILE"
}
curl() {
    local auth
    IFS= read -r auth <&3
    [[ "$*" != *"test-secret"* && "$*" == *"--proto =https"* ]] || exit 1
    if [[ "$*" == */progress ]]; then
        [[ "$auth" == "Authorization: Bearer test-status" ]] || exit 1
        return 60
    fi
    [[ "$auth" == "Authorization: Bearer test-secret" ]] || exit 1
    cat > "$work/submitted"
    printf 'registered\n200'
}
run_join() {
    pg_node_main install --enroll node.example.org --self-signed --service-port 63001 --use-rest --no-install-service --san-entries DNS:node.example.org <<EOF
https://panel.example.org/api/node-enrollments/abc
test-secret
test-status
EOF
}
if (docker() { echo restarting; }; run_join) >"$work/log" 2>&1; then exit 1; fi
[[ ! -e "$work/submitted" ]]
rm -rf "$APP_DIR" "$DATA_DIR"
run_join >"$work/log"
grep -q 'Registration received' "$work/log"
grep -q '^pasarguard://' "$work/submitted"
! grep -Eq 'test-secret|pasarguard://|00010203-' "$work/log"
openssl x509 -in "$SSL_CERT_FILE" -noout -checkhost node.example.org |grep -q 'does match'
before=$(sha256sum "$SSL_KEY_FILE")
if (run_join) >/dev/null 2>&1; then exit 1; fi
[[ "$(sha256sum "$SSL_KEY_FILE")" == "$before" ]]
