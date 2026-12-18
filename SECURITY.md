# Security notes

`vslim` is a local, user-run tool. It does not listen on a port, make network
requests, install a service, or run in the background.

## What it writes

Linux:

- `~/.local/state/vslim/` (or `--state-dir`): `state.json`,
  `state.<profile>.json`, `shared.json`, and `backups/`
- `~/.local/share/vslim/css/` (or `--css-dir`): the CSS copy
- the Vivaldi install's `resources/vivaldi/main.html`
- the selected profile's `Preferences` (including Tier 1 debloat prefs; the
  four legacy 8.2-only prefs are written only on Vivaldi 8.2 and older; and
  `disable_reasons` for the PiP/Theme Store entries only when Tier 2 is opted
  into; no extension files are removed by those flags)
- the shared `Local State` (telemetry; 8.3+ performance tuning when opted in)
- only with `--purge-vpn`: the Proton VPN extension folder
- only with `--purge`: removes the CSS copy, legacy `rex-mods`, and the state
  directory

Windows:

- `%LOCALAPPDATA%\VivaldiSlim\` (or `--state-dir`): state, shared pointer,
  backups, CSS
- the install's `resources\vivaldi\main.html`
- the selected profile's `Preferences` (including Tier 1 debloat prefs; the
  four legacy 8.2-only prefs are written only on Vivaldi 8.2 and older; and
  `disable_reasons` for the PiP/Theme Store entries only when Tier 2 is opted
  into; no extension files are removed by those flags)
- the shared `Local State` (telemetry; 8.3+ performance tuning when opted in)
- only with `--purge-vpn` / `--purge`: the same deletions as Linux

It never modifies `window.html`, profile databases, history, cookies, or any
file outside that list.

## Integrity controls

- **Closed-browser rule.** `apply` and `revert` refuse while Vivaldi is
  running, because Vivaldi rewrites `Preferences` and `Local State` on exit.
- **Preflight.** Both JSON files are parsed and type-checked before the first
  write, including the `Local State` `performance_tuning` objects. Malformed
  JSON or wrong types abort with no changes.
- **Patch gate.** `main.html` must contain exactly two `<script>` tags and
  exactly one `<script src="bundle.js"></script>` line. The tool refuses
  anything else.
- **One marker.** Exactly one `<!-- VSLIM-MARKER -->` line is added after
  `bundle.js`. A legacy `VPE-MARKER` requires `--migrate-legacy`.
- **Atomic writes.** Files are written to a temporary file in the same
  directory, then renamed/replaced (fsynced on Linux). Post-write checks
  re-read the file.
- **Symlink/reparse guard.** The tool refuses to write through a symlink
  (Linux) or reparse point (Windows).
- **Backups.** Every write is preceded by a version- and hash-named backup.
  Existing backups are hash-checked, not overwritten. `revert` only accepts
  backup paths inside the tool's own `backups/` directory.
- **Repair safety.** A repair reuses the original pristine backup instead of
  snapshotting an already-modified file.

## Privilege model

Linux:

- Run as your normal user. The install's `main.html` may be root-owned; the tool
  writes a prepared file to its state directory and invokes `sudo` only for the
  final `main.html` replacement. `Preferences`, `Local State`, and state files
  stay owned by you.
- If `sudo` is unavailable and the install is not writable, `apply` fails before
  changing anything.

Windows:

- A per-user Vivaldi install needs no elevation.
- A `Program Files` install needs an elevated prompt. The script does not
  self-elevate and does not request a UAC prompt on its own.
- `vslim.cmd` uses `-ExecutionPolicy Bypass` for the child PowerShell process
  only; it does not change system policy.

## Threat model and limits

- **Same-user attacker.** Anyone who can write to the state directory can
  replace backups or `state.json`. `vslim` validates that backup paths stay
  inside `backups/`, that a `main.html` backup reproduces the current patched
  file, and that JSON backups parse. It does not cryptographically sign
  backups. Keep the state directory private.
- **Untrusted bundle.** Do not run `vslim` from a directory writable by other
  users. The `.ps1`/`.py` engines and CSS are executed/read from the bundle.
- **Malicious Vivaldi build.** The patch gate assumes the shipped `main.html`
  shape. A build that matches the gate but contains unexpected scripts would be
  patched as-is; the tool does not audit the application's JavaScript.
- **Network telemetry.** The safe mode leaves Vivaldi's own stats ping enabled.
  See [TELEMETRY.md](TELEMETRY.md). `vslim` itself makes no requests.
- **Backups contain personal data.** `Preferences` and `Local State` backups
  can contain personal settings. `--purge` deletes them; otherwise protect the
  state directory like your profile.
- **Irreversible flags.** `--purge-vpn` deletes extension files. `--purge`
  deletes all state and backups, including other profiles' backups. There is no
  undo for either beyond your own copies.

## Reporting

This is a local project without a hosted security contact. If you find a
problem, keep the affected files and the exact command line, and report it
through the project's issue tracker. Do not include personal profile data in a
report.
