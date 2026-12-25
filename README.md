# pacman-zfs-be

**Current release: [`v0.1.0-beta.1`](https://github.com/V0LtagE1z/pacman-zfs-be/releases/tag/v0.1.0-beta.1) (pre-release).**

A set of Bash utilities, ALPM hooks, and systemd timers for ZFS Boot Environment snapshots around Pacman transactions, package-change auditing, retention, and periodic snapshots.

The scripts were recovered from a working CachyOS installation and refactored around a shared, validated configuration. This first beta includes a staging-capable installer, a conservative uninstaller, mocked tests, CI, serialized runtime operations, package-change auditing, retention, and periodic snapshots. Validation includes the automated test suite, ShellCheck, the opt-in real-ZFS integration test, and a real Pacman transaction with ZFSBootMenu recovery on a disposable CachyOS/ZFS VM. This is an early beta: review the assumptions and limitations below and test on a disposable system before relying on it for important data.

> **Caution:** Do not deploy this on a system whose data you cannot risk. Start with `--dry-run`, then validate the complete workflow on a disposable ZFS system. The example configuration retains `ROOT_PARENT="zroot/ROOT"`; other layouts must be configured explicitly.

## Components

| Component | Purpose |
|---|---|
| `scripts/pacman-zfs-be` | Creates a pre-transaction snapshot and a clone used as a pre-update Boot Environment; creates the post-transaction snapshot. |
| `scripts/pacman-zfs-package-report` | Captures package manifests, ALPM log events, package/version differences, and SHA-256 integrity metadata. |
| `scripts/zfs-be-retention` | Removes old automatically-created BEs and post-transaction snapshots, with dry-run and apply modes. |
| `scripts/zfs-periodic-snapshot` | Creates weekly/monthly snapshots and prunes older matching snapshots. |
| `scripts/zfs-audit` | Lists and displays transaction records, checks integrity, and reports whether associated ZFS objects still exist. |
| `scripts/pacman-zfs-be-install` | Performs host preflight and installs scripts, hooks, and systemd units with backups and a managed-file manifest. |
| `scripts/pacman-zfs-be-uninstall` | Removes unchanged managed files, restores previous files, and preserves runtime data. |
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

## Concurrency and locking

Runtime operations that share transaction state or may modify ZFS objects use an
exclusive advisory lock at `$BE_STATE_DIR/operation.lock`. The pre/post transaction
hooks, package reporter, BE retention, and periodic snapshot routines share this
lock so their critical sections cannot overlap.

A periodic snapshot also checks `PACMAN_DB_LOCK_FILE` before querying ZFS. If
Pacman is running a transaction, the timer logs that the snapshot was skipped
and exits without creating or pruning snapshots. The default is
`/var/lib/pacman/db.lck`; set the option to the effective `DBPath/db.lck` when
Pacman's database path is customized. A stale Pacman lock also causes a skip:
resolve the stale Pacman lock safely before expecting periodic snapshots to run
again. Do not remove a lock file while Pacman is active.

This is process-level coordination for the supported hooks and tools. It does
not make arbitrary manual ZFS commands safe, and internal `pacman-zfs-be pre`
or `post` calls should be treated as hook operations rather than general
standalone commands.

## Configuration

The scripts load `/etc/pacman-zfs-be.conf` by default. For isolated testing,
`PACMAN_ZFS_BE_CONFIG_FILE` can point to a separate configuration file; the same
ownership and permission checks still apply. Start from
`config/pacman-zfs-be.conf.example`; its defaults preserve the recovered
CachyOS installation.

The configuration controls:

- `ROOT_PARENT`: parent dataset containing root Boot Environments.
- `BE_STATE_DIR` and `REPORT_BASE`: dedicated runtime-state and audit-storage directories. They must not overlap or point to shared system directories such as `/var/lib` or `/var/log`, or service-managed trees such as `/var/lib/pacman` and `/var/log/journal`; existing path components must not be symlinks or group/other-writable directories.
- `KEEP_BES`, `KEEP_POST`, `KEEP_WEEKLY`, and `KEEP_MONTHLY`: retention limits.
- `ZBM_INTEGRATION`: when true, marks automatic clones with the supported
  `org.zfsbootmenu:active=on` property to keep them eligible for the ZFSBootMenu list.
- `PACMAN_BIN` and `PACMAN_CONF_BIN`: Pacman executable paths.
- `PACMAN_DB_LOCK_FILE`: Pacman's database lock path; set it to the configured
  `DBPath/db.lck` when it differs from the default.
- `PACMAN_ZFS_PACKAGE_REPORT_BIN`: reporter path used by the audit tool. The
  source installer places the reporter at `/usr/local/bin/pacman-zfs-package-report`;
  a custom path must already contain the intended executable.

The configuration is sourced as Bash by privileged scripts. It must be a
regular file owned by root (when running as root) and not writable by group or
other users. Treat it as trusted administrator-controlled code. Storage paths
are validated separately: use dedicated, non-overlapping directories (the
defaults are `/var/lib/pacman-zfs-be` and `/var/log/zfs-pacman`), not shared
parents or service-managed trees such as `/var/lib/pacman` and
`/var/log/journal`. Symlinked and untrusted-owner path components are
rejected. Group/other-writable ancestors are rejected unless they are
root-owned sticky directories. `/var/log` is a stricter exception: it must be
root-owned and not world-writable, even when sticky.

The runtime state and report locations are configurable through `BE_STATE_DIR`
and `REPORT_BASE`. The installer's own management manifest remains at
`/var/lib/pacman-zfs-be/installer/`, and pre-install file backups remain under
`/var/backups/pacman-zfs-be/`; these paths are fixed and intentionally separate
from the transaction-state configuration. The active config path
(`/etc/pacman-zfs-be.conf`), ALPM hook destinations, systemd unit destinations,
and executable install destinations are also fixed by the source installer.

### ZFSBootMenu and writable recovery environments

When `ZBM_INTEGRATION=true`, the installer marks automatic clones with
`org.zfsbootmenu:active=on` so they remain eligible for the menu. This does
not, by itself, make the root filesystem writable.

With the traditional mkinitcpio `zfs` hook, the root mount defaults to
read-only unless the effective kernel command line contains the standalone
`rw` argument. Configure `rw` in the inherited
`org.zfsbootmenu:commandline` property on the BE parent (for example,
`zroot/ROOT`) so newly-created clones receive it. The installer checks the
active root dataset's effective property and warns when `rw` is absent; it
does not change ZFSBootMenu or kernel command-line settings automatically.
After booting a recovery BE, verify both `findmnt -no SOURCE,OPTIONS /`
and `zpool get readonly <pool>` before relying on write operations.

The test suite sets `PACMAN_ZFS_BE_TEST_MODE=1` to allow non-root execution of
mocked `--dry-run` cases for the periodic snapshot and BE retention scripts.
This flag never allows non-root `--apply` operations and is intended only for
tests.

## Installation

The installer is intended for an Arch Linux system using Pacman/ALPM and ZFS.
Run it from a checkout of this repository:

```bash
sudo bash ./scripts/pacman-zfs-be-install --dry-run
sudo bash ./scripts/pacman-zfs-be-install
```

The dry-run performs the host preflight without writing files. The real install
requires root, an imported ZFS pool, an existing `ROOT_PARENT` dataset, and an
active root dataset that is a direct child of `ROOT_PARENT` with
`mountpoint=/` and `canmount=noauto`. It also checks the configured Pacman
executables and required system tools.

If the machine uses a different dataset layout and has no configuration file
yet, copy the example first, edit `ROOT_PARENT`, and rerun the preflight:

```bash
sudo install -Dm0644 ./config/pacman-zfs-be.conf.example /etc/pacman-zfs-be.conf
sudoedit /etc/pacman-zfs-be.conf
sudo bash ./scripts/pacman-zfs-be-install --dry-run
```

The installer never overwrites an existing `/etc/pacman-zfs-be.conf`. On first
installation it creates that file from the example. Conflicting managed files
are backed up under `/var/backups/pacman-zfs-be/`; subsequent identical
installations do not create duplicate backups. The installer records the
checksums of its managed files under
`/var/lib/pacman-zfs-be/installer/`.

Before changing destinations, the installer saves their prior contents in a
temporary rollback directory and records each path in a write-ahead journal.
Ordinary command failures, `SIGINT`, and `SIGTERM` before the final manifest
commit trigger a rollback. A power loss or `SIGKILL` cannot run that trap: a
leftover `rollback.*` directory is therefore treated as an interrupted
installation, and both installer and uninstaller refuse to proceed. Inspect
its `touched.list`; for each listed path, restore the matching copy from the
rollback directory when present, or remove the target when no prior copy
exists. Keep any associated backup directory until recovery is verified.

Systemd units are installed but are not enabled automatically. To enable the
weekly and monthly timers immediately, run the installer with
`--enable-timers`, or enable them yourself after installation:

```bash
sudo systemctl enable --now zfs-snapshot-weekly.timer zfs-snapshot-monthly.timer
```

Because both timers use `Persistent=true`, enabling them can trigger a missed
calendar event. Review this behavior before enabling them on a system where
immediate catch-up snapshots are undesirable.

The installer also supports staging into an isolated root directory. This
is used by the automated installer tests and does not run host ZFS preflight.
The installer and uninstaller reject symbolic links in destination parent
components to prevent paths inside the staging root from escaping into the
host filesystem:

```bash
bash ./scripts/pacman-zfs-be-install --root /tmp/pacman-zfs-be-root
```

## Boot-time lock cleanup

`/etc/tmpfiles.d/pacman-zfs-be.conf` removes `/var/lib/pacman/db.lck` at boot,
because rollback BEs are snapshotted while Pacman holds that lock. Edit it if
you use a custom `DBPath`. On uninstall, a kept hook whose program was removed
is renamed to `*.hook.disabled`.

## Uninstallation

The installer places a standalone uninstaller at
`/usr/local/sbin/pacman-zfs-be-uninstall`:

```bash
sudo /usr/local/sbin/pacman-zfs-be-uninstall --dry-run
sudo /usr/local/sbin/pacman-zfs-be-uninstall
```

Use `--dry-run` first to preview which files would be removed, which previous
files would be restored, and which locally modified files would be preserved.

The uninstaller removes a managed file only when its checksum still matches
the installed manifest. Locally modified files are preserved. Files that
existed before installation are restored from the backup directory.

Uninstallation deliberately preserves `/etc/pacman-zfs-be.conf`,
`/var/lib/pacman-zfs-be`, `/var/log/zfs-pacman`, installer backups, ZFS
snapshots, datasets, and Boot Environments. It does not purge package
manifests, transaction reports, or logs. Review preserved locally modified
files manually; they are not removed automatically.

## Current assumptions and limitations

This project remains specifically a Pacman/ALPM integration, not a general
Linux package-manager abstraction.

- `ROOT_PARENT` is configurable; the active root dataset must be its direct
  child. This direct-child layout is checked by the installer and runtime hooks.
- The active root dataset is expected to have `mountpoint=/` and
  `canmount=noauto`.
- Weekly/monthly snapshots use `KEEP_WEEKLY=1` and `KEEP_MONTHLY=1` by default; BE and post-transaction retention use `KEEP_BES=10` and `KEEP_POST=10`.
- Weekly/monthly retention is scoped to the exact active root Boot Environment dataset; snapshots on sibling BEs, descendant datasets, or manually named snapshots are not candidates.
- The scripts snapshot the root/Boot Environment datasets; they do not automatically snapshot separately-mounted datasets such as `/home`, `/var/log`, or package caches.
- Weekly/monthly retention is intentionally per active Boot Environment dataset for the beta scope. It does not maintain a configurable set of snapshots across inactive BEs or arbitrary datasets.
- Pacman-specific integration assumes ALPM hooks and the configured Pacman executables. Other package managers are out of scope.
- The default Pacman lock path is `/var/lib/pacman/db.lck`; custom `DBPath` installations must set `PACMAN_DB_LOCK_FILE`.

These are explicit v0.1 beta boundaries, not promises of portability. Test on a disposable pool or VM before adapting this code to another system.

## Periodic schedule from the recovered system

| Timer | Calendar | Retention |
|---|---|---:|
| Weekly | Sunday at 03:00 | 1 matching snapshot |
| Monthly | First day of each month at 03:30 | 1 matching snapshot |

Both timers use `Persistent=true`.

## Real ZFS integration test (opt-in)

The `make check` target uses mocked responses to test the logic without performing real ZFS operations. To exercise snapshots, clones, properties, reports, and retention against a temporary pool, run:

```bash
sudo make integration-zfs
```

This test requires root, loaded ZFS modules, and `fallocate`. It preallocates a 1 GiB file under `/var/tmp` and creates a temporary pool named `pzbe_itest_<PID>` using that file as a vdev. It does not use existing disks or pools, does not mount the test dataset at `/`, and is not included in `make check`.

The test replaces `findmnt` only in the test-process environment so that the scripts identify the disposable dataset as the active root. The `zfs` and `zpool` operations are real. The test verifies the `org.zfsbootmenu:active=on` property, but it does **not** boot the computer from the clone or validate the ZFSBootMenu boot interface.

On normal completion, the script verifies the GUID of the pool it created, destroys only that pool, and removes the temporary directory. If the test is interrupted by `SIGKILL` or a power failure, the cleanup trap cannot run. In that case, inspect `zpool list`, `zpool status`, and the vdev path before attempting any manual cleanup. Never remove the vdev file while the pool is imported.

A file-backed vdev is suitable for isolated experiments, not production storage; see the [OpenZFS documentation on pool creation](https://openzfs.github.io/openzfs-docs/man/8/zpool-create.8.html).

## Repository status / next engineering steps

- [x] Recover the five active scripts.
- [x] Recover the five ALPM hooks.
- [x] Recover the four custom systemd units.
- [x] Centralize runtime configuration and validation.
- [x] Review hard-coded dataset and path assumptions and document the fixed install layout, configurable runtime paths, direct-child BE requirement, and Pacman-specific boundary.
- [x] Serialize runtime ZFS operations and skip periodic snapshots while Pacman holds its database lock.
- [x] Define per-active-BE periodic retention as the beta policy.
- [x] Move settings into a root-owned configuration file.
- [x] Add preflight checks for the imported pool, dataset layout, and required tools; use the documented ZFSBootMenu visibility property.
- [x] Add a safe, idempotent installer with backups and a conservative uninstaller that preserves logs and transaction records.
- [x] Add configuration, retention-scope, and mocked dry-run tests for periodic and BE retention.
- [x] Add ShellCheck validation target.
- [x] Adopt Apache License 2.0.
- [x] Run `make check`, `make shellcheck`, and `sudo make integration-zfs`.
- [x] Validate a real Pacman transaction and pre-transaction Boot Environment recovery through ZFSBootMenu on a disposable CachyOS/ZFS VM.

## License

This project is licensed under the Apache License, Version 2.0. See the [LICENSE](LICENSE) file for the full license text.
