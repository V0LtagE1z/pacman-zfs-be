#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fail() { printf 'FAIL %s\n' "$*" >&2; exit 1; }

# 1: an edited hook must not survive as active after its program is removed.
bash "$ROOT/scripts/pacman-zfs-be-install" --root "$tmp/s" >/dev/null
hook="$tmp/s/usr/share/libalpm/hooks/00-zfs-be-pre.hook"
echo '# local edit' >> "$hook"
bash "$ROOT/scripts/pacman-zfs-be-uninstall" --root "$tmp/s" >/dev/null
[[ ! -e "$hook" && -f "$hook.disabled" ]] || fail "orphan hook still active"

# 2: stale Pacman lock is removed at boot.
grep -qx 'r! /var/lib/pacman/db.lck' "$ROOT/tmpfiles/pacman-zfs-be.conf" || fail "tmpfiles rule"

# 4: only locally set properties are copied to the clone.
# shellcheck source=lib/common.sh
source "$ROOT/lib/common.sh"
zfs() { if [[ "$4" == source ]]; then echo "$MOCK_SOURCE"; else echo 'rw quiet'; fi; }
MOCK_SOURCE=local
[[ "$(pacman_zfs_be_local_property a/b p:q)" == 'rw quiet' ]] || fail "local property"
MOCK_SOURCE='inherited from a'
[[ -z "$(pacman_zfs_be_local_property a/b p:q)" ]] || fail "inherited property copied"

# 5: the audit report never aborts a transaction.
! grep -q AbortOnFail "$ROOT/hooks/10-zfs-package-report-pre.hook" || fail "report hook aborts"

# 6: a path outside the root dataset is rejected.
findmnt() { [[ "${!#}" == /usr ]] && echo tank/usr || echo tank/root; }
conf() { echo /var/lib/pacman/; }
PACMAN_CONF_BIN=conf ZBM_INTEGRATION=true
! pacman_zfs_be_check_layout tank/root 2>/dev/null || fail "separate /usr accepted"
findmnt() { echo tank/root; }
pacman_zfs_be_check_layout tank/root || fail "valid layout rejected"

printf 'PASS audit fixes\n'
