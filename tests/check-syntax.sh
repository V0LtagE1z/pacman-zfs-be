#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
failed=0

for script in "$ROOT"/scripts/* "$ROOT"/lib/*.sh "$ROOT"/tests/*.sh; do
    [[ -f "$script" ]] || continue
    if bash -n "$script"; then
        printf 'PASS %s\n' "${script#"$ROOT"/}"
    else
        printf 'FAIL %s\n' "${script#"$ROOT"/}" >&2
        failed=1
    fi
done

exit "$failed"
