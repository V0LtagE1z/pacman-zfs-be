#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT/scripts/zfs-be-retention"

tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT

fail() {
    printf 'FAIL %s\n' "$*" >&2
    exit 1
}

MOCK_BIN="$tmp/bin"
mkdir -p "$MOCK_BIN"

cat > "$MOCK_BIN/findmnt" <<'MOCK_FINDMNT'
#!/usr/bin/env bash
printf '%s\n' "$MOCK_RUNNING_ROOT"
MOCK_FINDMNT

cat > "$MOCK_BIN/zfs" <<'MOCK_ZFS'
#!/usr/bin/env bash
set -Eeuo pipefail

printf '%s\n' "$*" >> "$MOCK_ZFS_LOG"

case "$1" in
    list)
        case "$*" in
            "list -H -p -r -t filesystem -o name -s creation $MOCK_ROOT_PARENT")
                printf '%s\n' \
                    "$MOCK_ROOT_PARENT/be-pacman-001" \
                    "$MOCK_ROOT_PARENT/be-pacman-002" \
                    "$MOCK_ROOT_PARENT/be-pacman-003" \
                    "$MOCK_ROOT_PARENT/default" \
                    "$MOCK_ROOT_PARENT/be-pacman-001/var"
                ;;
            "list -H -t snapshot -o name $MOCK_ORIGIN_001"|"list -H -t snapshot -o name $MOCK_ORIGIN_002"|"list -H -t snapshot -o name $MOCK_ORIGIN_003")
                printf '%s\n' "${!#}"
                ;;
            "list -H -p -r -t snapshot -o name -s creation $MOCK_ROOT_PARENT")
                printf '%s\n' \
                    "$MOCK_ROOT_PARENT/default@post-pacman-001" \
                    "$MOCK_ROOT_PARENT/default@pre-pacman-002" \
                    "$MOCK_ROOT_PARENT/be-pacman-001@post-pacman-002" \
                    "$MOCK_ROOT_PARENT/default@post-pacman-003" \
                    "$MOCK_ROOT_PARENT/default@manual-checkpoint"
                ;;
            *)
                printf 'Unexpected zfs list request: %s\n' "$*" >&2
                exit 90
                ;;
        esac
        ;;
    get)
        [[ "${5:-}" == "origin" ]] || {
            printf 'Unexpected zfs get request: %s\n' "$*" >&2
            exit 91
        }
        case "${6:-}" in
            "$MOCK_ROOT_PARENT/be-pacman-001") printf '%s\n' "$MOCK_ORIGIN_001" ;;
            "$MOCK_ROOT_PARENT/be-pacman-002") printf '%s\n' "$MOCK_ORIGIN_002" ;;
            "$MOCK_ROOT_PARENT/be-pacman-003") printf '%s\n' "$MOCK_ORIGIN_003" ;;
            *) exit 92 ;;
        esac
        ;;
    destroy)
        case "${2:-}" in
            -nv)
                [[ $# -eq 3 ]] || exit 93
                if [[ "$3" == "${MOCK_BLOCK_BE:-}" ]]; then
                    printf 'cannot destroy: dependent clone exists\n'
                    exit 1
                fi
                printf 'would destroy %s\n' "$3"
                ;;
            -n)
                [[ $# -eq 3 ]] || exit 94
                if [[ "$3" == "${MOCK_BLOCK_ORIGIN:-}" ]]; then
                    printf 'snapshot has dependent clones\n' >&2
                    exit 1
                fi
                printf 'would destroy %s\n' "$3"
                ;;
            *)
                printf 'Unexpected destructive zfs destroy: %s\n' "$*" >&2
                exit 95
                ;;
        esac
        ;;
    *)
        printf 'Unexpected ZFS command: %s\n' "$*" >&2
        exit 96
        ;;
esac
MOCK_ZFS

chmod 0700 "$MOCK_BIN/findmnt" "$MOCK_BIN/zfs"

MOCK_ROOT_PARENT="tank/ROOT"
MOCK_ORIGIN_001="$MOCK_ROOT_PARENT/default@pre-pacman-001"
MOCK_ORIGIN_002="$MOCK_ROOT_PARENT/default@pre-pacman-002"
MOCK_ORIGIN_003="$MOCK_ROOT_PARENT/default@pre-pacman-003"
CONFIG="$tmp/test.conf"
cat > "$CONFIG" <<EOF
ROOT_PARENT="tank/ROOT"
BE_STATE_DIR="$tmp/runtime-state"
REPORT_BASE="$tmp/runtime-reports"
PACMAN_DB_LOCK_FILE="$tmp/pacman/db.lck"
KEEP_BES=2
KEEP_POST=2
KEEP_WEEKLY=1
KEEP_MONTHLY=1
ZBM_INTEGRATION=false
EOF
chmod 0600 "$CONFIG"

ZFS_LOG="$tmp/zfs.log"
ACTIVE_ROOT="$MOCK_ROOT_PARENT/default"

run_dry_run() {
    local running_root="$1"
    local block_be="${2:-}"
    local block_origin="${3:-}"
    local output

    : > "$ZFS_LOG"

    if ! output="$(
        env \
            PATH="$MOCK_BIN:$PATH" \
            PACMAN_ZFS_BE_CONFIG_FILE="$CONFIG" \
            PACMAN_ZFS_BE_TEST_MODE=1 \
            MOCK_ROOT_PARENT="$MOCK_ROOT_PARENT" \
            MOCK_RUNNING_ROOT="$running_root" \
            MOCK_ORIGIN_001="$MOCK_ORIGIN_001" \
            MOCK_ORIGIN_002="$MOCK_ORIGIN_002" \
            MOCK_ORIGIN_003="$MOCK_ORIGIN_003" \
            MOCK_BLOCK_BE="$block_be" \
            MOCK_BLOCK_ORIGIN="$block_origin" \
            MOCK_ZFS_LOG="$ZFS_LOG" \
            "$SCRIPT" --dry-run 2>&1
    )"; then
        printf '%s\n' "$output" >&2
        fail "retention dry-run failed"
    fi

    printf '%s\n' "$output"
}

assert_no_destructive_calls() {
    local command
    while IFS= read -r command; do
        case "$command" in
            "destroy -nv "*|"destroy -n "*) ;;
            *)
                fail "non-dry-run destroy command was issued: $command"
                ;;
        esac
    done < <(grep '^destroy ' "$ZFS_LOG" || true)
}

# Scenario 1: one BE and one post snapshot exceed their retention limits.
output="$(run_dry_run "$ACTIVE_ROOT")"

grep -Fq "3 ambientes automáticos; limite: 2." <<< "$output" ||
    fail "BE retention count/limit was not reported"
grep -Fq "SIMULAÇÃO: remover $MOCK_ROOT_PARENT/be-pacman-001" <<< "$output" ||
    fail "oldest automatic BE was not selected"
grep -Fq "SIMULAÇÃO: remover snapshot de origem $MOCK_ORIGIN_001" <<< "$output" ||
    fail "origin snapshot dry-run was not reported"
grep -Fq "3 snapshots pós-transação; limite: 2." <<< "$output" ||
    fail "post snapshot retention count/limit was not reported"
grep -Fq "SIMULAÇÃO: remover $MOCK_ROOT_PARENT/default@post-pacman-001" <<< "$output" ||
    fail "oldest post-pacman snapshot was not selected"

grep -Fqx "destroy -nv $MOCK_ROOT_PARENT/be-pacman-001" "$ZFS_LOG" ||
    fail "BE destroy preview did not run"
grep -Fqx "destroy -n $MOCK_ORIGIN_001" "$ZFS_LOG" ||
    fail "origin snapshot destroy preview did not run"
grep -Fqx "destroy -n $MOCK_ROOT_PARENT/default@post-pacman-001" "$ZFS_LOG" ||
    fail "post snapshot destroy preview did not run"

if grep -Eq 'be-pacman-001/var|manual-checkpoint|pre-pacman-002' "$ZFS_LOG"; then
    fail "non-candidate filesystem/snapshot was considered for removal"
fi
assert_no_destructive_calls
printf 'PASS BE and post-pacman retention select only the oldest excess objects\n'

# Scenario 2: if the oldest BE is the active root, skip it and clean the next.
output="$(run_dry_run "$MOCK_ROOT_PARENT/be-pacman-001")"
grep -Fq "é o ambiente atualmente em uso." <<< "$output" ||
    fail "active BE was not protected"
grep -Fq "SIMULAÇÃO: remover $MOCK_ROOT_PARENT/be-pacman-002" <<< "$output" ||
    fail "cleanup stopped at the active BE"
if grep -Fq "destroy -nv $MOCK_ROOT_PARENT/be-pacman-001" "$ZFS_LOG"; then
    fail "active BE was passed to zfs destroy preview"
fi
assert_no_destructive_calls
printf 'PASS active BE is never selected for removal\n'

# Scenario 3: dependent clones block a BE before any origin deletion preview.
output="$(run_dry_run "$ACTIVE_ROOT" "$MOCK_ROOT_PARENT/be-pacman-001")"
grep -Fq "Preservado: não é seguro remover $MOCK_ROOT_PARENT/be-pacman-001." <<< "$output" ||
    fail "dependent BE was not preserved"
if grep -Fq "list -H -t snapshot -o name $MOCK_ORIGIN_001" "$ZFS_LOG"; then
    fail "origin snapshot was inspected after BE preview failed"
fi
assert_no_destructive_calls
printf 'PASS dependent BE is preserved and its origin snapshot is untouched\n'

# Scenario 4: a dependent origin snapshot is preserved while dry-run continues.
output="$(run_dry_run "$ACTIVE_ROOT" "" "$MOCK_ORIGIN_001")"
grep -Fq "Snapshot de origem preservado por dependência ou hold: $MOCK_ORIGIN_001" <<< "$output" ||
    fail "dependent origin snapshot was not preserved"
grep -Fq "SIMULAÇÃO: remover $MOCK_ROOT_PARENT/default@post-pacman-001" <<< "$output" ||
    fail "post snapshot retention did not continue after a protected origin"
assert_no_destructive_calls
printf 'PASS origin snapshot with dependent clone is preserved\n'

if (( EUID != 0 )); then
    if env \
        PATH="$MOCK_BIN:$PATH" \
        PACMAN_ZFS_BE_CONFIG_FILE="$CONFIG" \
        PACMAN_ZFS_BE_TEST_MODE=1 \
        MOCK_ROOT_PARENT="$MOCK_ROOT_PARENT" \
        MOCK_RUNNING_ROOT="$ACTIVE_ROOT" \
        MOCK_ORIGIN_001="$MOCK_ORIGIN_001" \
        MOCK_ORIGIN_002="$MOCK_ORIGIN_002" \
        MOCK_ORIGIN_003="$MOCK_ORIGIN_003" \
        MOCK_ZFS_LOG="$ZFS_LOG" \
        "$SCRIPT" --apply >/dev/null 2>&1; then
        fail "test flag allowed an unprivileged apply operation"
    fi
    printf 'PASS unprivileged test mode cannot apply ZFS retention\n'
else
    printf 'SKIP unprivileged apply guard check (test executed as root)\n'
fi

printf 'PASS no destructive ZFS command is issued during any dry-run\n'
