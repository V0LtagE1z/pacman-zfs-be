.PHONY: check syntax config-test retention-test periodic-dry-run-test shellcheck

check: syntax config-test retention-test periodic-dry-run-test

syntax:
	@./tests/check-syntax.sh

config-test:
	@./tests/check-config.sh

retention-test:
	@./tests/check-retention-scope.sh

periodic-dry-run-test:
	@./tests/check-periodic-dry-run.sh

shellcheck:
	@command -v shellcheck >/dev/null 2>&1 || { echo "shellcheck is not installed" >&2; exit 127; }
	@shellcheck -x scripts/* lib/*.sh tests/*.sh
