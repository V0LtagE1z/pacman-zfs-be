.PHONY: check syntax config-test shellcheck

check: syntax config-test

syntax:
	@./tests/check-syntax.sh

config-test:
	@./tests/check-config.sh

shellcheck:
	@command -v shellcheck >/dev/null 2>&1 || { echo "shellcheck is not installed" >&2; exit 127; }
	@shellcheck scripts/* lib/*.sh tests/*.sh
