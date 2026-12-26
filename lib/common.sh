#!/usr/bin/bash
# Shared configuration and validation for pacman-zfs-be.
# These globals are intentionally consumed by scripts sourcing this library.
# shellcheck disable=SC2034

pacman_zfs_be_config_error() {
    printf '[pacman-zfs-be] ERRO: %s\n' "$*" >&2
    return 1
}

pacman_zfs_be_valid_absolute_path() {
    local value="${1:-}"
    [[ "$value" == /* && "$value" != "/" && "$value" != */ &&
       "$value" != *"//"* && "$value" != *$'\n'* ]] || return 1
    [[ "$value" != *"/../"* && "$value" != */.. &&
       "$value" != *"/./"* && "$value" != */. ]]
}

# Validate writable ancestor permissions. /var/log is handled before the
# generic sticky-directory exception so a world-writable sticky /var/log
# cannot bypass the stricter logging-parent rule.
pacman_zfs_be_validate_storage_component_permissions() {
    local current="$1"
    local owner="$2"
    local mode="$3"
    local label="$4"

    if [[ "$current" == "/var/log" ]]; then
        if [[ "$owner" == "0" ]] && (( (8#$mode & 0002) == 0 )); then
            return 0
        fi
        pacman_zfs_be_config_error "$label usa /var/log, que precisa pertencer a root e não pode permitir escrita por outros."
        return 1
    fi

    (( (8#$mode & 0022) == 0 )) && return 0

    # A root-owned sticky directory prevents unprivileged users from
    # replacing entries they do not own.
    if [[ "$owner" == "0" ]] && (( (8#$mode & 01000) != 0 )); then
        return 0
    fi

    pacman_zfs_be_config_error "$label atravessa diretório gravável por grupo/outros sem proteção adequada: $current"
    return 1
}

# The test suite runs without privilege escalation. A root-owned private
# directory can be valid for the privileged runtime even when the invoking
# test user cannot search it; ownership and write-mode checks still apply.
pacman_zfs_be_storage_component_accessible() {
    local current="$1"
    local owner="$2"

    [[ -d "$current" ]] || return 1
    [[ -x "$current" ]] && return 0
    (( EUID != 0 )) && [[ "$owner" == "0" ]]
}

# Serialize state/ZFS operations that must not overlap. The lock lives beside
# the transaction marker so custom BE_STATE_DIR layouts use the same mutex.
pacman_zfs_be_acquire_runtime_lock() {
    local lock_file="${BE_STATE_DIR}/operation.lock"
    local owner mode saved_umask

    /usr/bin/install -d -m 0700 -- "$BE_STATE_DIR" || {
        pacman_zfs_be_config_error "Não foi possível criar BE_STATE_DIR para o lock: $BE_STATE_DIR"
        return 1
    }

    if [[ -e "$lock_file" || -L "$lock_file" ]]; then
        [[ -f "$lock_file" && ! -L "$lock_file" ]] || {
            pacman_zfs_be_config_error "Arquivo de lock não é regular ou é link simbólico: $lock_file"
            return 1
        }

        owner="$(/usr/bin/stat -c '%u' -- "$lock_file")" || return 1
        if [[ "$owner" != "0" && "$owner" != "$EUID" ]]; then
            pacman_zfs_be_config_error "Arquivo de lock pertence a outro usuário: $lock_file"
            return 1
        fi

        mode="$(/usr/bin/stat -c '%a' -- "$lock_file")" || return 1
        if (( (8#$mode & 0022) != 0 )); then
            pacman_zfs_be_config_error "Arquivo de lock permite escrita por grupo/outros: $lock_file"
            return 1
        fi
    fi

    saved_umask="$(umask)"
    umask 077
    if ! exec {PACMAN_ZFS_BE_LOCK_FD}> "$lock_file"; then
        umask "$saved_umask"
        pacman_zfs_be_config_error "Não foi possível abrir o arquivo de lock: $lock_file"
        return 1
    fi
    umask "$saved_umask"

    /usr/bin/chmod 0600 "$lock_file" || return 1
    /usr/bin/flock -x "$PACMAN_ZFS_BE_LOCK_FD" || {
        pacman_zfs_be_config_error "Não foi possível adquirir o lock de runtime: $lock_file"
        return 1
    }
}

pacman_zfs_be_pacman_lock_active() {
    [[ -e "$PACMAN_DB_LOCK_FILE" || -L "$PACMAN_DB_LOCK_FILE" ]]
}

# A rollback BE is in the active Pacman transaction window while both the
# Pacman database lock and the pre-transaction marker exist.
pacman_zfs_be_transaction_in_progress() {
    pacman_zfs_be_pacman_lock_active &&
        [[ -e "$BE_STATE_DIR/current" || -L "$BE_STATE_DIR/current" ]]
}

# These locations are shared system directories, not private storage roots.
# Point the configuration at a dedicated child directory instead.
pacman_zfs_be_validate_storage_path() {
    local path="$1"
    local label="$2"
    local current="/" component owner mode expected_owner
    local -a components=()
    local -a protected_paths=(
        / /bin /boot /dev /etc /home /lib /lib64 /media /mnt /opt /proc
        /root /run /sbin /srv /sys /tmp /usr /usr/bin /usr/lib
        /usr/local /usr/local/bin /usr/local/lib /usr/local/libexec
        /usr/local/sbin /usr/local/share /usr/sbin /usr/share
        /var /var/cache /var/lib /var/log /var/spool /var/tmp
    )
    # These are service-owned trees, not suitable storage roots or parents.
    local -a protected_service_paths=(
        /var/lib/AccountsService /var/lib/NetworkManager /var/lib/bluetooth
        /var/lib/containers /var/lib/dbus /var/lib/docker /var/lib/flatpak
        /var/lib/gdm /var/lib/libvirt /var/lib/pacman /var/lib/sddm
        /var/lib/sss /var/lib/systemd /var/lib/udisks2
        /var/log/audit /var/log/journal
    )

    local protected
    for protected in "${protected_paths[@]}"; do
        [[ "$path" != "$protected" ]] || {
            pacman_zfs_be_config_error "$label aponta para um diretório compartilhado do sistema: $path. Use um subdiretório dedicado."
            return 1
        }
    done
    for protected in "${protected_service_paths[@]}"; do
        if [[ "$path" == "$protected" || "$path" == "$protected/"* ]]; then
            pacman_zfs_be_config_error "$label aponta para uma árvore gerenciada por serviço do sistema: $path."
            return 1
        fi
    done

    expected_owner=0
    (( EUID == 0 )) || expected_owner="$EUID"

    IFS='/' read -r -a components <<< "${path#/}"
    for component in "${components[@]}"; do
        [[ -n "$component" ]] || continue
        current="${current%/}/$component"

        [[ ! -L "$current" ]] || {
            pacman_zfs_be_config_error "$label atravessa um link simbólico: $current"
            return 1
        }
        [[ -e "$current" ]] || continue
        [[ -d "$current" ]] || {
            pacman_zfs_be_config_error "$label contém um componente que não é diretório: $current"
            return 1
        }

        owner="$(/usr/bin/stat -c '%u' -- "$current")" || {
            pacman_zfs_be_config_error "Não foi possível consultar o proprietário de $current."
            return 1
        }
        if [[ "$owner" != "0" && "$owner" != "$expected_owner" ]]; then
            pacman_zfs_be_config_error "$label contém diretório pertencente a outro usuário: $current"
            return 1
        fi
        pacman_zfs_be_storage_component_accessible "$current" "$owner" || {
            pacman_zfs_be_config_error "$label contém um componente que não é acessível ao contexto de execução: $current"
            return 1
        }

        mode="$(/usr/bin/stat -c '%a' -- "$current")" || {
            pacman_zfs_be_config_error "Não foi possível consultar as permissões de $current."
            return 1
        }
        pacman_zfs_be_validate_storage_component_permissions \
            "$current" "$owner" "$mode" "$label" || return 1
    done
}

pacman_zfs_be_validate_count() {
    local variable="$1"
    local value="${!variable}"

    [[ "$value" =~ ^[0-9]{1,6}$ ]] ||
        { pacman_zfs_be_config_error "$variable deve ser um inteiro entre 1 e 999999."; return 1; }

    value="$((10#$value))"
    (( value >= 1 )) ||
        { pacman_zfs_be_config_error "$variable deve ser maior que zero."; return 1; }

    printf -v "$variable" '%s' "$value"
}

pacman_zfs_be_load_config() {
    local config_file="${1:-${PACMAN_ZFS_BE_CONFIG_FILE:-/etc/pacman-zfs-be.conf}}"
    local owner mode component
    local -a root_components=()

    # Defaults preserve the recovered CachyOS configuration.
    ROOT_PARENT="zroot/ROOT"
    BE_STATE_DIR="/var/lib/pacman-zfs-be"
    REPORT_BASE="/var/log/zfs-pacman"
    KEEP_BES=10
    KEEP_POST=10
    KEEP_WEEKLY=1
    KEEP_MONTHLY=1
    ZBM_INTEGRATION=true
    PACMAN_BIN="/usr/bin/pacman"
    PACMAN_CONF_BIN="/usr/bin/pacman-conf"
    PACMAN_DB_LOCK_FILE="/var/lib/pacman/db.lck"
    PACMAN_ZFS_PACKAGE_REPORT_BIN="/usr/local/bin/pacman-zfs-package-report"

    if [[ -e "$config_file" || -L "$config_file" ]]; then
        [[ -f "$config_file" && ! -L "$config_file" && -r "$config_file" ]] ||
            { pacman_zfs_be_config_error "Configuração não é um arquivo regular legível: $config_file"; return 1; }

        owner="$(/usr/bin/stat -c '%u' -- "$config_file")" ||
            { pacman_zfs_be_config_error "Não foi possível verificar o proprietário de $config_file."; return 1; }
        mode="$(/usr/bin/stat -c '%a' -- "$config_file")" ||
            { pacman_zfs_be_config_error "Não foi possível verificar as permissões de $config_file."; return 1; }

        if (( EUID == 0 )) && [[ "$owner" != "0" ]]; then
            pacman_zfs_be_config_error "A configuração precisa pertencer a root: $config_file"
            return 1
        fi
        if (( (8#$mode & 0022) != 0 )); then
            pacman_zfs_be_config_error "A configuração não pode permitir escrita por grupo/outros: $config_file"
            return 1
        fi

        # This file is administrator-controlled Bash, not a data-only format.
        # shellcheck disable=SC1090
        source "$config_file" ||
            { pacman_zfs_be_config_error "Falha ao carregar $config_file."; return 1; }
    elif [[ "$config_file" != "/etc/pacman-zfs-be.conf" ]]; then
        pacman_zfs_be_config_error "Arquivo de configuração não encontrado: $config_file"
        return 1
    fi

    [[ "$ROOT_PARENT" =~ ^[A-Za-z0-9_.:-]+(/[A-Za-z0-9_.:-]+)*$ ]] ||
        { pacman_zfs_be_config_error "ROOT_PARENT inválido: $ROOT_PARENT"; return 1; }

    IFS='/' read -r -a root_components <<< "$ROOT_PARENT"
    for component in "${root_components[@]}"; do
        [[ "$component" != "." && "$component" != ".." ]] ||
            { pacman_zfs_be_config_error "ROOT_PARENT contém um componente inválido: $component"; return 1; }
    done

    pacman_zfs_be_valid_absolute_path "$BE_STATE_DIR" ||
        { pacman_zfs_be_config_error "BE_STATE_DIR deve ser um caminho absoluto válido."; return 1; }
    pacman_zfs_be_valid_absolute_path "$REPORT_BASE" ||
        { pacman_zfs_be_config_error "REPORT_BASE deve ser um caminho absoluto válido."; return 1; }
    pacman_zfs_be_valid_absolute_path "$PACMAN_BIN" ||
        { pacman_zfs_be_config_error "PACMAN_BIN deve ser um caminho absoluto."; return 1; }
    pacman_zfs_be_valid_absolute_path "$PACMAN_CONF_BIN" ||
        { pacman_zfs_be_config_error "PACMAN_CONF_BIN deve ser um caminho absoluto."; return 1; }
    pacman_zfs_be_valid_absolute_path "$PACMAN_DB_LOCK_FILE" ||
        { pacman_zfs_be_config_error "PACMAN_DB_LOCK_FILE deve ser um caminho absoluto."; return 1; }
    pacman_zfs_be_valid_absolute_path "$PACMAN_ZFS_PACKAGE_REPORT_BIN" ||
        { pacman_zfs_be_config_error "PACMAN_ZFS_PACKAGE_REPORT_BIN deve ser um caminho absoluto."; return 1; }

    pacman_zfs_be_validate_storage_path "$BE_STATE_DIR" "BE_STATE_DIR" || return 1
    pacman_zfs_be_validate_storage_path "$REPORT_BASE" "REPORT_BASE" || return 1

    if [[ "$BE_STATE_DIR" == "$REPORT_BASE" ||
          "$BE_STATE_DIR" == "$REPORT_BASE/"* ||
          "$REPORT_BASE" == "$BE_STATE_DIR/"* ]]; then
        pacman_zfs_be_config_error "BE_STATE_DIR e REPORT_BASE não podem ser iguais nem conter um ao outro."
        return 1
    fi

    pacman_zfs_be_validate_count KEEP_BES || return 1
    pacman_zfs_be_validate_count KEEP_POST || return 1
    pacman_zfs_be_validate_count KEEP_WEEKLY || return 1
    pacman_zfs_be_validate_count KEEP_MONTHLY || return 1

    case "$ZBM_INTEGRATION" in
        true|false) ;;
        *)
            pacman_zfs_be_config_error "ZBM_INTEGRATION aceita somente true ou false."
            return 1
            ;;
    esac
}

# Return success only for weekly/monthly snapshots belonging to one exact
# Boot Environment dataset. This also protects callers fed recursive listings.
pacman_zfs_be_is_periodic_snapshot_for_dataset() {
    local snapshot="${1:-}"
    local dataset="${2:-}"
    local kind="${3:-}"

    [[ -n "$snapshot" && -n "$dataset" ]] || return 1

    case "$kind" in
        weekly)
            [[ "$snapshot" == "${dataset}"@weekly-* ]]
            ;;
        monthly)
            [[ "$snapshot" == "${dataset}"@monthly-* ]]
            ;;
        *)
            return 1
            ;;
    esac
}


# Clones inherit from the parent dataset, not from their origin, so a property
# set only on the root dataset must be copied by hand.
pacman_zfs_be_local_property() {
    local source
    source="$(zfs get -H -o source "$2" "$1")" || return 1
    [[ "$source" == local || "$source" == received ]] || return 0
    zfs get -H -o value "$2" "$1"
}

# A BE clones only the root dataset: paths on another filesystem are not rolled back.
pacman_zfs_be_check_layout() {
    local root_ds="$1" path source db_path
    db_path="$("$PACMAN_CONF_BIN" DBPath)" || return 1
    local -a paths=(/usr "$db_path")
    # ZFSBootMenu loads the kernel from the BE itself.
    [[ "$ZBM_INTEGRATION" != "true" ]] || paths+=(/boot)
    for path in "${paths[@]}"; do
        source="$(findmnt --noheadings --output SOURCE --target "$path")" || return 1
        [[ "$source" == "$root_ds" ]] || {
            printf '[pacman-zfs-be] %s está em %s, fora da raiz %s; o rollback ficaria inconsistente.\n' \
                "$path" "$source" "$root_ds" >&2
            return 1
        }
    done
}

# ZFS initramfs hooks commonly default to a read-only root unless the
# kernel command line contains a standalone "rw" token.
pacman_zfs_be_kcl_has_rw() {
    local commandline="${1:-}"
    [[ "$commandline" =~ (^|[[:space:]])rw([[:space:]]|$) ]]
}
