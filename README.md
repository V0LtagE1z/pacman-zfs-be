# pacman-zfs-be

**Recovered source baseline — not yet an installable release.**

A set of Bash utilities and ALPM hooks for ZFS Boot Environment snapshots around Pacman transactions, package-change auditing, retention, and periodic snapshots.

The files in this repository were recovered from a working CachyOS installation. This first baseline intentionally preserves the existing implementation rather than silently refactoring it. It is a starting point for review, testing, configuration work, and packaging.

> **Warning:** Do not run an installer from this repository yet. No installer is included in this baseline. The scripts currently contain machine-specific assumptions, especially `ROOT_PARENT="zroot/ROOT"`.

## Components

| Component | Purpose |
|---|---|
| `scripts/pacman-zfs-be` | Creates a pre-transaction snapshot and a clone used as a pre-update Boot Environment; creates the post-transaction snapshot. |
| `scripts/pacman-zfs-package-report` | Captures package manifests, ALPM log events, package/version differences, and SHA-256 integrity metadata. |
| `scripts/zfs-be-retention` | Removes old automatically-created BEs and post-transaction snapshots, with dry-run and apply modes. |
| `scripts/zfs-periodic-snapshot` | Creates weekly/monthly snapshots and prunes older matching snapshots. |
| `scripts/zfs-audit` | Lists and displays transaction records, checks integrity, and reports whether associated ZFS objects still exist. |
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

## Current assumptions and limitations

This baseline reflects the original machine-specific implementation. In particular:

- Pacman/ALPM is required; this is not currently a general Linux package-manager integration.
- The scripts assume the root dataset is a direct child of `zroot/ROOT`.
- The active root dataset is expected to have `mountpoint=/` and `canmount=noauto`.
- The pre-transaction clone receives the `org.zfsbootmenu:description` property, so the BE presentation is tailored to ZFSBootMenu.
- Package-report state is stored under `/var/lib/pacman-zfs-be` and `/var/log/zfs-pacman`.
- The package reporter assumes Pacman and common utilities at their current paths, including `/usr/bin/pacman`.
- Weekly/monthly snapshots currently use `KEEP=1`; BE and post-transaction retention currently use `KEEP_BES=10` and `KEEP_POST=10`.
- The periodic snapshot script searches recursively below `zroot/ROOT` for matching weekly/monthly snapshot names. This behavior needs review before general use on systems with additional datasets or independently-created snapshots.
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
- [ ] Review hard-coded dataset and path assumptions.
- [ ] Move settings into a root-owned configuration file.
- [ ] Add preflight checks for pool, dataset layout, tools, and ZFSBootMenu metadata expectations.
- [ ] Add a safe, idempotent installer with backups and an uninstall path that preserves logs and transaction records.
- [ ] Add tests (including dry-run behavior) and ShellCheck validation.
- [ ] Decide project license before publishing.
- [ ] Test on a disposable ZFS system before tagging a release.

## License

No license has been selected yet. Do not assume the repository grants reuse rights until a license is added.
