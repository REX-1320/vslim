# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/).

## [1.0.6] — 2026-12-18

### Fixed

- Vivaldi 8.3+ performance tuning is now written to `Local State` (Vivaldi's
  `chromium_local` preference group) instead of `Preferences`, where Vivaldi
  ignored it. `--high-efficiency` sets Memory Saver Balanced Savings
  (`high_efficiency_mode.state=2`, `aggressiveness=1`),
  `--high-efficiency-aggressive` sets Maximum Savings (`2/2`), and
  `--battery-saver` sets Energy Saver at 20% battery or lower
  (`battery_saver_mode.state=1`). `status`/`doctor` and `revert` follow
  `Local State`; stale `Preferences` keys written by 1.0.5 are left untouched.
- `status`/`doctor` no longer report drift when Vivaldi re-enables a component
  extension (Theme Store, Picture-in-Picture) that was requested disabled; it
  is reported as best-effort. Chromium clears user-disable reasons from
  component extensions on every launch, and no supported Vivaldi setting or
  policy can persist the disable.
- The Windows engine (`vslim.ps1`) matches both fixes.

### Changed

- Bumped the tool version to 1.0.6.
- Updated `README.md`, `TELEMETRY.md`, `WINDOWS.md`, `UPDATES.md`, and
  `SECURITY.md`, plus the Linux fixture suite (41 tests) and PowerShell
  self-test.

## [1.0.5] — 2026-12-18

### Added

- Default-on Tier 1 debloat preferences: Mail, Calendar, Feeds, Translate, and
  search suggestions disabled; `PanelTranslate` dropped when Translate is off.
  Opt out per item with `--keep-mail`, `--keep-calendar`, `--keep-feeds`,
  `--keep-translate`, `--keep-suggestions`, or all Tier 1 prefs with
  `--keep-debloat`.
- Vivaldi 8.2-only Tier 1 preferences for background mode, browser promotions,
  service-worker prefetch, and service-worker preload, with matching `--keep-*`
  flags.
- Opt-in Tier 2 debloat: `--debloat` bundles `--disable-pip`,
  `--disable-theme-store`, and `--drop-extra-panels`. PiP and Theme Store
  entries get `disable_reasons: [1]` while preserving existing reasons; Reading
  List, Session, and Window panels can be dropped.
- Opt-in Vivaldi 8.3+ performance flags: `--high-efficiency`,
  `--high-efficiency-aggressive`, and `--battery-saver`. They warn and are
  ignored on 8.2.
- `state.json` records `debloat_options`; `status`/`doctor` gained a `debloat`
  check and accept older state files without that block.

### Changed

- Preferences are version-aware: Vivaldi 8.3 removed four prefs that 8.2 reads,
  so `vslim` writes them only on 8.2 and older, skips them on 8.3+, and reports
  them as `n/a` in `status`.
- Windows docs and examples use `.\vslim.cmd`; the PowerShell engine mirrors
  all new flags and has expanded `--self-test` coverage for 8.2/8.3.
- Linux fixture suite expanded from 28 to 35 tests.
- Documentation notes live Linux verification on Vivaldi 8.3.4191.59, the
  version-file fallback for 8.3 updates, `--version`/`--help`, and the
  PowerShell self-test scope (PowerShell 7.5.4 on Linux; run under Windows
  PowerShell 5.1 on Windows).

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
