# Contributing

## Set-up (once per clone, normal user)

~~~bash
git config core.hooksPath .githooks
mkdir -p ~/.config/sni-watchdog/privacy
cp --update=none examples/privacy/denylist.sample.txt ~/.config/sni-watchdog/privacy/denylist.txt
cp --update=none examples/privacy/allowlist.sample.txt ~/.config/sni-watchdog/privacy/allowlist.txt
chmod 600 ~/.config/sni-watchdog/privacy/*.txt
~~~

Then replace the sample terms in `denylist.txt` with your own private terms
(real name, host names, private folder names, local IP ranges). Without terms
the privacy scan fails on purpose.

## Local files of a developer

| Path | Written by | Sample in the repository | Needed for |
|---|---|---|---|
| `~/.config/sni-watchdog/privacy/denylist.txt` | you | `examples/privacy/denylist.sample.txt` | privacy scan |
| `~/.config/sni-watchdog/privacy/allowlist.txt` | you | `examples/privacy/allowlist.sample.txt` | privacy scan exceptions |
| `~/.config/dev-conventions/privacy/denylist.txt` | you (optional, shared by all projects) | - | privacy scan |
| `${XDG_STATE_HOME:-~/.local/state}/sni-watchdog/` | the watchdog | - | log, diagnoses, state |
| `~/.config/systemd/user/sni-watchdog.{service,timer}` | install commands in README | `systemd/` | running the watchdog |

The folders follow the XDG base directory specification:
<https://specifications.freedesktop.org/basedir-spec/latest/>.

## Checks

~~~bash
tools/check.sh
~~~

Runs the privacy scan and shellcheck; the pre-push hook runs the same. Never
push with `--no-verify`.

## Branches

`main` holds releases only, `develop` collects finished features, every change
starts on `feature/<name>` from `develop` (urgent fixes of a release:
`hotfix/<name>` from `main`). No commits by hand on `main` or `develop`; use
`git pull --ff-only` there.

## Release (by hand, no release.sh)

From `develop` with all features merged:

1. Under `## [Unreleased]` in CHANGELOG.md add `## [X.Y.Z] - YYYY-MM-DD`; set
   the same version in the header line of `sni-watchdog.sh`.
2. `tools/check.sh`, then commit `sni-watchdog X.Y.Z` on `develop`.
3. `git switch main && git merge --no-ff develop -m "sni-watchdog X.Y.Z: <message>"`
4. `git tag -a vX.Y.Z -m "sni-watchdog X.Y.Z: <message>"`
5. `git switch develop && git merge --ff-only main`
6. `git push origin main develop vX.Y.Z`
