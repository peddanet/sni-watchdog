#!/usr/bin/env bash
# Quality gate: shellcheck over all shell files of the repository.
set -euo pipefail
cd "$(dirname "$0")/.."
command -v shellcheck >/dev/null || { echo "✘ check.sh: shellcheck missing (sudo apt install shellcheck)" >&2; exit 2; }
mapfile -t files < <(git ls-files '*.sh')
shellcheck -S warning "${files[@]}"
echo "✔ PASS  shell  ${#files[@]} file(s)"
