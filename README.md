# pacman-zfs-be

**Recovered source baseline — not yet an installable release.**

A set of Bash utilities and ALPM hooks for ZFS Boot Environment snapshots around Pacman transactions, package-change auditing, retention, and periodic snapshots.

The files in this repository were recovered from a working CachyOS installation. This first baseline intentionally preserves the existing implementation rather than silently refactoring it. It is a starting point for review, testing, configuration work, and packaging.

> **Warning:** Do not run an installer from this repository yet. No installer is included in this baseline. The default configuration preserves machine-specific values such as `ROOT_PARENT="zroot/ROOT"`; adjust the configuration before using another layout.

## Components

| Component | Purpose |
|---|---|
| `scripts/pacman-zfs-be` | Creates a pre-transaction snapshot and a clone used as a pre-update Boot Environment; creates the post-transaction snapshot. |
| `scripts/pacman-zfs-package-report` | Captures package manifests, ALPM log events, package/version differences, and SHA-256 integrity metadata. |
| `scripts/zfs-be-retention` | Removes old automatically-created BEs and post-transaction snapshots, with dry-run and apply modes. |
| `scripts/zfs-periodic-snapshot` | Creates weekly/monthly snapshots and prunes older matching snapshots. |
| `scripts/zfs-audit` | Lists and displays transaction records, checks integrity, and reports whether associated ZFS objects still exist. |
| `lib/common.sh` | Loads and validates shared configuration for all scripts. |
| `config/` | Example system configuration. |
| `hooks/` | ALPM hooks for pre/post transaction actions and retention. |
| `systemd/` | Weekly and monthly oneshot services and persistent timers. |

## Pacman transaction sequence

1. `00-zfs-be-pre.hook`: create the pre-transaction Boot Environment.
2. `10-zfs-package-report-pre.hook`: save the package manifest and Pacman log cursor.
3. Pacman performs the transaction.
4. `99-zfs-package-report-post.hook`: write the package-change report and checksums.
5. `zz-zfs-be-post.hook`: create the post-transaction snapshot.
6. `zzzz-zfs-be-retention.hook`: apply BE and post-snapshot retention.

The two pre-transaction hooks use `AbortOnFail`. The post-transaction hooks do not.

## Configuration

The scripts load `/etc/pacman-zfs-be.conf` by default. For isolated testing,
`PACMAN_ZFS_BE_CONFIG_FILE` can point to a separate configuration file; the same
ownership and permission checks still apply. Start from
`config/pacman-zfs-be.conf.example`; its defaults preserve the recovered
CachyOS installation.

The configuration controls:

- `ROOT_PARENT`: parent dataset containing root Boot Environments.
- `BE_STATE_DIR` and `REPORT_BASE`: runtime state and audit storage paths.
- `KEEP_BES`, `KEEP_POST`, `KEEP_WEEKLY`, and `KEEP_MONTHLY`: retention limits.
- `ZBM_INTEGRATION`: whether pre-transaction clones receive the
  `org.zfsbootmenu:description` property.
- `PACMAN_BIN` and `PACMAN_CONF_BIN`: Pacman executable paths.
- `PACMAN_ZFS_PACKAGE_REPORT_BIN`: installed reporter path used by the audit tool.

The configuration is sourced as Bash by privileged scripts. It must be a
regular file owned by root (when running as root) and not writable by group or
other users. Treat it as trusted administrator-controlled code.

The test suite sets `PACMAN_ZFS_BE_TEST_MODE=1` to allow non-root execution of
mocked `--dry-run` cases for the periodic snapshot and BE retention scripts.
This flag never allows non-root `--apply` operations and is intended only for
tests.

## Current assumptions and limitations

This project remains specifically a Pacman/ALPM integration, not a general
Linux package-manager abstraction.

- The configured root dataset parent must contain the active root dataset as a
  direct child.
- The active root dataset is expected to have `mountpoint=/` and
  `canmount=noauto`.
- Weekly/monthly snapshots use `KEEP_WEEKLY=1` and `KEEP_MONTHLY=1` by default; BE and post-transaction retention use `KEEP_BES=10` and `KEEP_POST=10`.
- Weekly/monthly retention is scoped to the exact active root Boot Environment dataset; snapshots on sibling BEs, descendant datasets, or manually named snapshots are not candidates.
- The scripts snapshot the root/Boot Environment datasets; they do not automatically snapshot separately-mounted datasets such as `/home`, `/var/log`, or package caches.

These are documented observations, not promises of portability. Test on a disposable pool or VM before adapting this code to another system.

## Periodic schedule from the recovered system

| Timer | Calendar | Retention |
|---|---|---:|
| Weekly | Sunday at 03:00 | 1 matching snapshot |
| Monthly | First day of each month at 03:30 | 1 matching snapshot |

Both timers use `Persistent=true`.

## Repository status / next engineering steps

- [x] Recover the five active scripts.
- [x] Recover the five ALPM hooks.
- [x] Recover the four custom systemd units.
- [x] Centralize runtime configuration and validation.
- [ ] Review hard-coded dataset and path assumptions.
- [ ] Move settings into a root-owned configuration file.
- [ ] Add preflight checks for pool, dataset layout, tools, and ZFSBootMenu metadata expectations.
- [ ] Add a safe, idempotent installer with backups and an uninstall path that preserves logs and transaction records.
- [x] Add configuration, retention-scope, and mocked dry-run tests for periodic and BE retention.
- [x] Add ShellCheck validation target.
- [ ] Decide project license before publishing.
- [ ] Test on a disposable ZFS system before tagging a release.

## License

No license has been selected yet. Do not assume the repository grants reuse rights until a license is added.
