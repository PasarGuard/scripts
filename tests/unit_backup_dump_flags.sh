#!/usr/bin/env bash
# =============================================================================
# unit_backup_dump_flags.sh - SQL dump invocations used by `pasarguard backup`
# must never lock tables: every mysqldump / mariadb-dump exec carries
# --single-transaction across both MySQL and MariaDB runtime paths.
# =============================================================================
set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

export APP_TMP_DIR="$WORK_DIR/tmp"
export APP_NAME="pasarguard-dump-flags-unit"
export APP_DIR="$WORK_DIR/app"
export DATA_DIR="$WORK_DIR/data"
mkdir -p "$APP_TMP_DIR" "$APP_DIR"

# A fake docker CLI: records every exec call so the test can assert on the
# exact dump utility and flags used across mysqldump and mariadb-dump paths.
FAKE_DOCKER_DIR="$WORK_DIR/fake-docker"
export FAKE_DOCKER_DIR
mkdir -p "$WORK_DIR/bin" "$FAKE_DOCKER_DIR"
: >"$FAKE_DOCKER_DIR/calls.log"
cat >"$WORK_DIR/bin/docker" <<'FAKE'
#!/usr/bin/env bash
d="${FAKE_DOCKER_DIR:?}"
printf '%s\n' "$*" >>"$d/calls.log"
case "$*" in
    compose*" version"*) printf 'Docker Compose version v2.0.0\n' ;;
    compose*" config --services"*) printf 'pasarguard\n' ;;
    compose*" ps -q "*|"compose ps -q "*) printf 'cid\n' ;;
    compose*" ps -a -q "*) printf 'cid-%s\n' "${@: -1}" ;;
    "inspect --format {{.Image}} cid-"*) printf 'sha256:%s\n' "$(printf '1%.0s' {1..64})" ;;
    "image inspect --format"*) printf 'example/%s@sha256:%s\n' "svc" "$(printf '2%.0s' {1..64})" ;;
    ps*) printf 'cid\n' ;;
    exec*"mariadb-dump --version"*)
        if [ "${FAKE_MARIADB_PROBE_OK:-0}" = "1" ]; then
            printf 'mariadb-dump Ver 10.19\n'
            exit 0
        fi
        exit 1
        ;;
    exec*"SHOW DATABASES;"*)
        printf 'Database\npasarguard\n'
        exit 0
        ;;
    exec*) exit 0 ;;
    *) exit 1 ;;
esac
FAKE
chmod 755 "$WORK_DIR/bin/docker"
export PATH="$WORK_DIR/bin:$PATH"

curl() { echo ""; return 0; }
export -f curl

export PASARGUARD_SOURCE_ONLY="true"
# shellcheck source=pasarguard.sh
source "$ROOT_DIR/pasarguard.sh"
set +e
set -uo pipefail
# shellcheck disable=SC2034 # read by the dump helpers under test
COMPOSE="docker compose"

PASS=0
FAIL=0
pass() { echo "✓ $1"; PASS=$((PASS + 1)); }
fail() { echo "✗ $1"; FAIL=$((FAIL + 1)); }
assert_true() { local l="$1"; shift; if "$@"; then pass "$l"; else fail "$l"; fi; }
assert_eq() {
    local actual="$1" expected="$2" label="$3"
    if [ "$actual" = "$expected" ]; then pass "$label"; else fail "$label (expected='$expected' got='$actual')"; fi
}

run_backup_case() {
    local name="$1" probe_ok="$2" env_body="$3"
    local stage="$WORK_DIR/stage-$name"
    rm -rf "$APP_DIR/backup"
    mkdir -p "$stage"
    printf '%s\n' "$env_body" >"$APP_DIR/.env"
    : >"$FAKE_DOCKER_DIR/calls.log"
    (unset MYSQL_ROOT_PASSWORD; FAKE_MARIADB_PROBE_OK="$probe_ok" backup_command backup "$stage") \
        >"$WORK_DIR/$name.out" 2>"$WORK_DIR/$name.err" || true
}

echo "=== unit_backup_dump_flags.sh ==="

# -----------------------------------------------------------------------
# 1. Static check: every mysqldump / mariadb-dump exec site carries --single-transaction
# -----------------------------------------------------------------------
dump_sites="$(grep -nE 'docker exec .*("\$dump_cmd"|mysqldump|mariadb-dump) -u' "$ROOT_DIR/lib/pasarguard-backup.sh")"
total_sites="$(printf '%s\n' "$dump_sites" | grep -c .)"
flagged_sites="$(printf '%s\n' "$dump_sites" | grep -c -- '--single-transaction')"
assert_true "dump flags: found at least 7 mysqldump/mariadb-dump exec sites (found $total_sites)" test "$total_sites" -ge 7
assert_eq "$flagged_sites" "$total_sites" "dump flags: all $total_sites dump exec sites carry --single-transaction"

# -----------------------------------------------------------------------
# 2. Runtime check: MySQL root --databases path invokes mysqldump with --single-transaction
# -----------------------------------------------------------------------
run_backup_case "mysql-root" 0 $'SQLALCHEMY_DATABASE_URL=mysql+pymysql://pasarguard:pw@127.0.0.1:3306/pasarguard\nMYSQL_ROOT_PASSWORD=rootpw'
assert_true \
    "dump flags: MySQL root path invokes mysqldump --databases with --single-transaction" \
    grep -qE 'mysqldump -u root --databases pasarguard --single-transaction' "$FAKE_DOCKER_DIR/calls.log"

# -----------------------------------------------------------------------
# 3. Runtime check: MySQL app-user path (no root password) invokes mysqldump with --single-transaction
# -----------------------------------------------------------------------
run_backup_case "mysql-app" 0 $'SQLALCHEMY_DATABASE_URL=mysql+pymysql://pasarguard:pw@127.0.0.1:3306/pasarguard\nMYSQL_ROOT_PASSWORD='
assert_true \
    "dump flags: MySQL app-user path invokes mysqldump with --single-transaction" \
    grep -qE 'mysqldump -u pasarguard pasarguard --single-transaction' "$FAKE_DOCKER_DIR/calls.log"

# -----------------------------------------------------------------------
# 4. Runtime check: MariaDB container under mysql URL invokes mariadb-dump with --single-transaction
# -----------------------------------------------------------------------
run_backup_case "mariadb-probe" 1 $'SQLALCHEMY_DATABASE_URL=mysql+pymysql://pasarguard:pw@127.0.0.1:3306/pasarguard\nMYSQL_ROOT_PASSWORD=rootpw'
assert_true \
    "dump flags: MariaDB probe path invokes mariadb-dump --databases with --single-transaction" \
    grep -qE 'mariadb-dump -u root --databases pasarguard --single-transaction' "$FAKE_DOCKER_DIR/calls.log"

# -----------------------------------------------------------------------
# 5. Runtime check: direct MariaDB URL invokes mariadb-dump --all-databases with --single-transaction
# -----------------------------------------------------------------------
run_backup_case "mariadb-direct" 1 $'SQLALCHEMY_DATABASE_URL=mariadb+pymysql://pasarguard:pw@127.0.0.1:3306/pasarguard\nMYSQL_ROOT_PASSWORD=rootpw'
assert_true \
    "dump flags: direct MariaDB path invokes mariadb-dump --all-databases with --single-transaction" \
    grep -qE 'mariadb-dump -u root --all-databases .*--single-transaction' "$FAKE_DOCKER_DIR/calls.log"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ] || exit 1
