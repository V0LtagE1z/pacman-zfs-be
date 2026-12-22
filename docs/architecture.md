# Architecture and recovery notes

## State flow

`pacman-zfs-be pre` creates:

- a snapshot named `pre-pacman-<id>` from the active root dataset;
- a clone named `be-pacman-<id>` under the configured root parent;
- a root-only state marker at `$BE_STATE_DIR/current` containing the source dataset, transaction ID, and clone dataset;
- an exclusive operation lock at `$BE_STATE_DIR/operation.lock` shared by the runtime scripts.

`pacman-zfs-package-report pre` reads that marker and records the package list before the transaction, Pacman log path/device/inode/byte offset, and start time. The post action captures the package list and ALPM log entries, computes additions/removals/version changes, archives manifests, writes integrity metadata, and publishes the checksum manifest last.

`pacman-zfs-be post` creates `post-pacman-<id>` on the original root dataset and removes the current marker.

## Retention

`zfs-be-retention` defaults to `--dry-run`; the Pacman hook invokes `--apply`. It considers direct children matching `be-pacman-*` and snapshots matching `@post-pacman-*` below the configured root parent. Before destructive operations it uses ZFS destroy dry-run checks and stops conservatively when a BE is active or an object cannot safely be destroyed.

## Audit commands

- `zfs-audit list [--verify]`
- `zfs-audit show <ID>`
- `zfs-audit files <ID>`
- `zfs-audit verify [ID|--all]`
- `zfs-audit baseline <ID>`

`baseline` writes integrity metadata for a historical report that did not previously have a checksum. It records the current state; it cannot prove that historical files were never modified before the baseline was made.

## Portability scope and design decisions

These are explicit boundaries for the beta, not claims of support for arbitrary
Linux/ZFS layouts.

1. **Dataset layout:** `ROOT_PARENT` is configurable. The active root BE must
   be a direct child with `mountpoint=/` and `canmount=noauto`. The real-ZFS
   integration test uses a temporary pool and a non-default
   `$POOL/ROOT` parent. The package scripts reject nested active-root datasets.
2. **Periodic retention policy:** weekly/monthly snapshots are intentionally
   scoped to the exact active root BE dataset. This is the selected beta policy;
   an explicit configurable dataset set is not planned for this first release.
   Inactive BEs and separately-mounted child datasets keep their own ZFS objects
   but are not automatically covered by this periodic scheduler.
3. **Package-manager boundary:** the project supports Pacman/ALPM hooks only.
   The reporter is Pacman-specific and is not reusable as-is with apt/dpkg.
4. **ZFSBootMenu integration:** `ZBM_INTEGRATION=false` is covered by the
   real-ZFS integration test and leaves the optional ZFSBootMenu property
   unset. With integration enabled, clones receive the documented
   `org.zfsbootmenu:active=on` property. Booting a recovery BE through
   ZFSBootMenu has been validated on a disposable CachyOS/ZFS VM. Supporting
   boot selection through other boot managers is outside the beta's tested
   scope; disabling the property does not configure an alternative boot menu.
5. **Failure/recovery scope:** the disposable-pool integration test injects
   failures in clone creation, ZFSBootMenu property assignment, and
   post-snapshot creation; verifies cleanup/retry behavior; simulates an
   interruption between pre and post hooks; and tests pacman.log replacement
   and truncation. The manual VM test validates an actual recovery boot.
   These checks do not simulate a physical power loss or every possible
   Pacman hook-abort sequence.
6. **Concurrency:** runtime scripts use an exclusive `flock` under
   `$BE_STATE_DIR`. Pacman hooks share it with retention and periodic
   snapshots; periodic snapshots also skip while `PACMAN_DB_LOCK_FILE` exists.
   The default Pacman lock path is `/var/lib/pacman/db.lck`; custom DBPath
   layouts must configure it. This protects the supported scripts, not
   arbitrary direct ZFS commands.
7. **Persistent data:** logs, state files, package manifests, and per-machine
   snapshots remain outside the Git repository. `.gitignore` excludes the
   runtime data patterns used by the project.

The source installer has a fixed Arch-style layout: configuration at
`/etc/pacman-zfs-be.conf`, ALPM hooks under
`/usr/share/libalpm/hooks/`, helper executables under
`/usr/local/{libexec,bin,sbin}/`, systemd units under
`/etc/systemd/system/`, management metadata under
`/var/lib/pacman-zfs-be/installer/`, and backups under
`/var/backups/pacman-zfs-be/`. `BE_STATE_DIR` and `REPORT_BASE` are
configurable, but do not relocate these installer-managed destinations.
Pacman log discovery uses `pacman-conf LogFile` and falls back to
`/var/log/pacman.log` when the configured query returns no path.

## Shared configuration

All scripts source `lib/common.sh` from the repository during development or
`/usr/local/libexec/pacman-zfs-be-common.sh` after installation. The shared
library loads `/etc/pacman-zfs-be.conf`, applies the recovered CachyOS
defaults, and validates dataset names, absolute paths, retention counts, and
the ZFSBootMenu integration toggle.

The configuration file is sourced as Bash by privileged scripts. The loader
rejects symlinks, non-regular files, files not owned by root when running as
root, and files writable by group or other users. Runtime storage paths must be
dedicated and non-overlapping; shared system directories and known service-managed
trees such as `/var/lib/pacman` and `/var/log/journal` are rejected. Symlinked
ancestors are rejected. Group/other-writable ancestors are rejected unless they
are root-owned sticky directories. `/var/log` is a stricter exception: it must
be root-owned and not world-writable, even when sticky. The Pacman database lock
path is separately configurable through `PACMAN_DB_LOCK_FILE`.
The configuration is trusted administrator input, not a data-only format.

The recovered CachyOS values for `ROOT_PARENT`, state locations, retention
limits, and ZFSBootMenu integration remain the defaults. Centralization makes
these runtime values configurable but does not change the fixed installer
layout or remove the documented ZFS/ALPM requirements.

## Installer and uninstall safety

The source-tree installer copies the shared library, runtime scripts, ALPM hooks,
systemd units, standalone uninstaller, and example configuration reference to
their fixed system destinations. These destinations match the absolute paths
embedded in the hook and unit files.

For a real installation it loads and validates the active administrator
configuration before writing files. It checks that the ZFS root parent exists,
that the active root dataset is a direct child with `mountpoint=/` and
`canmount=noauto`, and that configured Pacman executables and required
system commands are available. It does not create or destroy snapshots during
installation. ZFSBootMenu integration is controlled by `ZBM_INTEGRATION`. When enabled,
automatic clones receive the documented `org.zfsbootmenu:active=on` property.
ZFSBootMenu uses this property to control Boot Environment visibility; setting
it locally to `on` prevents an inherited `off` value from hiding a rollback BE.

Files at managed destinations are backed up before replacement unless their
checksums and ownership/mode prove that they are unchanged files from a prior
installer run. The manifest at
`/var/lib/pacman-zfs-be/installer/managed-files.sha256` records the exact
installed file contents. Backups are stored below
`/var/backups/pacman-zfs-be/<timestamp>/`.

The active `/etc/pacman-zfs-be.conf` is created only when absent and is never
part of the managed-file manifest. The installer also records the pre-install
enabled/active state of the two systemd timers so the uninstaller can restore
that state.

For writable recovery boots with the traditional mkinitcpio `zfs` hook, the
effective `org.zfsbootmenu:commandline` must contain a standalone `rw`
argument. The installer reports a warning if the active root's effective
property lacks it; it does not rewrite boot configuration. The local
`org.zfsbootmenu:active=on` clone property controls menu eligibility, not
mount mode.

Before replacing managed paths, the installer snapshots every existing target
under a private `rollback.*` directory and appends each write intent to
`touched.list`, syncing the journal before modifying the destination. Normal
command errors and catchable termination signals before manifest commit invoke
rollback. A power loss or `SIGKILL` can leave the journal behind; the installer
and uninstaller then refuse to run until the operator restores each touched
path from its saved copy, or removes it when no prior copy exists.

The standalone uninstaller removes only files whose checksums still match the
manifest. It restores the newest backup for a replaced pre-existing file. A
locally modified file is left in place. Configuration, state markers, package
manifests, transaction reports, logs, ZFS snapshots, datasets, Boot
Environments, and backups are intentionally outside the uninstall scope.

The `--root DIR` mode stages installation or tests uninstallation in an
isolated filesystem tree. It deliberately skips host ZFS and systemd checks
and must not be confused with a real host preflight. Both tools reject
symbolic links in destination parent components so an intermediate link
cannot redirect operations outside the staging root.

## Configuration-related review items

1. The installer places the shared library at
   `/usr/local/libexec/pacman-zfs-be-common.sh` and installs the example
   configuration without overwriting an administrator's existing file.
2. The reporter and audit executable paths are fixed to the installer's
   destination layout.
3. The periodic snapshot and BE retention scripts can use
   `PACMAN_ZFS_BE_TEST_MODE=1` only for unprivileged `--dry-run` execution in
   tests. The flag never permits an unprivileged `--apply` operation.
4. The shared runtime lock is created at `$BE_STATE_DIR/operation.lock` with
   root-only permissions on production systems. Uninstallation preserves the
   state directory, including this lock file.

## Real ZFS integration test

`make integration-zfs` is an opt-in, root-only test and is intentionally
excluded from the default `make check` target. It creates a preallocated
1 GiB regular-file vdev under `/var/tmp`, builds a uniquely named temporary
pool, and exercises transaction, package-report, periodic-snapshot, and
retention paths with real ZFS commands.

A test-local `findmnt` shim reports the disposable root dataset to the
scripts. No test dataset is mounted over the host root, and no existing pool
or physical disk is passed to `zpool create`. The script records the created
pool GUID and only destroys the pool when that GUID still matches. The file
vdev and temporary directory are preserved if cleanup cannot establish that
it is safe.

This automated test validates ZFS object operations and metadata; it does not
boot into a clone or exercise the ZFSBootMenu user interface. That boot path
was validated separately on a disposable CachyOS/ZFS VM: the pre-transaction
BE booted through ZFSBootMenu, mounted read-write, did not contain the package
installed by the test transaction, and the system was then returned to the
original BE. This manual validation is distinct from the automated
file-backed-vdev integration test.
