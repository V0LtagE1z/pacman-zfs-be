.PHONY: check syntax config-test retention-test periodic-dry-run-test be-retention-dry-run-test installer-test audit-fixes-test shellcheck integration-zfs

check: syntax config-test retention-test periodic-dry-run-test be-retention-dry-run-test installer-test audit-fixes-test

syntax:
	@./tests/check-syntax.sh

config-test:
	@./tests/check-config.sh

retention-test:
	@./tests/check-retention-scope.sh

periodic-dry-run-test:
	@./tests/check-periodic-dry-run.sh

be-retention-dry-run-test:
	@./tests/check-zfs-be-retention.sh

audit-fixes-test:
	@bash ./tests/check-audit-fixes.sh

installer-test:
	@bash ./tests/check-installer.sh

shellcheck:
	@command -v shellcheck >/dev/null 2>&1 || { echo "shellcheck is not installed" >&2; exit 127; }
	@shellcheck -x scripts/* lib/*.sh tests/*.sh

integration-zfs:
	@./tests/integration-zfs.sh --confirm-file-vdev
