#!/usr/bin/env bash
# Quality gates of this shell project: privacy and shell (shellcheck).
# The Python gates of the dev-conventions (format, lint, types, security,
# tests) do not apply - there is no Python code. See README "Deviations".
set -euo pipefail
cd "$(dirname "$0")/.."
command -v shellcheck >/dev/null || { echo "✘ check.sh: shellcheck missing (sudo apt install shellcheck)" >&2; exit 2; }

echo "══ sni-watchdog checks ══"
echo "▶ [1/2] privacy  tools/privacy_scan.sh"
tools/privacy_scan.sh
echo "▶ [2/2] shell  shellcheck"
mapfile -t files < <(git ls-files '*.sh' .githooks/pre-push)
shellcheck -S warning "${files[@]}"
echo "✔ PASS  shell  ${#files[@]} file(s)"
echo "DONE"
