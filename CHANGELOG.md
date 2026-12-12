# Changelog

## [Unreleased]

## [1.3.0] - 2026-12-12

### Added

- `tools/privacy_scan.sh` (private terms in files, paths, commit messages; no-reply identities) and a pre-push hook that runs `tools/check.sh`.
- Sample privacy lists in `examples/privacy/`, CONTRIBUTING.md, README sections "How this project is built" and "Deviations from dev-conventions".

### Changed

- The data folder of an installation before 1.3.0 (`~/scripts/sni-watchdog`) is moved once into the XDG state folder on the first run (`mv --backup=numbered`, every move reported, nothing deleted).

## [1.2.0] - 2026-12-12

### Changed

- Wait up to 65 s for cosmic-session to restart the panel before starting one (was 5 s); cosmic-session 1.12.0 restarts it within 60 s, so the watchdog no longer races it and creates a duplicate.

### Added

- `--status` reports when the running cosmic-session is an outdated binary (updated since login).
- Diagnosis file lists the last cosmic-session restart delays of this boot.
- README and handout v3: why the panel can stay away for up to an hour (unbounded restart backoff in cosmic-session before 1.12.0).

### Fixed

- Documentation said cosmic-session does not restart the panel; it does, with an exponentially growing delay.

## [1.1.0] - 2026-12-12

### Changed

- Data directory follows XDG: `$SNI_WATCHDOG_DIR` (absolute), else `$XDG_STATE_HOME/sni-watchdog`, else `~/.local/state/sni-watchdog` (was `~/scripts/sni-watchdog`).
- Install location `~/.local/bin/sni-watchdog`; the service unit calls it there.
- README rewritten for public use: warning, affected check, install, use, removal, drop-in for another data directory.
- Analysis handout v2: author shown as peddanet, paths updated, upstream issue #1317 added.

### Added

- MIT license.
- Text of the comment for upstream issue #1317 (replaces the unsent issue draft).

## [1.0.0] - 2026-12-12

### Added

- Watchdog script with modes `--check`, `--status`, `--diagnose`, `--dedupe`, `--recover`, `--timer`.
- systemd user service and timer (check every minute, two failures before a repair, at most one repair per 10 min).
- Diagnosis file per repair (bus peers without reply, processes, journal excerpt).
- Duplicate-panel removal on every run (keeps the panel started by cosmic-session, otherwise the newest).
- Analysis handout (Markdown, PDF, sequence diagram) and upstream issue text in `docs/`.

### Fixed (during development, before 1.0.0)

- v1: `pkill -x cosmic-applet-status-area` matched nothing (process names are cut to 15 characters); success check measured the old applet.
- v2: process tree of the panel stopped as a whole; success requires a new watcher owner; abort with more than one panel.
- v3: wait for cosmic-session before starting a panel; panel frozen before its children are stopped; duplicates removed.
- v4: cosmic-session does not restart a killed panel (measured 60 s) - wait reduced to 5 s.
