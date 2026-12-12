#!/usr/bin/env bash
# Privacy gate: no private term in tracked files, file paths or commit messages,
# and only no-reply e-mail addresses in the history.
#
# Terms (one per line, case-insensitive, '#' comments):
#   ~/.config/sni-watchdog/privacy/denylist.txt
#   ~/.config/dev-conventions/privacy/denylist.txt
# Allowed exceptions (exact text that may appear although it contains a term,
# or an e-mail address that may appear in the history):
#   ~/.config/sni-watchdog/privacy/allowlist.txt
#
# Without any term the scan fails (exit 2) - a missing list must never look like
# a passed check. Only CI (CI=true) skips it. Binary files are listed as skipped.
set -euo pipefail
cd "$(dirname "$0")/.."

conf="${XDG_CONFIG_HOME:-$HOME/.config}"
[[ "$conf" == /* ]] || conf="$HOME/.config"
deny_files=("$conf/sni-watchdog/privacy/denylist.txt" "$conf/dev-conventions/privacy/denylist.txt")
allow_file="$conf/sni-watchdog/privacy/allowlist.txt"

read_list() { [ -r "$1" ] && grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' "$1" || true; }

mapfile -t terms < <(for f in "${deny_files[@]}"; do read_list "$f"; done | sort -u)
mapfile -t allow < <(read_list "$allow_file")

if [ "${#terms[@]}" -eq 0 ]; then
    if [ "${CI:-}" = "true" ]; then
        echo "– SKIP  privacy  no private terms in CI"
        exit 0
    fi
    echo "✘ privacy_scan.sh: no private terms found in ${deny_files[*]} (see CONTRIBUTING.md)" >&2
    exit 2
fi

found=0
strip_allowed() {
    local line="$1" a
    for a in "${allow[@]}"; do line="${line//"$a"/}"; done
    printf '%s' "$line"
}
report() { echo "✘ privacy: $1"; found=1; }

# 1. file contents and paths
while IFS= read -r -d '' file; do
    binary=0
    if [ -s "$file" ] && ! grep -Iq . "$file" 2>/dev/null; then
        echo "  skipped (binary): $file"
        binary=1
    fi
    for i in "${!terms[@]}"; do
        t="${terms[$i]}"
        if strip_allowed "$file" | grep -qiF -- "$t"; then report "term #$((i + 1)) in the path $file"; fi
        [ "$binary" -eq 1 ] && continue
        while IFS= read -r hit; do
            if strip_allowed "${hit#*:}" | grep -qiF -- "$t"; then report "term #$((i + 1)) in $file:${hit%%:*}"; fi
        done < <(grep -niF -- "$t" "$file" || true)
    done
done < <(git ls-files -z)

# 2. commit messages and tag annotations
msgs="$(git log --all --format=%B; git for-each-ref refs/tags --format='%(contents)')"
for i in "${!terms[@]}"; do
    if strip_allowed "$msgs" | grep -qiF -- "${terms[$i]}"; then
        report "term #$((i + 1)) in a commit message or tag annotation"
    fi
done

# 3. identities: author, committer, tagger
while IFS= read -r mail; do
    [ -z "$mail" ] && continue
    case "$mail" in
        *@users.noreply.github.com|noreply@github.com|noreply@anthropic.com) continue ;;
    esac
    printf '%s\n' "${allow[@]}" | grep -qxF -- "$mail" && continue
    report "e-mail address in the history is not a no-reply address (see git log --format='%ae %ce')"
done < <({ git log --all --format='%ae%n%ce'; git for-each-ref refs/tags --format='%(taggeremail:trim)'; } | tr -d '<>' | sort -u)

if [ "$found" -ne 0 ]; then
    exit 1
fi
echo "✔ PASS  privacy  ${#terms[@]} term(s), $(git ls-files | wc -l) file(s), history checked"
