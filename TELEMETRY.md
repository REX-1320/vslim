# Telemetry and privacy behaviour

`vslim` runs in **safe mode**: it disables Chromium/Vivaldi reporting that has a
supported preference, and leaves Vivaldi's own user-counting ping enabled. This
document records exactly what changes, what does not, and how to check it.

## Disabled by `apply`

| Data path | File | Key | Value |
| --- | --- | --- | --- |
| Chromium UMA | `Local State` | `user_experience_metrics.reporting_enabled` | `false` |
| URL-keyed metrics (UKM) | `Local State` | `url_keyed_anonymized_data_collection.enabled` | `false` |
| Crash-report consent | `Local State` | `vivaldi.CrashReportingConsentGranted` | `false` |
| Proton VPN kill switch | `Preferences` | `vivaldi.policy.vpn_enabled` | `false` |
| Proton VPN extension | `Preferences` | `extensions.settings.jplgfhpmjnbigmhklmmbgecoobifkmpa.disable_reasons` | `[1]` |

`Local State` is browser-wide. `Preferences` is per profile.

Both VPN keys are written, and they have to agree. `disable_reasons: [1]` is
Chromium's `DISABLE_USER_ACTION`, the same value
`chrome.management.setEnabled(id, false)` writes. On its own it does not
survive a launch: Vivaldi's VPN button calls `management.setEnabled(id, true)`
as soon as its intro popup mounts and turns the extension back on. With
`vivaldi.policy.vpn_enabled: false` Vivaldi blocks the feature, drops
`VPNButton` from the navigation toolbar, and disables the extension itself
with `DISABLE_BLOCKED_BY_POLICY` (`65536`). `status` accepts either reason or
the policy switch. The legacy `state` key is obsolete: Chromium ignores it and
Vivaldi deletes it on launch, so `vslim` no longer uses it. Existing
`disable_reasons` values are preserved.

The Proton VPN extension is only disabled, not deleted. `--purge-vpn` removes
its `Preferences` entry, its `Extensions/<id>` folder and turns the policy
switch off; that is irreversible unless you restore a backup. `--keep-vpn`
leaves both keys alone, and undoes a previous vslim disable so the VPN works
again.

## Debloat preferences (not telemetry)

These are UI and performance preference changes, separate from telemetry
reporting. They do not upload or collect anything.

Tier 1 is written by default and can be disabled with `--keep-debloat` or the
matching `--keep-*` flag:

| Scope | `Preferences` keys | Value |
| --- | --- | --- |
| All versions | `vivaldi.features.mail`, `.calendar`, `.feeds` | `false` |
| All versions | `vivaldi.translate.enabled` (and `PanelTranslate` removed) | `false` |
| All versions | `vivaldi.address_bar.search.suggest_enabled`, `search.suggest_enabled` | `false` |
| Vivaldi 8.2 only | `background_mode.enabled`, `browser.promotions_enabled`, `preloading.prefetch_with_service_worker_enabled`, `worker.service_worker_auto_preload_enabled` | `false` |

The four 8.2 keys were removed in Vivaldi 8.3. `vslim` skips them on 8.3+ and
`status` reports `bg=n/a promos=n/a prefetch=n/a swpreload=n/a`. Verified live
on Linux Vivaldi 8.3.4191.59; 8.2 behavior remains covered by the fixture
suite.

Tier 2 is opt-in via `--debloat` or individually:

| Flag | Pref | Value |
| --- | --- | --- |
| `--disable-pip` | `extensions.settings.jffbochibkahlbbmanpmndnhmeliecah.disable_reasons` | add `1` (`DISABLE_USER_ACTION`) |
| `--disable-theme-store` | `extensions.settings.lglfeioladcfajpjdnghbfgohdihdnfl.disable_reasons` | add `1` |
| `--drop-extra-panels` | `vivaldi.panels.elements` | remove Reading List, Session, Window panels |

Both PiP and Theme Store are Chromium component extensions (`location: 5`).
Vivaldi clears user-disable reasons from component extensions on each launch,
so these two disables last until the next Vivaldi launch; no supported Vivaldi
setting or policy persists them. `status`/`doctor` report a re-enabled entry as
`pip=best-effort (component; Vivaldi re-enables on launch)` or
`themestore=best-effort (component; Vivaldi re-enables on launch)` and do not
fail.

Vivaldi 8.3+ opt-in performance flags are written to `Local State` (the
`chromium_local` group in `prefs_definitions.json`), not `Preferences`:

- `--high-efficiency` → `performance_tuning.high_efficiency_mode.state = 2`,
  `.aggressiveness = 1` (Balanced Savings)
- `--high-efficiency-aggressive` → `performance_tuning.high_efficiency_mode.state = 2`,
  `.aggressiveness = 2` (Maximum Savings)
- `--battery-saver` → `performance_tuning.battery_saver_mode.state = 1`
  (Turn On at 20% Battery or Lower)

The complete integer mappings from Vivaldi 8.3's bundled UI are:

| Tuning control | Vivaldi option | Stored value |
| --- | --- | --- |
| Memory Saver | Never Save Memory | `high_efficiency_mode.state = 0` |
| Memory Saver | Minimum Savings | `state = 2`, `aggressiveness = 0` |
| Memory Saver | Balanced Savings (`--high-efficiency`) | `state = 2`, `aggressiveness = 1` |
| Memory Saver | Maximum Savings (`--high-efficiency-aggressive`) | `state = 2`, `aggressiveness = 2` |
| Energy Saver | Never Save Energy | `battery_saver_mode.state = 0` |
| Energy Saver | Turn On at 20% Battery or Lower (`--battery-saver`) | `battery_saver_mode.state = 1` |
| Energy Saver | Turn On When Running on Battery | `battery_saver_mode.state = 2` |
| Energy Saver | Always Save Energy | `battery_saver_mode.state = 3` |

`vslim` does not change `time_before_discard_in_minutes` or other tuning
fields. Versions 1.0.5 and earlier wrote `performance_tuning` to `Preferences`,
where Vivaldi 8.3 ignores it. `vslim` 1.0.6 leaves any such stale
`Preferences` keys untouched; `status` checks only `Local State`. These flags
are ignored with a warning on Vivaldi 8.2.

`status` verifies the options recorded in `state.json` under `debloat_options`.
A recorded `--disable-pip` / `--disable-theme-store` request whose component
extension is enabled again is reported as best-effort rather than drift (see
above). State files from older `vslim` versions without that block are
accepted.

## Still enabled in safe mode

Vivaldi sends a periodic user-counting ping to:

```
POST https://update.vivaldi.com/rep/rep
```

The captured body contains `uid` (the installation's `unique_user_id`), CPU
information, Vivaldi version, screen size, and `pings_since_last_month`. The
same host also serves the updater.

There is no supported Vivaldi preference or command-line switch that stops this
ping without also breaking updates. Tested and rejected during development:

- `--disable-pings` — a component-updater switch, not the Vivaldi stats ping.
- `--disable-background-networking` — did not stop it.
- `vivaldi.privacy.block_pings.enabled` — hyperlink auditing, not the stats ping.
- `vivaldi.autoupdate_enabled=false` — did not stop it.
- `reporting_enabled=false` plus UKM false — did not stop it.
- A far-future ping schedule and a PAC rule — did not stop it.
- Blocking `update.vivaldi.com` — works, but also blocks Vivaldi updates.
- Binary patching — outside the project's rules.

`vslim` therefore documents the ping instead of pretending to remove it. If you
need it gone, block `update.vivaldi.com` at the network level and accept that
Vivaldi updates stop working; `vslim` does not do that for you.

## Not touched

`vslim` does not read, copy, delete, or upload:

- history, bookmarks, cookies, passwords, sessions, tabs, downloads
- sync data, site settings, extensions other than Proton VPN
- page content, form data, or profile databases

It only edits the JSON preference files, `main.html`, and its own CSS copy. The
state file records paths, hashes, version, profile name, and the Vivaldi stats
counter — no page URLs or content.

## Why `main.html` gets a comment, not a loader

The old v1 bundle inserted a JavaScript loader after `bundle.js`. That loader
ran a diagnostic logger on a timer at every startup. `vslim` replaces it with:

```html
<!-- VSLIM-MARKER -->
```

An HTML comment loads nothing. The only runtime UI change is the CSS file
`hide-decoration.css`, which removes the active tab's box shadow. CSS is wired
through `vivaldi.appearance.css_ui_mods_directory`; `window.html` is never
modified.

## Checking the result

```sh
./vslim.sh status
./vslim.sh status --json
```

Windows:

```bat
.\vslim.cmd status
.\vslim.cmd status --json
```

A healthy result reports `UMA=False UKM=False crash=False`, the CSS experiment
present, `vpn=disabled` (or `vpn=absent` after `--purge-vpn`), and a note that
the Vivaldi stats ping remains. `vpn=disabled` means the policy switch is off
or `disable_reasons` contains `1`/`65536`. If the last `apply` used
`--keep-vpn`, `status` reports `vpn=enabled(kept)` and accepts the enabled
extension as intentional.

Crashpad helpers may still appear in the process list. That is local crash
storage; with `CrashReportingConsentGranted=false` it is not upload consent.
`--enable-crash-reporter=...` on the command line is a Chromium switch, not
proof that crash uploads are enabled.

## Backups contain personal settings

The backups are byte-for-byte copies of `main.html`, `Preferences`, and
`Local State`. They can contain personal preference values. Keep the state
directory private (`~/.local/state/vslim` on Linux,
`%LOCALAPPDATA%\VivaldiSlim` on Windows). `--purge` deletes them.
