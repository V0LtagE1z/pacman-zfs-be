#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/common.sh
source "$ROOT/lib/common.sh"

tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT

fail() {
    printf 'FAIL %s\n' "$*" >&2
    exit 1
}

: > "$tmp/defaults.conf"
chmod 0600 "$tmp/defaults.conf"
pacman_zfs_be_load_config "$tmp/defaults.conf" || fail "default configuration rejected"
[[ "$ROOT_PARENT" == "zroot/ROOT" ]] || fail "default ROOT_PARENT is incorrect"
[[ "$BE_STATE_DIR" == "/var/lib/pacman-zfs-be" ]] || fail "default BE_STATE_DIR is incorrect"
[[ "$REPORT_BASE" == "/var/log/zfs-pacman" ]] || fail "default REPORT_BASE is incorrect"
[[ "$KEEP_BES" == 10 && "$KEEP_POST" == 10 ]] || fail "default BE retention is incorrect"
[[ "$KEEP_WEEKLY" == 1 && "$KEEP_MONTHLY" == 1 ]] || fail "default periodic retention is incorrect"
[[ "$ZBM_INTEGRATION" == true ]] || fail "default ZBM_INTEGRATION is incorrect"
[[ "$PACMAN_DB_LOCK_FILE" == "/var/lib/pacman/db.lck" ]] || fail "default PACMAN_DB_LOCK_FILE is incorrect"

cat > "$tmp/valid.conf" <<'EOF'
ROOT_PARENT="tank/ROOT"
BE_STATE_DIR="/var/lib/custom-zfs-be"
REPORT_BASE="/var/log/custom-zfs-audit"
KEEP_BES=12
KEEP_POST=8
KEEP_WEEKLY=2
KEEP_MONTHLY=3
ZBM_INTEGRATION=false
PACMAN_BIN="/opt/pacman/bin/pacman"
PACMAN_CONF_BIN="/opt/pacman/bin/pacman-conf"
PACMAN_DB_LOCK_FILE="/opt/pacman/var/db.lck"
PACMAN_ZFS_PACKAGE_REPORT_BIN="/usr/local/bin/pacman-zfs-package-report"
EOF
chmod 0600 "$tmp/valid.conf"

pacman_zfs_be_load_config "$tmp/valid.conf" || fail "valid configuration rejected"
[[ "$ROOT_PARENT" == "tank/ROOT" ]] || fail "ROOT_PARENT override not loaded"
[[ "$KEEP_BES" == 12 && "$KEEP_POST" == 8 ]] || fail "BE retention overrides not loaded"
[[ "$KEEP_WEEKLY" == 2 && "$KEEP_MONTHLY" == 3 ]] || fail "periodic retention overrides not loaded"
[[ "$ZBM_INTEGRATION" == false ]] || fail "ZBM toggle not loaded"
[[ "$PACMAN_BIN" == "/opt/pacman/bin/pacman" ]] || fail "PACMAN_BIN override not loaded"
[[ "$PACMAN_DB_LOCK_FILE" == "/opt/pacman/var/db.lck" ]] || fail "PACMAN_DB_LOCK_FILE override not loaded"

ln -s "$tmp/valid.conf" "$tmp/symlink.conf"
if pacman_zfs_be_load_config "$tmp/symlink.conf" >/dev/null 2>&1; then
    fail "symbolic-link configuration was accepted"
fi

chmod 0664 "$tmp/valid.conf"
if pacman_zfs_be_load_config "$tmp/valid.conf" >/dev/null 2>&1; then
    fail "group-writable configuration was accepted"
fi
chmod 0600 "$tmp/valid.conf"

cat > "$tmp/invalid-dataset.conf" <<'EOF'
ROOT_PARENT="../unsafe"
EOF
chmod 0600 "$tmp/invalid-dataset.conf"
if pacman_zfs_be_load_config "$tmp/invalid-dataset.conf" >/dev/null 2>&1; then
    fail "invalid ROOT_PARENT accepted"
fi

cat > "$tmp/invalid-count.conf" <<'EOF'
KEEP_BES=0
EOF
chmod 0600 "$tmp/invalid-count.conf"
if pacman_zfs_be_load_config "$tmp/invalid-count.conf" >/dev/null 2>&1; then
    fail "zero retention count accepted"
fi

cat > "$tmp/invalid-toggle.conf" <<'EOF'
ZBM_INTEGRATION=yes
EOF
chmod 0600 "$tmp/invalid-toggle.conf"
if pacman_zfs_be_load_config "$tmp/invalid-toggle.conf" >/dev/null 2>&1; then
    fail "invalid ZBM_INTEGRATION accepted"
fi

cat > "$tmp/invalid-path.conf" <<'EOF'
REPORT_BASE="relative/path"
EOF
chmod 0600 "$tmp/invalid-path.conf"
if pacman_zfs_be_load_config "$tmp/invalid-path.conf" >/dev/null 2>&1; then
    fail "relative REPORT_BASE accepted"
fi

cat > "$tmp/invalid-pacman-lock.conf" <<'EOF'
PACMAN_DB_LOCK_FILE="relative/db.lck"
EOF
chmod 0600 "$tmp/invalid-pacman-lock.conf"
if pacman_zfs_be_load_config "$tmp/invalid-pacman-lock.conf" >/dev/null 2>&1; then
    fail "relative PACMAN_DB_LOCK_FILE accepted"
fi

cat > "$tmp/shared-state.conf" <<'EOF'
BE_STATE_DIR="/var/lib"
EOF
chmod 0600 "$tmp/shared-state.conf"
if pacman_zfs_be_load_config "$tmp/shared-state.conf" >/dev/null 2>&1; then
    fail "shared /var/lib directory accepted as BE_STATE_DIR"
fi

cat > "$tmp/shared-report.conf" <<'EOF'
REPORT_BASE="/var/log"
EOF
chmod 0600 "$tmp/shared-report.conf"
if pacman_zfs_be_load_config "$tmp/shared-report.conf" >/dev/null 2>&1; then
    fail "shared /var/log directory accepted as REPORT_BASE"
fi

for protected_path in \
    /var/lib/pacman \
    /var/lib/pacman/local \
    /var/lib/systemd \
    /var/log/journal; do
    cat > "$tmp/protected-service-path.conf" <<EOF
BE_STATE_DIR="$protected_path"
EOF
    chmod 0600 "$tmp/protected-service-path.conf"
    if pacman_zfs_be_load_config "$tmp/protected-service-path.conf" >/dev/null 2>&1; then
        fail "service-managed storage path accepted: $protected_path"
    fi
done

if pacman_zfs_be_validate_storage_component_permissions "/var/log" "0" "1777" "REPORT_BASE" >/dev/null 2>&1; then
    fail "world-writable sticky /var/log ancestor accepted"
fi
pacman_zfs_be_validate_storage_component_permissions "/var/log" "0" "0775" "REPORT_BASE" ||
    fail "root-owned group-writable /var/log parent rejected"
pacman_zfs_be_validate_storage_component_permissions "/tmp" "0" "1777" "BE_STATE_DIR" ||
    fail "root-owned sticky non-/var/log ancestor rejected"

cat > "$tmp/overlapping-storage.conf" <<'EOF'
BE_STATE_DIR="/var/lib/pacman-zfs-be/private"
REPORT_BASE="/var/lib/pacman-zfs-be"
EOF
chmod 0600 "$tmp/overlapping-storage.conf"
if pacman_zfs_be_load_config "$tmp/overlapping-storage.conf" >/dev/null 2>&1; then
    fail "overlapping BE_STATE_DIR and REPORT_BASE accepted"
fi

if (( EUID != 0 )); then
    mkdir "$tmp/root-private"
    chmod 000 "$tmp/root-private"
    pacman_zfs_be_storage_component_accessible "$tmp/root-private" "0" ||
        fail "non-root tests rejected a root-owned private runtime directory"
    if pacman_zfs_be_storage_component_accessible "$tmp/root-private" "$EUID"; then
        fail "non-root tests accepted an inaccessible user-owned directory"
    fi
    chmod 0700 "$tmp/root-private"
fi

PATH_ROOT="$tmp/path-root"
mkdir -m 0700 "$PATH_ROOT" "$PATH_ROOT/target" "$PATH_ROOT/writable"
ln -s "$PATH_ROOT/target" "$PATH_ROOT/symlink"
cat > "$tmp/symlink-storage.conf" <<EOF
BE_STATE_DIR="$PATH_ROOT/symlink/state"
EOF
chmod 0600 "$tmp/symlink-storage.conf"
if pacman_zfs_be_load_config "$tmp/symlink-storage.conf" >/dev/null 2>&1; then
    fail "storage path traversing a symlink was accepted"
fi

chmod 0770 "$PATH_ROOT/writable"
cat > "$tmp/writable-parent.conf" <<EOF
BE_STATE_DIR="$PATH_ROOT/writable/state"
EOF
chmod 0600 "$tmp/writable-parent.conf"
if pacman_zfs_be_load_config "$tmp/writable-parent.conf" >/dev/null 2>&1; then
    fail "storage path through a group-writable directory was accepted"
fi

if ! pacman_zfs_be_kcl_has_rw "quiet rw loglevel=4"; then
    fail "standalone rw kernel argument was not recognized"
fi
if pacman_zfs_be_kcl_has_rw "quiet read_write=1 loglevel=4"; then
    fail "read_write=1 was incorrectly treated as the standalone rw argument"
fi
if pacman_zfs_be_kcl_has_rw "quiet ro loglevel=4"; then
    fail "ro was incorrectly treated as rw"
fi

printf 'PASS configuration defaults and overrides\n'
printf 'PASS symlink, permissions, dataset, count, toggle, and path rejection\n'
printf 'PASS dedicated storage paths, non-overlapping roots, and safe ancestors\n'
printf 'PASS ZFSBootMenu rw kernel argument detection\n'

cat > "$tmp/runtime-lock.conf" <<EOF
BE_STATE_DIR="$tmp/runtime-state"
REPORT_BASE="$tmp/runtime-reports"
PACMAN_DB_LOCK_FILE="$tmp/pacman/db.lck"
EOF
chmod 0600 "$tmp/runtime-lock.conf"
pacman_zfs_be_load_config "$tmp/runtime-lock.conf" || fail "runtime lock configuration rejected"
pacman_zfs_be_acquire_runtime_lock || fail "runtime lock could not be acquired"
[[ -f "$tmp/runtime-state/operation.lock" ]] || fail "runtime lock file was not created"
[[ "$(stat -c '%a' "$tmp/runtime-state/operation.lock")" == "600" ]] ||
    fail "runtime lock file is not private"
if /usr/bin/flock -n "$tmp/runtime-state/operation.lock" -c true >/dev/null 2>&1; then
    fail "runtime lock did not exclude a concurrent process"
fi

mkdir -p "$tmp/pacman"
: > "$tmp/pacman/db.lck"
: > "$tmp/runtime-state/current"
pacman_zfs_be_load_config "$tmp/runtime-lock.conf" || fail "runtime lock configuration could not be reloaded"
pacman_zfs_be_transaction_in_progress ||
    fail "active Pacman lock and transaction marker were not detected"
rm -f -- "$tmp/pacman/db.lck"
pacman_zfs_be_transaction_in_progress &&
    fail "transaction remained active after Pacman lock removal"
printf 'PASS runtime operations use a private exclusive lock\n'
printf 'PASS retention guard detects active Pacman transaction markers\n'
