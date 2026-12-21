#!/usr/bin/bash
set -Eeuo pipefail
umask 077

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
POOL="pzbe_itest_$$"
POOL_CREATED=0
POOL_CREATE_ATTEMPTED=0
POOL_GUID=""
WORKDIR=""

log() { printf '[integration-zfs] %s\n' "$*"; }
fail() { log "FAIL: $*" >&2; exit 1; }

require_command() {
    command -v "$1" >/dev/null 2>&1 || fail "comando obrigatório ausente: $1"
}

has_object() {
    zfs list -H -t "$1" -o name "$2" >/dev/null 2>&1
}

expect_present() {
    has_object "$1" "$2" || fail "objeto ZFS ausente: $2"
}

expect_absent() {
    if has_object "$1" "$2"; then fail "objeto ZFS deveria ter sido removido: $2"; fi
}

expect_property() {
    local actual
    actual="$(zfs get -H -o value "$1" "$2")"
    [[ "$actual" == "$3" ]] || fail "$2: $1 esperado '$3', recebido '$actual'"
}

cleanup() {
    local status=$?
    trap - EXIT
    if (( POOL_CREATED || POOL_CREATE_ATTEMPTED )); then
        local current_guid
        current_guid="$(zpool get -H -o value guid "$POOL" 2>/dev/null || true)"
        if [[ -z "$current_guid" ]]; then
            POOL_CREATED=0
            POOL_CREATE_ATTEMPTED=0
        elif [[ -n "$POOL_GUID" && "$current_guid" == "$POOL_GUID" ]]; then
            if zpool destroy "$POOL"; then
                POOL_CREATED=0
                POOL_CREATE_ATTEMPTED=0
                log "Pool descartável destruído: $POOL"
            else
                log "ATENÇÃO: falha ao destruir $POOL; recursos preservados em $WORKDIR" >&2
                status=1
            fi
        else
            log "ATENÇÃO: GUID não confere ou não foi registrado; pool e arquivos preservados em $WORKDIR" >&2
            status=1
        fi
    fi
    if (( ! POOL_CREATED && ! POOL_CREATE_ATTEMPTED )); then
        case "$WORKDIR" in
            /var/tmp/pacman-zfs-be-integration.*)
                [[ -z "$WORKDIR" || ! -d "$WORKDIR" ]] || rm -rf -- "$WORKDIR" || status=1
                ;;
            "") ;;
            *) log "Caminho temporário inesperado; não removido: $WORKDIR" >&2; status=1 ;;
        esac
    else
        log "Recursos restantes: pool=$POOL diretório=$WORKDIR" >&2
        log "Inspecione o pool antes de qualquer limpeza manual." >&2
    fi
    exit "$status"
}
trap cleanup EXIT

[[ "$EUID" -eq 0 ]] || fail "execute como root: sudo make integration-zfs"
[[ "$1" == "--confirm-file-vdev" && "$#" -eq 1 ]] ||
    fail "confirmação explícita obrigatória; use sudo make integration-zfs"

for cmd in zfs zpool mktemp fallocate awk sort stat sha256sum grep sed head wc sleep cat cp mv chmod chown date tail tr comm join find dirname rm mkdir install; do
    require_command "$cmd"
done

[[ -x "$ROOT/scripts/pacman-zfs-be" && -f "$ROOT/lib/common.sh" ]] ||
    fail "execute o teste a partir de uma árvore válida do repositório"

EXISTING_POOLS="$(zpool list -H -o name)" || fail "não foi possível listar pools importados; abortando por segurança"
if grep -Fxq "$POOL" <<< "$EXISTING_POOLS"; then
    fail "já existe um pool chamado $POOL; nada será alterado"
fi

WORKDIR="$(mktemp -d /var/tmp/pacman-zfs-be-integration.XXXXXX)"
chmod 0700 "$WORKDIR"
IMAGE="$WORKDIR/vdev.img"
BIN="$WORKDIR/bin"
CONFIG="$WORKDIR/pacman-zfs-be.conf"
PACKAGES="$WORKDIR/packages.txt"
PACMAN_LOG="$WORKDIR/pacman.log"
mkdir -m 0700 "$BIN"
fallocate -l 1G "$IMAGE"

log "Criando pool temporário $POOL em arquivo vdev de 1 GiB."
POOL_CREATE_ATTEMPTED=1
zpool create -o cachefile=none -o ashift=12 -O mountpoint=none -O canmount=off "$POOL" "$IMAGE"
POOL_CREATED=1
POOL_CREATE_ATTEMPTED=0
POOL_GUID="$(zpool get -H -o value guid "$POOL")"
[[ -n "$POOL_GUID" ]] || fail "não foi possível registrar o GUID do pool"

ROOT_PARENT="$POOL/ROOT"
DEFAULT_BE="$ROOT_PARENT/default"
zfs create "$ROOT_PARENT"
zfs create -o mountpoint=/ -o canmount=noauto "$DEFAULT_BE"
zfs set org.zfsbootmenu:active=on "$DEFAULT_BE"

# findmnt is replaced only for these test processes; no dataset is mounted on host '/'.
cat > "$BIN/findmnt" <<'MOCK_FINDMNT'
#!/usr/bin/bash
printf '%s\n' "$PACMAN_ZFS_BE_TEST_ACTIVE_ROOT"
MOCK_FINDMNT
cat > "$BIN/pacman" <<'MOCK_PACMAN'
#!/usr/bin/bash
set -Eeuo pipefail
[[ "$1" == "-Q" && "$#" -eq 1 ]] || exit 2
/usr/bin/cat -- "$PACMAN_ZFS_BE_TEST_PACKAGES"
MOCK_PACMAN
cat > "$BIN/pacman-conf" <<'MOCK_PACMAN_CONF'
#!/usr/bin/bash
set -Eeuo pipefail
[[ "$1" == "LogFile" && "$#" -eq 1 ]] || exit 2
printf '%s\n' "$PACMAN_ZFS_BE_TEST_PACMAN_LOG"
MOCK_PACMAN_CONF
chmod 0700 "$BIN/findmnt" "$BIN/pacman" "$BIN/pacman-conf"

{
    printf 'ROOT_PARENT="%s"\n' "$ROOT_PARENT"
    printf 'BE_STATE_DIR="%s/state"\n' "$WORKDIR"
    printf 'REPORT_BASE="%s/reports"\n' "$WORKDIR"
    printf 'KEEP_BES=2\nKEEP_POST=2\nKEEP_WEEKLY=2\nKEEP_MONTHLY=2\n'
    printf 'ZBM_INTEGRATION=true\n'
    printf 'PACMAN_BIN="%s/pacman"\n' "$BIN"
    printf 'PACMAN_CONF_BIN="%s/pacman-conf"\n' "$BIN"
    printf 'PACMAN_ZFS_PACKAGE_REPORT_BIN="%s/scripts/pacman-zfs-package-report"\n' "$ROOT"
} > "$CONFIG"
chmod 0600 "$CONFIG"

export PACMAN_ZFS_BE_CONFIG_FILE="$CONFIG"
export PACMAN_ZFS_BE_TEST_ACTIVE_ROOT="$DEFAULT_BE"
export PACMAN_ZFS_BE_TEST_PACKAGES="$PACKAGES"
export PACMAN_ZFS_BE_TEST_PACMAN_LOG="$PACMAN_LOG"
export PATH="$BIN:$PATH"

# Seed two old BEs. A second clone of origin 1 must keep that origin snapshot alive.
OLD_BE_1="$ROOT_PARENT/be-pacman-20000101T000001-1"
OLD_BE_2="$ROOT_PARENT/be-pacman-20000101T000002-2"
ORIGIN_1="$DEFAULT_BE@pre-pacman-20000101T000001-1"
ORIGIN_2="$DEFAULT_BE@pre-pacman-20000101T000002-2"
DEPENDENT="$POOL/dependent-clone"
zfs snapshot "$ORIGIN_1"
zfs clone -o mountpoint=/ -o canmount=noauto "$ORIGIN_1" "$OLD_BE_1"
zfs set org.zfsbootmenu:active=on "$OLD_BE_1"
zfs clone -o mountpoint=none -o canmount=off "$ORIGIN_1" "$DEPENDENT"
sleep 1
zfs snapshot "$ORIGIN_2"
zfs clone -o mountpoint=/ -o canmount=noauto "$ORIGIN_2" "$OLD_BE_2"
zfs set org.zfsbootmenu:active=on "$OLD_BE_2"

POST_OLD_1="$DEFAULT_BE@post-pacman-20000101T000001-1"
POST_OLD_2="$DEFAULT_BE@post-pacman-20000101T000002-2"
zfs snapshot "$POST_OLD_1"
sleep 1
zfs snapshot "$POST_OLD_2"

log "Testando transação ZFS real e relatório de pacotes."
printf '%s\n' 'alpha 1.0' 'beta 2.0' 'obsolete 3.0' > "$PACKAGES"
printf '%s\n' '[ALPM] installed preexisting-fixture (0.1)' > "$PACMAN_LOG"
"$ROOT/scripts/pacman-zfs-be" pre
mapfile -t BE_STATE < "$WORKDIR/state/current"
[[ "${#BE_STATE[@]}" -eq 3 ]] || fail "marcador ZFS não contém três campos"
TRANSACTION_ID="${BE_STATE[1]}"
TRANSACTION_BE="${BE_STATE[2]}"
[[ "$TRANSACTION_BE" == "$ROOT_PARENT/be-pacman-$TRANSACTION_ID" ]] ||
    fail "clone criado não corresponde ao ID da transação"

PRE_SNAPSHOT="$DEFAULT_BE@pre-pacman-$TRANSACTION_ID"
POST_SNAPSHOT="$DEFAULT_BE@post-pacman-$TRANSACTION_ID"
expect_present snapshot "$PRE_SNAPSHOT"
expect_present filesystem "$TRANSACTION_BE"
expect_property mountpoint "$TRANSACTION_BE" "/"
expect_property canmount "$TRANSACTION_BE" "noauto"
expect_property org.zfsbootmenu:active "$TRANSACTION_BE" "on"

"$ROOT/scripts/pacman-zfs-package-report" pre
printf '%s\n' 'alpha 1.1' 'beta 2.0' 'newpkg 0.1' > "$PACKAGES"
printf '%s\n' \
    '[ALPM] upgraded alpha (1.0 -> 1.1)' \
    '[ALPM] installed newpkg (0.1)' \
    '[ALPM] removed obsolete (3.0)' >> "$PACMAN_LOG"
"$ROOT/scripts/pacman-zfs-package-report" post
"$ROOT/scripts/pacman-zfs-be" post
expect_present snapshot "$POST_SNAPSHOT"
[[ ! -e "$WORKDIR/state/current" ]] || fail "marcador de transação não foi removido"

REPORT="$WORKDIR/reports/transactions/$TRANSACTION_ID.txt"
OPS="$WORKDIR/reports/transactions/$TRANSACTION_ID.alpm.log"
[[ -f "$REPORT" && -f "$OPS" ]] || fail "artefatos do relatório não foram publicados"
grep -Fq '  + newpkg 0.1' "$REPORT" || fail "pacote adicionado não apareceu no relatório"
grep -Fq '  - obsolete 3.0' "$REPORT" || fail "pacote removido não apareceu no relatório"
grep -Fq '  ~ alpha: 1.0 -> 1.1' "$REPORT" || fail "versão alterada não apareceu no relatório"
grep -Fq '[ALPM] upgraded alpha' "$OPS" || fail "eventos ALPM não foram capturados"
if grep -Fq 'preexisting-fixture' "$OPS"; then fail "cursor ALPM incluiu evento anterior à transação"; fi
"$ROOT/scripts/zfs-audit" verify "$TRANSACTION_ID"
AUDIT_OUTPUT="$("$ROOT/scripts/zfs-audit" show "$TRANSACTION_ID" 2>&1)" || {
    printf '%s\n' "$AUDIT_OUTPUT" >&2
    fail "zfs-audit show falhou"
}
grep -Fq 'Estado da integridade: VALIDA' <<< "$AUDIT_OUTPUT" || fail "auditoria não confirmou integridade"
log "PASS transação, propriedade ZBM, relatório ALPM e auditoria íntegra"

log "Testando snapshots periódicos e retenção real."
WEEKLY_OLD_1="$DEFAULT_BE@weekly-2000-W01"
WEEKLY_OLD_2="$DEFAULT_BE@weekly-2000-W02"
MONTHLY_OLD_1="$DEFAULT_BE@monthly-2000-01"
MONTHLY_OLD_2="$DEFAULT_BE@monthly-2000-02"
zfs snapshot "$WEEKLY_OLD_1"
sleep 1
zfs snapshot "$WEEKLY_OLD_2"
sleep 1
"$ROOT/scripts/zfs-periodic-snapshot" weekly --dry-run
expect_present snapshot "$WEEKLY_OLD_1"
"$ROOT/scripts/zfs-periodic-snapshot" weekly --apply
expect_absent snapshot "$WEEKLY_OLD_1"
expect_present snapshot "$WEEKLY_OLD_2"
zfs snapshot "$MONTHLY_OLD_1"
sleep 1
zfs snapshot "$MONTHLY_OLD_2"
sleep 1
"$ROOT/scripts/zfs-periodic-snapshot" monthly --dry-run
expect_present snapshot "$MONTHLY_OLD_1"
"$ROOT/scripts/zfs-periodic-snapshot" monthly --apply
expect_absent snapshot "$MONTHLY_OLD_1"
expect_present snapshot "$MONTHLY_OLD_2"

WEEKLY_COUNT="$(zfs list -H -t snapshot -o name "$DEFAULT_BE" | awk -v p="$DEFAULT_BE@weekly-" 'index($0, p) == 1 { n++ } END { print n + 0 }')"
MONTHLY_COUNT="$(zfs list -H -t snapshot -o name "$DEFAULT_BE" | awk -v p="$DEFAULT_BE@monthly-" 'index($0, p) == 1 { n++ } END { print n + 0 }')"
[[ "$WEEKLY_COUNT" == 2 && "$MONTHLY_COUNT" == 2 ]] || fail "retenção periódica não manteve dois snapshots por tipo"
log "PASS retenção semanal e mensal com ZFS real"

log "Testando retenção de BEs, snapshots pós-transação e dependências."
PACMAN_ZFS_BE_TEST_ACTIVE_ROOT="$OLD_BE_1"
export PACMAN_ZFS_BE_TEST_ACTIVE_ROOT
ACTIVE_OUTPUT="$("$ROOT/scripts/zfs-be-retention" --dry-run 2>&1)" || {
    printf '%s\n' "$ACTIVE_OUTPUT" >&2
    fail "retenção dry-run com BE ativo falhou"
}
grep -Fq "$OLD_BE_1 é o ambiente atualmente em uso." <<< "$ACTIVE_OUTPUT" ||
    fail "BE ativo não foi protegido"
expect_present filesystem "$OLD_BE_1"

PACMAN_ZFS_BE_TEST_ACTIVE_ROOT="$DEFAULT_BE"
export PACMAN_ZFS_BE_TEST_ACTIVE_ROOT
RETENTION_DRY_RUN="$("$ROOT/scripts/zfs-be-retention" --dry-run 2>&1)" || {
    printf '%s\n' "$RETENTION_DRY_RUN" >&2
    fail "retenção dry-run falhou"
}
grep -Fq "SIMULAÇÃO: remover $OLD_BE_1" <<< "$RETENTION_DRY_RUN" ||
    fail "BE automático mais antigo não foi selecionado"
grep -Fq "Snapshot de origem preservado por dependência ou hold: $ORIGIN_1" <<< "$RETENTION_DRY_RUN" ||
    fail "dependência do snapshot de origem não foi detectada"
grep -Fq "SIMULAÇÃO: remover $POST_OLD_1" <<< "$RETENTION_DRY_RUN" ||
    fail "snapshot pós-transação mais antigo não foi selecionado"
expect_present filesystem "$OLD_BE_1"
expect_present snapshot "$POST_OLD_1"

"$ROOT/scripts/zfs-be-retention" --apply
expect_absent filesystem "$OLD_BE_1"
expect_present filesystem "$OLD_BE_2"
expect_present filesystem "$TRANSACTION_BE"
expect_present filesystem "$DEPENDENT"
expect_present snapshot "$ORIGIN_1"
expect_present snapshot "$ORIGIN_2"
expect_absent snapshot "$POST_OLD_1"
expect_present snapshot "$POST_OLD_2"
expect_present snapshot "$POST_SNAPSHOT"

BE_COUNT="$(zfs list -H -r -t filesystem -o name "$ROOT_PARENT" | awk -v p="$ROOT_PARENT/be-pacman-" 'index($0, p) == 1 && index(substr($0, length(p) + 1), "/") == 0 { n++ } END { print n + 0 }')"
POST_COUNT="$(zfs list -H -r -t snapshot -o name "$ROOT_PARENT" | awk -v p='@post-pacman-' 'index($0, p) { n++ } END { print n + 0 }')"
[[ "$BE_COUNT" == 2 && "$POST_COUNT" == 2 ]] || fail "retenção de BEs/snapshots deixou contagem inesperada"
FINAL_AUDIT="$("$ROOT/scripts/zfs-audit" show "$TRANSACTION_ID" 2>&1)" || {
    printf '%s\n' "$FINAL_AUDIT" >&2
    fail "auditoria final falhou após retenção"
}
grep -Fq 'Estado da integridade: VALIDA' <<< "$FINAL_AUDIT" || fail "integridade falhou após retenção"
zpool status -x "$POOL" >/dev/null || fail "pool temporário não está saudável"
log "PASS retenção de BEs/snapshots, proteção do BE ativo e dependência de clone"
log "Todos os testes passaram; o pool será removido pelo cleanup."