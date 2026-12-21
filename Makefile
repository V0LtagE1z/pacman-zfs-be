.PHONY: check syntax config-test retention-test shellcheck

check: syntax config-test retention-test

syntax:
	@./tests/check-syntax.sh

config-test:
	@./tests/check-config.sh

retention-test:
	@./tests/check-retention-scope.sh

shellcheck:
	@command -v shellcheck >/dev/null 2>&1 || { echo "shellcheck is not installed" >&2; exit 127; }
	@shellcheck -x scripts/* lib/*.sh tests/*.sh
