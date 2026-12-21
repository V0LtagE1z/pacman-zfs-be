.PHONY: check syntax shellcheck

check: syntax

syntax:
	@./tests/check-syntax.sh

shellcheck:
	@command -v shellcheck >/dev/null 2>&1 || { echo "shellcheck is not installed" >&2; exit 127; }
	@shellcheck scripts/*
