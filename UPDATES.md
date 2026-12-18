# Vivaldi updates

`vslim` does not pause, replace, or schedule Vivaldi's updater. Vivaldi keeps
updating normally. The tool repairs its own changes after an update, on demand.

## What an update does

A Vivaldi update installs a new version directory and replaces the application
files, including `resources/vivaldi/main.html`. Native preferences and the
profile are normally kept, so the telemetry keys, panel settings, and CSS
directory preference usually survive.

After the update:

- `main.html` is pristine again — the `VSLIM-MARKER` is gone.
- `status` sees a different installed version than `state.json` and exits `1`.
- `apply` re-patches the new `main.html`, re-checks the preferences, and updates
  `state.json` to the new version.

## Recommended sequence

1. Let Vivaldi update normally.
2. Close Vivaldi completely.
3. Run `status` (or `doctor` for fix hints).
4. If it reports repair needed, run `apply`.
5. Run `status` again.

Linux:

```sh
./vslim.sh status
./vslim.sh apply
./vslim.sh status
```

Windows (elevated if Vivaldi is under `Program Files`):

```bat
.\vslim.cmd status
.\vslim.cmd apply
.\vslim.cmd status
```

`apply` is idempotent, so running it when nothing changed is harmless.

## Version detection

`vslim` reads `version` or `VERSION` in the `resources/vivaldi` folder. If
that file is missing, Linux falls back to `vivaldi-bin --version` and Windows
falls back to the install folder's version name or `vivaldi.exe` file version.
Vivaldi 8.3.4191.59 ships without the `version` file, so this fallback is what
keeps the version-aware debloat set correct after such an update. Pass
`--vivaldi-version V` to override detection explicitly.

## Version-aware debloat preferences

The debloat preference set is selected from the detected Vivaldi version:

- Vivaldi 8.2 and older receive the full Tier 1 set, including
  `background_mode.enabled`, `browser.promotions_enabled`,
  `preloading.prefetch_with_service_worker_enabled`, and
  `worker.service_worker_auto_preload_enabled`.
- Vivaldi 8.3 removed those four keys. On 8.3+ `vslim` only writes the shared
  Tier 1 keys and reports the legacy four as `n/a` in `status`.
- The opt-in 8.3+ performance flags (`--high-efficiency`,
  `--high-efficiency-aggressive`, `--battery-saver`) write `Local State`; they
  are ignored with a warning on 8.2.

Because `state.json` records `debloat_options`, re-running `apply` after an
update refreshes the recorded options and version along with the patch.

## Backups across versions

Backups are named with the Vivaldi version and the SHA-256 of the original
file:

```
backups/main.html.8.2.4133.47.<sha256>.orig
backups/Preferences.Default.8.2.4133.47.<sha256>.orig
backups/LocalState.8.2.4133.47.<sha256>.orig
```

A repair run reuses the original pristine backup recorded in the state file
instead of snapshotting an already-modified file. That keeps `revert` able to
reach the pre-`vslim` state.

`Local State` is browser-wide and has one shared backup pointer in
`shared.json`. Its backup is reused across profiles and across repairs.

## If `apply` refuses after an update

The patch gate requires the new `main.html` to contain exactly two `<script>`
tags and exactly one `<script src="bundle.js"></script>` line. If Vivaldi
changes that structure, `apply` refuses rather than guessing. Do not copy an
old `main.html` over the new install.

Options:

- Update `vslim` to a version that knows the new layout.
- Leave `main.html` pristine and wait for an updated bundle; do not force the
  patch.
- Restore from `backups/` if you need to undo a partial state.

`status`/`doctor` report the exact gate failure so you can decide.

## What is deliberately not implemented

- No update daemon or scheduled task.
- No apt/dpkg hook, no `apt-mark hold`, no repository pin.
- No pausing or disabling Vivaldi's updater.
- No automatic re-apply on launch.

This keeps the bundle portable and avoids fighting the browser's own update
process. Re-running `apply` after an update is the supported path.
