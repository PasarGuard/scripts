#!/usr/bin/env bash
set -eu
cd "$(dirname "$0")/.."
repo=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Relocate the installed CLI and helpers so tests can use the real copy logic.
mkdir -p "$work/bin"
sed -e "s|/usr/local/bin/|$work/bin/|g" \
    -e "s|/usr/local/lib/pasarguard-scripts/lib|$work/lib|g" pg-node.sh >"$work/pg-node.sh"
curl() { return 1; }
PG_NODE_SCRIPT_DIR=$repo PG_NODE_SOURCE_ONLY=true source "$work/pg-node.sh"
while read -r address proto maintenance expected; do
    actual=$(node_connection_string "$address" "$proto" 62050 "$maintenance" <<EOF
00010203-0405-0607-0809-0a0b0c0d0e0f
101112131415161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f
EOF
)
    [[ "$actual" == "$expected" ]]
done < <(python3 -c 'import json
for row in json.load(open("tests/node-connections.json")): print(*row)')
ENV_FILE="$work/.env"
SSL_CERT_FILE="$work/cert"
SSL_KEY_FILE="$work/key"
NODE_IP=203.0.113.10
generate_self_signed_cert_with_addext "IP:$NODE_IP"
printf 'API_KEY= 00010203-0405-0607-0809-0a0b0c0d0e0f\nSERVICE_PORT= 62050\nSERVICE_PROTOCOL= "grpc"\n' > "$ENV_FILE"
service_installed() { return 1; }
exported=$(export_node_connection "$NODE_IP")
[[ "$exported" == pasarguard://* ]]
# A path that exists only inside the container falls back to the certificate on the host.
echo 'SSL_CERT_FILE= /only/in/the/container/ssl_cert.pem' >>"$ENV_FILE"
[[ "$(export_node_connection "$NODE_IP")" == "$exported" ]]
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
APP_NAME=edge1
ENROLL_LOCK_DIR=$work
ENROLL_LOCK_WAIT=0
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
detect_compose() { COMPOSE='docker compose'; }
validate_node_version() { return 0; }
install_completion() { :; }
up_node() { :; }
docker() {
    if [[ "$*" == "compose -f $COMPOSE_FILE -p edge1 ps -aq" ]]; then
        # The real one fails when the current folder is gone.
        /bin/pwd >/dev/null 2>&1 || return 1
        echo "${leftover:-}"
        return
    fi
    [[ "$*" == "compose -f $COMPOSE_FILE -p edge1 ps -q --status running node" ]] || return 1
    if [[ "${node_running:-true}" == true ]]; then echo container-id; fi
}
show_node_logs() { :; }
install_service_command() { exit 1; }
install_node() {
    mkdir -p "$APP_DIR" "$DATA_DIR/certs"
    gen_self_signed_cert
    printf 'API_KEY= 00010203-0405-0607-0809-0a0b0c0d0e0f\nSERVICE_PORT= %s\nSERVICE_PROTOCOL= "rest"\n' "$INSTALL_SERVICE_PORT" >"$ENV_FILE"
}
curl() {
    if [[ "$*" == *github.com/PasarGuard/scripts/raw/* ]]; then
        local url=${@: -3:1} file=${@: -1}
        [[ "$url" == "https://github.com/PasarGuard/scripts/raw/$ENROLLMENT_SCRIPTS_REF/lib/"* ]] || return 1
        cp "$repo/lib/${url##*/}" "$file"
        return
    fi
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
    ENROLLING=true pg_node_main install --enroll "$1" --self-signed --service-port 63001 --use-rest --no-install-service "${@:2}" <<EOF
https://panel.example.org/api/node-enrollments/abc
test-secret
test-status
EOF
}
if (node_running=false run_join node.example.org) >"$work/log" 2>&1; then exit 1; fi
grep -q 'Node startup failed' "$work/log"
[[ ! -e "$work/submitted" ]]
rm -rf "$APP_DIR" "$DATA_DIR" "$work/lib" "$work/bin/edge1"
(run_join node.example.org) >"$work/log" 2>&1
grep -q 'Registration received' "$work/log"
grep -q '^pasarguard://' "$work/submitted"
if grep -Eq 'test-secret|pasarguard://|00010203-' "$work/log"; then exit 1; fi
openssl x509 -in "$SSL_CERT_FILE" -noout -ext subjectAltName | grep -Fq 'DNS:node.example.org'
installed_export=$(
    id() { echo 0; }
    systemctl() { return 1; }
    export -f id systemctl
    APP_DIR=$APP_DIR DATA_DIR=$DATA_DIR "$work/bin/edge1" connection-string node.example.org
)
[[ "$installed_export" == "$(<"$work/submitted")" ]]
before=$(sha256sum "$SSL_KEY_FILE")
if (run_join node.example.org) >/dev/null 2>&1; then exit 1; fi
[[ "$(sha256sum "$SSL_KEY_FILE")" == "$before" ]]

rm -rf "$APP_DIR" "$DATA_DIR"
(run_join 2001:db8::1 --san-entries alternate.example.org) >"$work/log" 2>&1
san=$(openssl x509 -in "$SSL_CERT_FILE" -noout -ext subjectAltName)
grep -Fq 'IP Address:2001:DB8:0:0:0:0:0:1' <<<"$san"
grep -Fq 'DNS:alternate.example.org' <<<"$san"

# Source the installed copy and exercise the real enrollment self-copy guard.
(
    set -- install --enroll node.example.org
    APP_DIR=$work/fresh-app DATA_DIR=$work/fresh-data PG_NODE_SOURCE_ONLY=true source "$work/bin/edge1"
    APP_NAME=edge1
    install_node_script
)

# The certificate and the exporter must agree on mixed IPv6 notation.
rm -rf "$APP_DIR" "$DATA_DIR"
(run_join 2001:db8:0:0:0:0:192.0.2.1) >"$work/log" 2>&1
openssl x509 -in "$SSL_CERT_FILE" -noout -ext subjectAltName | grep -Fq 'IP Address:2001:DB8:0:0:0:0:C000:201'

# A bad address must not leave files that block a corrected retry.
rm -rf "$APP_DIR" "$DATA_DIR"
for bad in bad..example.org 999.1.1.1 'a b'; do
    if (run_join "$bad") >/dev/null 2>&1; then exit 1; fi
    [[ ! -e "$APP_DIR" && ! -e "$DATA_DIR" ]]
done

# A key the connection string cannot carry is refused before any file is created.
if (run_join node.example.org --api-key 00010203-0405-0607-0809-0A0B0C0D0E0F) >"$work/log" 2>&1; then exit 1; fi
grep -q 'canonical lowercase UUID' "$work/log"
[[ ! -e "$APP_DIR" && ! -e "$DATA_DIR" ]]

# A name longer than a certificate CN still installs, with the full name in the SAN.
long=$(printf 'a%.0s' {1..60}).example.org
(run_join "$long") >"$work/log" 2>&1
openssl x509 -in "$SSL_CERT_FILE" -noout -ext subjectAltName | grep -Fq "DNS:$long"
rm -rf "$APP_DIR" "$DATA_DIR"

# An interrupted installation removes its files, and a retry works.
if (eval "real_$(declare -f install_node)"; install_node() { real_install_node "$@"; exit 1; }; run_join node.example.org) >"$work/log" 2>&1; then exit 1; fi
grep -q 'did not finish' "$work/log"
[[ ! -e "$APP_DIR" && ! -e "$DATA_DIR" ]]
(run_join node.example.org) >"$work/log" 2>&1
rm -rf "$APP_DIR" "$DATA_DIR"

# A second enrollment of the same instance neither starts nor removes the files of the first.
(
    exec 8>"$work/pg-node-enroll.lock"
    flock -n 8
    if (run_join node.example.org) >"$work/log" 2>&1; then exit 1; fi
)
grep -q 'Another enrollment' "$work/log"
if grep -q 'did not finish' "$work/log"; then exit 1; fi

# Without flock nothing is created.
if (command() { [[ "$*" != "-v flock" ]] && builtin command "$@"; }; run_join node.example.org) >"$work/log" 2>&1; then exit 1; fi
grep -q 'needs flock' "$work/log"
[[ ! -e "$APP_DIR" && ! -e "$DATA_DIR" ]]

# A certificate that was there before is refused and kept.
mkdir -p "${SSL_CERT_FILE%/*}"
echo existing >"$SSL_CERT_FILE"
if (run_join node.example.org) >"$work/log" 2>&1; then exit 1; fi
grep -q 'Existing installation' "$work/log"
grep -q '^  edge1 connection-string node.example.org$' "$work/log"
[[ "$(<"$SSL_CERT_FILE")" == existing ]]
rm -f "$SSL_CERT_FILE"

# A failed image download can be retried; a partly started node keeps its files.
rm -rf "$APP_DIR" "$DATA_DIR" "$work/bin/edge1"
if (up_node() { : >"$COMPOSE_FILE"; exit 1; }; run_join node.example.org) >"$work/log" 2>&1; then exit 1; fi
grep -q 'run the command again' "$work/log"
[[ ! -e "$APP_DIR" && ! -e "$DATA_DIR" && ! -e "$work/bin/edge1" ]]
if (leftover=id; up_node() { : >"$COMPOSE_FILE"; exit 1; }; run_join node.example.org) >"$work/log" 2>&1; then exit 1; fi
grep -q 'edge1 connection-string node.example.org' "$work/log"
[[ -e "$ENV_FILE" && -e "$SSL_KEY_FILE" ]]
rm -rf "$APP_DIR" "$DATA_DIR" "$work/bin/edge1"

# A dropped SSH session: the install command removes the current folder and nothing can be printed.
# errexit is ignored inside "if", so check the exit code separately.
mkdir "$work/gone"
set +e
(
    set -e
    cd "$work/gone"
    up_node() { : >"$COMPOSE_FILE"; rmdir "$work/gone"; exit 1; }
    run_join node.example.org
) >/dev/null 2>/dev/full
status=$?
set -e
[[ "$status" != 0 ]]
[[ ! -e "$APP_DIR" && ! -e "$DATA_DIR" && ! -e "$work/bin/edge1" ]]

# Without a terminal the service is installed by default, and its startup is checked.
join_default_service() (
    unset INSTALL_SERVICE_CHOICE
    install_service_command() { set_service_paths; echo service-installed; }
    systemctl() { [[ "$service_active" == true ]]; }
    ENROLLING=true pg_node_main install --enroll node.example.org --self-signed --service-port 63001 --use-rest --san-entries DNS:node.example.org <<EOF
https://panel.example.org/api/node-enrollments/abc
test-secret
test-status
EOF
)
rm -f "$work/submitted"
if service_active=false join_default_service >"$work/log" 2>&1; then exit 1; fi
grep -q service-installed "$work/log"
grep -q 'Node startup failed' "$work/log"
[[ ! -e "$work/submitted" ]]
# The service exists now, so its files stay even though no container was found.
[[ -e "$ENV_FILE" && -e "$SSL_KEY_FILE" ]]
rm -rf "$APP_DIR" "$DATA_DIR"

# A normal installation prints the same string, and a problem with it never fails the installation.
plain_install() (
    unset JOIN_ADDRESS JOIN_URL JOIN_SECRET JOIN_STATUS
    ENROLLING=false NODE_IP_V4=203.0.113.10 SERVICE_PORT=63001 API_KEY=00010203-0405-0607-0809-0a0b0c0d0e0f
    install_node_script() { :; }
    pg_node_main install --self-signed --service-port 63001 --use-rest --no-install-service
)
NODE_IP=203.0.113.10 plain_install >"$work/log" 2>&1
grep -Fxq "$(export_node_connection 203.0.113.10)" "$work/log"
grep -q 'BEGIN CERTIFICATE' "$work/log"
rm -rf "$APP_DIR" "$DATA_DIR"
# Without a detected public address there is nothing useful to encode.
NODE_IP=127.0.0.1 plain_install >"$work/log" 2>&1
grep -q 'edge1 connection-string ADDRESS' "$work/log"
if grep -q 'pasarguard://' "$work/log"; then exit 1; fi
rm -rf "$APP_DIR" "$DATA_DIR"
(export_node_connection() { return 1; }; NODE_IP=203.0.113.10 plain_install) >"$work/log" 2>&1
grep -q 'edge1 connection-string ADDRESS' "$work/log"
rm -rf "$APP_DIR" "$DATA_DIR"

# The early refusal must look at the selected instance, not the default one.
mkdir -p "$work/opt/pg-node" "$work/early"
sed -e "s|/opt/|$work/opt/|g" -e "s|/var/lib/|$work/var/|g" \
    -e "s|/usr/local/lib/pasarguard-scripts/lib|$work/nolib|g" pg-node.sh >"$work/early/pg-node.sh"
early_run() { (unset APP_DIR DATA_DIR; curl() { return 1; }; export -f curl; bash "$work/early/pg-node.sh" "$@" 2>&1 || true); }
early_run install --enroll node.example.org | grep -q 'Existing installation'
early_run install --enroll node.example.org | grep -q '^  pg-node connection-string node.example.org$'
early_run --name edge2 install --enroll node.example.org | grep -q 'Could not load'
early_run --name=edge2 install --enroll node.example.org | grep -q 'Could not load'
