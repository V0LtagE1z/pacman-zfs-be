#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
TMP="$(mktemp -d)"
trap 'rm -rf -- "$TMP"' EXIT

STAGE="$TMP/root"
HOOK="$STAGE/usr/share/libalpm/hooks/00-zfs-be-pre.hook"
CONFIG="$STAGE/etc/pacman-zfs-be.conf"
AUDIT="$STAGE/usr/local/bin/zfs-audit"
STATE="$STAGE/var/lib/pacman-zfs-be/current"
REPORT="$STAGE/var/log/zfs-pacman/transactions/transaction.txt"
BACKUPS="$STAGE/var/backups/pacman-zfs-be"

fail() {
    printf 'FAIL %s\n' "$*" >&2
    exit 1
}


if bash "$ROOT/scripts/pacman-zfs-be-install" --root / >/dev/null 2>&1; then
    fail "installer accepted --root / and bypassed host preflight"
fi
if bash "$ROOT/scripts/pacman-zfs-be-uninstall" --root / >/dev/null 2>&1; then
    fail "uninstaller accepted --root /"
fi
if bash "$ROOT/scripts/pacman-zfs-be-install" --dry-run --root "$TMP/not-created" >/dev/null 2>&1; then
    fail "staging dry-run unexpectedly accepted a missing root"
fi
[[ ! -e "$TMP/not-created" ]] || fail "staging dry-run created its target directory"

STALE_ROOT="$TMP/stale-root"
STALE_ROLLBACK="$STALE_ROOT/var/lib/pacman-zfs-be/installer/rollback.interrupted"
mkdir -p "$STALE_ROLLBACK"
if bash "$ROOT/scripts/pacman-zfs-be-install" --root "$STALE_ROOT" >/dev/null 2>&1; then
    fail "installer ignored an interrupted rollback directory"
fi
if bash "$ROOT/scripts/pacman-zfs-be-uninstall" --root "$STALE_ROOT" >/dev/null 2>&1; then
    fail "uninstaller ignored an interrupted rollback directory"
fi
[[ -d "$STALE_ROLLBACK" ]] || fail "interrupted rollback directory was altered"

# A symlinked parent inside a staging root must never redirect writes outside it.
OUTSIDE="$TMP/outside"
SYMLINK_INSTALL_STAGE="$TMP/symlink-install-root"
mkdir -p "$OUTSIDE" "$SYMLINK_INSTALL_STAGE"
ln -s "$OUTSIDE" "$SYMLINK_INSTALL_STAGE/usr"
if bash "$ROOT/scripts/pacman-zfs-be-install" --root "$SYMLINK_INSTALL_STAGE" >"$TMP/symlink-install-output" 2>&1; then
    fail "installer followed a symlinked staging ancestor"
fi
[[ ! -e "$OUTSIDE/local/libexec/pacman-zfs-be" ]] ||
    fail "installer wrote outside staging through a symlinked ancestor"
[[ -L "$SYMLINK_INSTALL_STAGE/usr" ]] ||
    fail "installer altered the symlinked staging path"

# The uninstaller must apply the same boundary check to manifest destinations.
SYMLINK_UNINSTALL_STAGE="$TMP/symlink-uninstall-root"
SYMLINK_UNINSTALL_CONTROL="$SYMLINK_UNINSTALL_STAGE/var/lib/pacman-zfs-be/installer"
mkdir -p "$SYMLINK_UNINSTALL_CONTROL" "$OUTSIDE/local/bin"
printf 'outside sentinel\n' > "$OUTSIDE/local/bin/zfs-audit"
outside_hash="$(sha256sum "$OUTSIDE/local/bin/zfs-audit" | awk '{print $1}')"
printf '%s  %s\n' "$outside_hash" "usr/local/bin/zfs-audit" > "$SYMLINK_UNINSTALL_CONTROL/managed-files.sha256"
ln -s "$OUTSIDE" "$SYMLINK_UNINSTALL_STAGE/usr"
if bash "$ROOT/scripts/pacman-zfs-be-uninstall" --root "$SYMLINK_UNINSTALL_STAGE" >"$TMP/symlink-uninstall-output" 2>&1; then
    fail "uninstaller followed a symlinked staging ancestor"
fi
grep -Fq 'outside sentinel' "$OUTSIDE/local/bin/zfs-audit" ||
    fail "uninstaller altered a file outside staging through a symlinked ancestor"
[[ -L "$SYMLINK_UNINSTALL_STAGE/usr" ]] ||
    fail "uninstaller altered the symlinked staging path"

ROLLBACK_STAGE="$TMP/rollback-root"
ROLLBACK_HOOK="$ROLLBACK_STAGE/usr/share/libalpm/hooks/00-zfs-be-pre.hook"
MOCK_BIN="$TMP/mock-bin"
mkdir -p "$(dirname -- "$ROLLBACK_HOOK")" "$MOCK_BIN"
printf 'original hook before failed install\n' > "$ROLLBACK_HOOK"

cat > "$MOCK_BIN/install" <<'MOCK_INSTALL'
#!/usr/bin/env bash
set -Eeuo pipefail
if [[ "${1:-}" == "-D" ]]; then
    count=0
    if [[ -f "$MOCK_INSTALL_COUNT" ]]; then
        read -r count < "$MOCK_INSTALL_COUNT"
    fi
    count=$((count + 1))
    printf '%s\n' "$count" > "$MOCK_INSTALL_COUNT"
    if (( count == ${MOCK_INSTALL_KILL_AT:-0} )); then
        kill -KILL "$PPID"
        exit 137
    fi
    if (( count == ${MOCK_INSTALL_FAIL_AT:-0} )); then
        exit 93
    fi
fi
exec /usr/bin/install "$@"
MOCK_INSTALL
chmod 0755 "$MOCK_BIN/install"

if env \
    PATH="$MOCK_BIN:$PATH" \
    MOCK_INSTALL_COUNT="$TMP/install-count" \
    MOCK_INSTALL_FAIL_AT=9 \
    bash "$ROOT/scripts/pacman-zfs-be-install" --root "$ROLLBACK_STAGE" \
    > "$TMP/rollback-output" 2>&1; then
    fail "installer unexpectedly succeeded when a managed-file copy failed"
fi

grep -Fq 'original hook before failed install' "$ROLLBACK_HOOK" ||
    fail "failed installation did not restore the pre-existing hook"
[[ ! -e "$ROLLBACK_STAGE/usr/local/libexec/pacman-zfs-be-common.sh" ]] ||
    fail "failed installation left a newly-created common library"
[[ ! -e "$ROLLBACK_STAGE/usr/local/libexec/pacman-zfs-be" ]] ||
    fail "failed installation left a newly-created BE executable"
[[ ! -e "$ROLLBACK_STAGE/var/lib/pacman-zfs-be/installer/managed-files.sha256" ]] ||
    fail "failed installation left a committed manifest"
rollback_backup_files="$(find "$ROLLBACK_STAGE/var/backups/pacman-zfs-be" -type f | wc -l)"
[[ "$rollback_backup_files" -eq 0 ]] ||
    fail "failed installation left temporary conflict backups"

# Simulate SIGKILL: the EXIT trap cannot run, so the write-ahead journal
# must remain and block another install or uninstall until manual recovery.
KILL_STAGE="$TMP/killed-root"
KILL_HOOK="$KILL_STAGE/usr/share/libalpm/hooks/00-zfs-be-pre.hook"
mkdir -p "$(dirname -- "$KILL_HOOK")"
printf 'original hook before killed install\n' > "$KILL_HOOK"

if env \
    PATH="$MOCK_BIN:$PATH" \
    MOCK_INSTALL_COUNT="$TMP/kill-install-count" \
    MOCK_INSTALL_KILL_AT=18 \
    MOCK_INSTALL_FAIL_AT=0 \
    bash "$ROOT/scripts/pacman-zfs-be-install" --root "$KILL_STAGE" \
    > "$TMP/killed-output" 2>&1; then
    fail "installer survived the simulated SIGKILL"
fi

KILL_CONTROL="$KILL_STAGE/var/lib/pacman-zfs-be/installer"
KILL_ROLLBACK="$(find "$KILL_CONTROL" -maxdepth 1 -type d -name 'rollback.*' -print -quit)"
[[ -n "$KILL_ROLLBACK" ]] || fail "SIGKILL did not leave a rollback journal"
[[ -f "$KILL_ROLLBACK/touched.list" ]] || fail "rollback journal has no write-ahead list"
grep -Fqx 'usr/share/libalpm/hooks/00-zfs-be-pre.hook' "$KILL_ROLLBACK/touched.list" ||
    fail "rollback journal did not record the file being replaced"
[[ -f "$KILL_ROLLBACK/usr/share/libalpm/hooks/00-zfs-be-pre.hook" ]] ||
    fail "rollback journal did not preserve the original hook"

if bash "$ROOT/scripts/pacman-zfs-be-install" --root "$KILL_STAGE" >/dev/null 2>&1; then
    fail "installer ignored the rollback journal left by SIGKILL"
fi
if bash "$ROOT/scripts/pacman-zfs-be-uninstall" --root "$KILL_STAGE" >/dev/null 2>&1; then
    fail "uninstaller ignored the rollback journal left by SIGKILL"
fi

mkdir -p "$(dirname -- "$HOOK")" "$(dirname -- "$CONFIG")"
printf 'pre-existing local hook\n' > "$HOOK"
printf 'ADMIN_CONFIG_SENTINEL=true\n' > "$CONFIG"

run_install() {
    bash "$ROOT/scripts/pacman-zfs-be-install" --root "$STAGE"
}

run_uninstall() {
    bash "$ROOT/scripts/pacman-zfs-be-uninstall" --root "$STAGE" "$@"
}

run_install

[[ -x "$STAGE/usr/local/libexec/pacman-zfs-be" ]] ||
    fail "main BE executable was not installed"
[[ -x "$STAGE/usr/local/bin/pacman-zfs-package-report" ]] ||
    fail "package reporter was not installed"
[[ -x "$STAGE/usr/local/sbin/pacman-zfs-be-uninstall" ]] ||
    fail "standalone uninstaller was not installed"
[[ -f "$STAGE/etc/systemd/system/zfs-snapshot-weekly.timer" ]] ||
    fail "weekly timer was not installed"
[[ -f "$STAGE/etc/systemd/system/zfs-snapshot-monthly.timer" ]] ||
    fail "monthly timer was not installed"
[[ -f "$STAGE/usr/share/doc/pacman-zfs-be/pacman-zfs-be.conf.example" ]] ||
    fail "configuration example documentation was not installed"
grep -Fq 'ADMIN_CONFIG_SENTINEL=true' "$CONFIG" ||
    fail "existing administrator configuration was overwritten"

backup_count="$(find "$BACKUPS" -type f | wc -l)"
[[ "$backup_count" -eq 1 ]] ||
    fail "expected exactly one backup of the pre-existing hook; got $backup_count"

# A second run must not create another backup for files already managed.
run_install
backup_count_after="$(find "$BACKUPS" -type f | wc -l)"
[[ "$backup_count_after" -eq "$backup_count" ]] ||
    fail "repeated installation was not idempotent (backup count changed)"

# These records represent live runtime data and must survive uninstallation.
mkdir -p "$(dirname -- "$STATE")" "$(dirname -- "$REPORT")"
printf 'root-dataset\ntransaction-id\nbe-dataset\n' > "$STATE"
printf 'historical transaction report\n' > "$REPORT"

# A locally edited managed file must be preserved instead of deleted/restored.
printf '# administrator modification\n' > "$AUDIT"
chmod 0755 "$AUDIT"

run_uninstall --dry-run
[[ -f "$STAGE/var/lib/pacman-zfs-be/installer/managed-files.sha256" ]] ||
    fail "uninstaller dry-run removed the manifest"
[[ -x "$STAGE/usr/local/libexec/pacman-zfs-be" ]] ||
    fail "uninstaller dry-run removed an installed executable"

run_uninstall

grep -Fq 'pre-existing local hook' "$HOOK" ||
    fail "pre-existing hook was not restored from backup"
grep -Fq 'administrator modification' "$AUDIT" ||
    fail "locally modified managed executable was not preserved"
grep -Fq 'ADMIN_CONFIG_SENTINEL=true' "$CONFIG" ||
    fail "administrator configuration was removed"
grep -Fq 'transaction-id' "$STATE" ||
    fail "transaction state was removed"
grep -Fq 'historical transaction report' "$REPORT" ||
    fail "transaction report was removed"

[[ ! -e "$STAGE/usr/local/libexec/pacman-zfs-be" ]] ||
    fail "unchanged installed executable remained after uninstall"
[[ ! -e "$STAGE/etc/systemd/system/zfs-snapshot-weekly.timer" ]] ||
    fail "unchanged weekly timer remained after uninstall"
[[ ! -e "$STAGE/usr/local/sbin/pacman-zfs-be-uninstall" ]] ||
    fail "standalone uninstaller did not remove itself"
[[ ! -e "$STAGE/var/lib/pacman-zfs-be/installer/managed-files.sha256" ]] ||
    fail "installer manifest was not removed"
[[ -d "$BACKUPS" ]] ||
    fail "installation backups were removed"

printf 'PASS staging mode cannot bypass live-host preflight or write during dry-run\n'
printf 'PASS installer and uninstaller refuse stale interrupted rollback state\n'
printf 'PASS installer and uninstaller reject symlinked staging ancestors\n'
printf 'PASS SIGKILL leaves a durable journal and blocks unsafe retries\n'
printf 'PASS failed installation rolls back files, restores conflicts, and removes its partial manifest\n'
printf 'PASS installer places scripts, hooks, documentation, and systemd units at expected paths\n'
printf 'PASS existing administrator configuration is never overwritten\n'
printf 'PASS conflicting files are backed up and repeated installation is idempotent\n'
printf 'PASS uninstaller dry-run previews actions without changing files\n'
printf 'PASS uninstaller restores pre-existing files and preserves locally modified files\n'
printf 'PASS transaction state, reports, logs, and backups survive uninstallation\n'
