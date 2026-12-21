#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT/lib/common.sh"

fail() {
    printf 'FAIL %s\n' "$*" >&2
    exit 1
}

ACTIVE_BE="tank/ROOT/default"

assert_match() {
    local snapshot="$1" kind="$2" description="$3"
    pacman_zfs_be_is_periodic_snapshot_for_dataset "$snapshot" "$ACTIVE_BE" "$kind" ||
        fail "$description should match $kind retention for $ACTIVE_BE"
}

assert_no_match() {
    local snapshot="$1" kind="$2" description="$3"
    if pacman_zfs_be_is_periodic_snapshot_for_dataset "$snapshot" "$ACTIVE_BE" "$kind"; then
        fail "$description must not match $kind retention for $ACTIVE_BE"
    fi
}

assert_match "$ACTIVE_BE@weekly-2026-W51" weekly "active BE weekly snapshot"
assert_match "$ACTIVE_BE@monthly-2026-12" monthly "active BE monthly snapshot"

assert_no_match "tank/ROOT/previous@weekly-2026-W50" weekly "sibling BE snapshot"
assert_no_match "tank/ROOT/previous@monthly-2026-11" monthly "sibling BE snapshot"
assert_no_match "$ACTIVE_BE/var@weekly-2026-W50" weekly "descendant dataset snapshot"
assert_no_match "$ACTIVE_BE@monthly-2026-12" weekly "monthly snapshot during weekly cleanup"
assert_no_match "$ACTIVE_BE@weekly-2026-W51" monthly "weekly snapshot during monthly cleanup"
assert_no_match "$ACTIVE_BE@manual-checkpoint" weekly "manual snapshot"
assert_no_match "$ACTIVE_BE@weekly-2026-W51" yearly "unsupported retention kind"
assert_no_match "" weekly "empty snapshot name"

printf 'PASS periodic retention is scoped to the exact active BE dataset\n'
printf 'PASS weekly and monthly snapshots are kept separate\n'
