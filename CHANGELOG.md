# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/).

## [1.0.4] — 2026-10-31

### Fixed

- Windows: `apply` wrote `vivaldi.policy.vpn_enabled: true` instead of `false`.
  The policy helper took a “disabled” flag but stored it as the literal enabled
  value, so the Proton VPN stayed visible after a healthy apply. The helper now
  takes the literal enabled value: `apply` writes `false`, and `--keep-vpn`
  restores `true`.
- The Windows self-test now asserts that `apply` writes the policy off and
  reports `disabled=True`.

## [1.0.3] — 2026-10-31

### Fixed

- `apply` and `revert` print their summary again on Windows. The dispatcher
  captured the function's output while reading its exit code, so both commands
  ran correctly but produced no visible output. The PowerShell self-test now
  asserts that `apply` prints its summary.

## [1.0.2] — 2026-10-30

### Fixed

- Proton VPN no longer re-enables itself after Vivaldi starts. `apply` now also
  writes `vivaldi.policy.vpn_enabled=false`, Vivaldi's own kill switch, in
  addition to `disable_reasons`. With the switch off, Vivaldi removes
  `VPNButton` from the toolbar and never mounts the intro popup that called
  `management.setEnabled(id, true)`.
- `status` accepts either the policy switch or `disable_reasons` containing
  `1` (`DISABLE_USER_ACTION`) or `65536` (`DISABLE_BLOCKED_BY_POLICY`).
- `--keep-vpn` now restores a VPN that a previous `apply` disabled, instead of
  leaving the policy off behind the user's back.
- `--purge-vpn` also turns the policy switch off.

### Changed

- Preflight rejects a non-boolean `vivaldi.policy.vpn_enabled`.
- `status --json` reports `prefs.vpn_policy_disabled`.

## [1.0.1] — 2026-10-30

### Fixed

- Persist the Proton VPN disable across Vivaldi launches by writing
  `disable_reasons: [1]` instead of the obsolete `state` key, which Chromium
  ignores and Vivaldi deletes.
- `status` respects a recorded `--keep-vpn` choice.

## [1.0.0] — 2026-10-29

### Added

- Portable folder bundle with Linux (`vslim.sh`) and Windows (`vslim.cmd`)
  entry points.
- `apply`, `revert`, `status`, and `doctor` commands.
- Install and profile auto-detection, plus explicit `--install-dir`,
  `--profile-dir`, `--state-dir`, and `--css-dir` overrides.
- Panel bar, panel registry, status bar, and dashboard trimming through native
  preferences.
- UMA, UKM, and crash-report consent disabled in `Local State`.
- Proton VPN disabled (files kept) with `--purge-vpn` to delete it.
- Comment-only `main.html` marker after `bundle.js`; no JavaScript loader.
- One CSS file for the active-tab shadow.
- Version- and hash-named backups, per-profile state, and safe `revert`.
- Linux fixture suite (`tests/run.sh`) and a Windows `--self-test`.
