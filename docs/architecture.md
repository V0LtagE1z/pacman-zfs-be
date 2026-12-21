# Architecture and recovery notes

## State flow

`pacman-zfs-be pre` creates:

- a snapshot named `pre-pacman-<id>` from the active root dataset;
- a clone named `be-pacman-<id>` under the configured root parent;
- a root-only state marker at `/var/lib/pacman-zfs-be/current` containing the source dataset, transaction ID, and clone dataset.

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

## Review items before portability work

1. Replace hard-coded `zroot/ROOT` assumptions with validated configuration; do not simply remove the guard.
2. Decide whether periodic snapshot pruning should operate only on the active root dataset or on a deliberately-defined dataset set. The current recursive search can encounter matching snapshots on descendants.
3. Make package-manager paths and package-manager integration explicit. The current reporter uses Pacman/ALPM and is not reusable as-is with apt/dpkg.
4. Define behavior for systems without ZFSBootMenu; the current clone description property is a ZFSBootMenu convention.
5. Test interrupted transactions, a transaction that aborts, failed post hooks, rotated/truncated Pacman logs, rollback booting into an older BE, and holds/clones that block deletion.
6. Consider locking around standalone/manual invocations. Pacman itself serializes package transactions, but scripts may also be run manually.
7. Keep logs, state files, package manifests, and per-machine snapshots out of the Git repository.

## Shared configuration

All scripts source `lib/common.sh` from the repository during development or
`/usr/local/libexec/pacman-zfs-be-common.sh` after installation. The shared
library loads `/etc/pacman-zfs-be.conf`, applies the recovered CachyOS
defaults, and validates dataset names, absolute paths, retention counts, and
the ZFSBootMenu integration toggle.

The configuration file is sourced as Bash by privileged scripts. The loader
rejects symlinks, non-regular files, files not owned by root when running as
root, and files writable by group or other users. It is trusted administrator
input, not a data-only format.

The original values for `ROOT_PARENT`, state locations, retention limits, and
ZFSBootMenu integration remain the defaults. Centralization does not yet make
the scripts fully portable without machine-specific testing.

## Configuration-related review items

1. The installer must place the shared library at
   `/usr/local/libexec/pacman-zfs-be-common.sh` and install the example
   configuration without overwriting an administrator's existing file.
2. The reporter and audit executable paths must agree with the installer's
   destination layout.
3. Periodic snapshot retention still searches recursively below
   `ROOT_PARENT`. The shared `KEEP_WEEKLY` and `KEEP_MONTHLY` settings do
   not imply per-Boot-Environment retention. This must be reviewed separately.
