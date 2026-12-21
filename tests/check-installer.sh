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

mkdir -p "$(dirname -- "$HOOK")" "$(dirname -- "$CONFIG")"
printf 'pre-existing local hook\n' > "$HOOK"
printf 'ADMIN_CONFIG_SENTINEL=true\n' > "$CONFIG"

run_install() {
    bash "$ROOT/scripts/pacman-zfs-be-install" --root "$STAGE"
}

run_uninstall() {
    bash "$ROOT/scripts/pacman-zfs-be-uninstall" --root "$STAGE"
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
printf 'PASS installer places scripts, hooks, documentation, and systemd units at expected paths\n'
printf 'PASS existing administrator configuration is never overwritten\n'
printf 'PASS conflicting files are backed up and repeated installation is idempotent\n'
printf 'PASS uninstaller restores pre-existing files and preserves locally modified files\n'
printf 'PASS transaction state, reports, logs, and backups survive uninstallation\n'
