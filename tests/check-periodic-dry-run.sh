#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT/scripts/zfs-periodic-snapshot"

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
printf '%s\n' "$MOCK_ROOT_DATASET"
MOCK_FINDMNT

cat > "$MOCK_BIN/zfs" <<'MOCK_ZFS'
#!/usr/bin/env bash
set -Eeuo pipefail

printf '%s\n' "$*" >> "$MOCK_ZFS_LOG"

case "$1" in
    get)
        case "${5:-}" in
            mountpoint) printf '/\n' ;;
            canmount) printf 'noauto\n' ;;
            *) exit 90 ;;
        esac
        ;;
    list)
        requested="${!#}"

        if [[ "$requested" == "$MOCK_ROOT_DATASET" ]]; then
            case "$MOCK_KIND" in
                weekly)
                    printf '%s\n' \
                        "$MOCK_ROOT_DATASET@weekly-$MOCK_OLDEST" \
                        "$MOCK_ROOT_DATASET@weekly-$MOCK_MIDDLE" \
                        "$MOCK_ROOT_DATASET@monthly-$MOCK_OLDEST_MONTH" \
                        "$MOCK_ROOT_DATASET@monthly-$MOCK_MIDDLE_MONTH" \
                        "$MOCK_ROOT_DATASET@manual-checkpoint"
                    ;;
                monthly)
                    printf '%s\n' \
                        "$MOCK_ROOT_DATASET@weekly-$MOCK_OLDEST_WEEK" \
                        "$MOCK_ROOT_DATASET@weekly-$MOCK_MIDDLE_WEEK" \
                        "$MOCK_ROOT_DATASET@monthly-$MOCK_OLDEST" \
                        "$MOCK_ROOT_DATASET@monthly-$MOCK_MIDDLE" \
                        "$MOCK_ROOT_DATASET@manual-checkpoint"
                    ;;
                *) exit 91 ;;
            esac
            exit 0
        fi

        # The current-period snapshot does not exist in this test model.
        if [[ "$requested" == "$MOCK_ROOT_DATASET@"* ]]; then
            exit 1
        fi
        exit 92
        ;;
    destroy)
        [[ "${2:-}" == "-n" && $# -eq 3 ]] || {
            printf 'Unexpected destructive ZFS command: %s\n' "$*" >&2
            exit 93
        }
        exit 0
        ;;
    snapshot)
        printf 'Unexpected snapshot creation in dry-run: %s\n' "$*" >&2
        exit 94
        ;;
    *)
        printf 'Unexpected ZFS command: %s\n' "$*" >&2
        exit 95
        ;;
esac
MOCK_ZFS

chmod 0700 "$MOCK_BIN/findmnt" "$MOCK_BIN/zfs"

CONFIG="$tmp/test.conf"
cat > "$CONFIG" <<EOF
ROOT_PARENT="tank/ROOT"
BE_STATE_DIR="$tmp/runtime-state"
REPORT_BASE="$tmp/runtime-reports"
PACMAN_DB_LOCK_FILE="$tmp/pacman/db.lck"
KEEP_WEEKLY=2
KEEP_MONTHLY=2
ZBM_INTEGRATION=false
EOF
chmod 0600 "$CONFIG"

ACTIVE_BE="tank/ROOT/default"
ZFS_LOG="$tmp/zfs.log"

run_dry_run() {
    local kind="$1"
    local oldest="$2"
    local middle="$3"
    local expected="$ACTIVE_BE@$kind-$oldest"
    local output remove_count zfs_command

    : > "$ZFS_LOG"

    if ! output="$(
        env \
            PATH="$MOCK_BIN:$PATH" \
            PACMAN_ZFS_BE_CONFIG_FILE="$CONFIG" \
            PACMAN_ZFS_BE_TEST_MODE=1 \
            MOCK_ROOT_DATASET="$ACTIVE_BE" \
            MOCK_KIND="$kind" \
            MOCK_OLDEST="$oldest" \
            MOCK_MIDDLE="$middle" \
            MOCK_OLDEST_MONTH="${MOCK_OLDEST_MONTH:-2026-09}" \
            MOCK_MIDDLE_MONTH="${MOCK_MIDDLE_MONTH:-2026-10}" \
            MOCK_OLDEST_WEEK="${MOCK_OLDEST_WEEK:-2026-W35}" \
            MOCK_MIDDLE_WEEK="${MOCK_MIDDLE_WEEK:-2026-W36}" \
            MOCK_ZFS_LOG="$ZFS_LOG" \
            "$SCRIPT" "$kind" --dry-run 2>&1
    )"; then
        printf '%s\n' "$output" >&2
        fail "$kind dry-run failed"
    fi

    grep -Fq "Escopo da retenção: $ACTIVE_BE." <<< "$output" ||
        fail "$kind did not report the active BE scope"
    grep -Fq "SIMULAÇÃO: remover $expected" <<< "$output" ||
        fail "$kind did not select the oldest expected snapshot"

    remove_count="$(grep -Fc 'SIMULAÇÃO: remover ' <<< "$output" || true)"
    [[ "$remove_count" == "1" ]] ||
        fail "$kind should select exactly one snapshot for removal (got $remove_count)"

    grep -Fqx "list -H -t snapshot -o name -s creation $ACTIVE_BE" "$ZFS_LOG" ||
        fail "$kind did not query the exact active dataset without recursion"
    grep -Fqx "destroy -n $expected" "$ZFS_LOG" ||
        fail "$kind did not issue the expected non-destructive destroy preview"

    while IFS= read -r zfs_command; do
        [[ "$zfs_command" == "destroy -n "* ]] ||
            fail "$kind issued a destructive destroy command: $zfs_command"
    done < <(grep '^destroy ' "$ZFS_LOG" || true)

    if grep -q '^snapshot ' "$ZFS_LOG"; then
        fail "$kind attempted to create a snapshot during dry-run"
    fi
}

week_oldest="$(date -d '21 days ago' +%G-W%V)"
week_middle="$(date -d '14 days ago' +%G-W%V)"
month_oldest="$(date -d '3 months ago' +%Y-%m)"
month_middle="$(date -d '2 months ago' +%Y-%m)"

run_dry_run weekly "$week_oldest" "$week_middle"
run_dry_run monthly "$month_oldest" "$month_middle"

# A scheduled snapshot must not capture a root filesystem during a Pacman transaction.
mkdir -p "$tmp/pacman"
: > "$tmp/pacman/db.lck"
: > "$ZFS_LOG"
if ! locked_output="$(
    env \
        PATH="$MOCK_BIN:$PATH" \
        PACMAN_ZFS_BE_CONFIG_FILE="$CONFIG" \
        PACMAN_ZFS_BE_TEST_MODE=1 \
        MOCK_ROOT_DATASET="$ACTIVE_BE" \
        MOCK_KIND=weekly \
        MOCK_OLDEST="$week_oldest" \
        MOCK_MIDDLE="$week_middle" \
        MOCK_ZFS_LOG="$ZFS_LOG" \
        "$SCRIPT" weekly --dry-run 2>&1
)"; then
    printf '%s\n' "$locked_output" >&2
    fail "periodic dry-run failed while Pacman lock was present"
fi
grep -Fq "Snapshot ignorado: há uma transação Pacman em andamento" <<< "$locked_output" ||
    fail "periodic snapshot did not report the active Pacman lock"
[[ ! -s "$ZFS_LOG" ]] || fail "periodic snapshot issued ZFS commands while Pacman was locked"
rm -f -- "$tmp/pacman/db.lck"
printf 'PASS periodic snapshots skip while Pacman holds its database lock\n'

if (( EUID != 0 )); then
    if env \
        PATH="$MOCK_BIN:$PATH" \
        PACMAN_ZFS_BE_CONFIG_FILE="$CONFIG" \
        PACMAN_ZFS_BE_TEST_MODE=1 \
        MOCK_ROOT_DATASET="$ACTIVE_BE" \
        MOCK_KIND=weekly \
        MOCK_OLDEST="$week_oldest" \
        MOCK_MIDDLE="$week_middle" \
        MOCK_ZFS_LOG="$ZFS_LOG" \
        "$SCRIPT" weekly --apply >/dev/null 2>&1; then
        fail "test flag allowed an unprivileged apply operation"
    fi
    printf 'PASS unprivileged test mode cannot apply ZFS changes\n'
else
    printf 'SKIP unprivileged apply guard check (test executed as root)\n'
fi

printf 'PASS weekly and monthly script dry-runs use mocked ZFS responses\n'
printf 'PASS no destructive ZFS command is issued during dry-run\n'
