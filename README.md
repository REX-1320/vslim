# vslim

**A portable slimmer for Vivaldi.** Hides UI clutter, turns off browser
telemetry, and disables the bundled Proton VPN — with no installer, no
background service, and no network access.

```sh
./vslim.sh status     # read-only: is this install slimmed?
./vslim.sh apply      # patch it (Vivaldi must be closed)
./vslim.sh revert     # put everything back
```

Windows uses `vslim.cmd` with the same commands.

> Not affiliated with Vivaldi Technologies or Proton. `vslim` only edits files
> that are already on your machine and never uploads anything.

## Why

Vivaldi ships a lot of surface area: mail, calendar, feeds, notes, a dashboard,
a status bar, and a bundled VPN extension that re-enables itself. `vslim` turns
those off through Vivaldi's own preferences, adds one CSS rule for the
active-tab shadow, and leaves a single HTML comment in `main.html` so no extra
JavaScript loads at startup.

The result is the same browser with fewer moving parts — not a fork, not a
repack, and nothing to keep running in the background.

## What it changes

| Area | Change | Mechanism |
| --- | --- | --- |
| Panel bar | Downloads, History, spacer only | native preference |
| Panel registry | Mail, Contacts, Calendar, Tasks, Feeds, Notes, Web panels removed | native preference |
| Status bar | hidden | native preference |
| Dashboard | disabled | native preference |
| Proton VPN | extension disabled (files kept) | native preferences (`vivaldi.policy.vpn_enabled=false` + `disable_reasons`) |
| UMA / UKM | reporting disabled | `Local State` |
| Crash reporting | consent disabled | `Local State` |
| Active-tab shadow | removed | one CSS file |
| Startup scripts | one comment-only marker after `bundle.js`; no JS loader | `main.html` |

Vivaldi's own user-counting ping is **left enabled** in this (safe) mode because
it shares `update.vivaldi.com` with the updater; blocking it breaks updates. See
[TELEMETRY.md](TELEMETRY.md) for the exact keys and the reasoning.

### What it does not do

- It does not uninstall, replace, or repackage Vivaldi.
- It does not delete profiles, history, cookies, or extension data.
- It does not touch `window.html`, profile databases, or anything outside the
  files listed in [SECURITY.md](SECURITY.md).
- It does not run at login, install a service, add apt hooks, or pause Vivaldi's
  updater.
- It does not make network requests.

## Requirements

- Vivaldi must be **fully closed** for `apply` and `revert`. `status` is
  read-only and can run while Vivaldi is open.
- **Linux:** `bash`, Python 3.8+, and `pgrep` or `ps`.
- **Windows 10/11:** the built-in PowerShell 5.1. An elevated prompt is required
  when Vivaldi is installed under `Program Files`; `vslim` never self-elevates.
- Keep the folder together: the entry points find `lib/`, `css/`, and
  `vslim.ps1` next to themselves.

## Install

```sh
git clone https://github.com/REX-1320/vslim.git
cd vslim
```

Or download the ZIP from the releases page and unpack it. There is nothing to
build and nothing to install.

## Quick start

Linux:

```sh
./vslim.sh status
./vslim.sh apply --dry-run
./vslim.sh apply
./vslim.sh status
```

Windows (Command Prompt or PowerShell):

```bat
vslim.cmd status
vslim.cmd apply --dry-run
vslim.cmd apply
vslim.cmd status
```

`apply` is idempotent. Running it again after a partial change repairs only
what drifted. A healthy result looks like:

```
[OK] prefs: ... vpn=disabled
[OK] telemetry: UMA=False UKM=False crash=False css-experiment=True
result: applied and healthy
```

## Commands

```
vslim.sh  apply   [--profile NAME] [--dry-run] [--migrate-legacy]
                  [--keep-vpn | --purge-vpn]
vslim.sh  revert  [--profile NAME] [--main-only] [--purge]
vslim.sh  status  [--profile NAME] [--json]
vslim.sh  doctor  [--profile NAME] [--json]

vslim.cmd apply   ... same flags ...
vslim.cmd revert  ...
vslim.cmd status  ...
vslim.cmd doctor  ...
```

| Flag | Meaning |
| --- | --- |
| `--profile NAME` | Vivaldi profile directory name (default `Default`) |
| `--install-dir PATH` | `resources/vivaldi` folder; auto-detected by default |
| `--profile-dir PATH` | explicit profile directory containing `Preferences` |
| `--state-dir PATH` | state and backup directory |
| `--css-dir PATH` | CSS mod directory |
| `--vivaldi-version V` | override the detected version |
| `--dry-run` | `apply` only: validate and print the plan, write nothing |
| `--migrate-legacy` | rewrite an old `VPE-MARKER` to the comment-only marker |
| `--keep-vpn` | leave Proton VPN enabled; undoes a previous vslim disable |
| `--purge-vpn` | delete the Proton VPN extension files and turn the policy switch off (irreversible) |
| `--main-only` | `revert` only `main.html`, leave preferences applied |
| `--purge` | `revert` then delete CSS, legacy `rex-mods`, and state/backups |
| `--json` | `status`/`doctor`: machine-readable output |
| `--self-test` | Windows only: run the built-in fixture test |
| `--assume-closed` | Windows only: skip the running-process check (tests/automation) |

Exit codes: `0` healthy/applied, `1` repair needed (`status`/`doctor`), `2`
error or cannot check.

## Profiles

`Default` is used unless `--profile` names another profile directory. Each
profile has its own state file (`state.json` for Default, `state.<name>.json`
for others) and its own `Preferences` backup.

`Local State` is shared by every Vivaldi profile. Its backup is recorded once in
`shared.json`. If you revert one profile while another is still slimmed, `vslim`
leaves `Local State` applied so it does not silently re-enable telemetry for the
other profile. The last profile to be reverted restores it.

## State and backups

Linux:

```
~/.local/state/vslim/            # or $XDG_STATE_HOME/vslim
  state.json                     # Default profile
  state.<profile>.json           # other profiles
  shared.json                    # browser-wide Local State backup pointer
  backups/                       # version- and hash-named originals
~/.local/share/vslim/css/        # or $XDG_DATA_HOME/vslim/css
```

Windows:

```
%LOCALAPPDATA%\VivaldiSlim\
  state.json
  state.<profile>.json
  shared.json
  backups\
  css\
```

Backups are named with the Vivaldi version and the SHA-256 of the original
file, for example `main.html.8.2.4133.47.<sha256>.orig`. A repair run reuses the
original pristine backup instead of snapshotting an already-modified file.
`revert` restores the exact backups recorded in the state file.

`--purge` deletes the CSS copy, any legacy `rex-mods` folder, and the entire
state directory (including all profiles' backups). Use it only when you no
longer want to revert.

## Safety rules

- Refuses to write while Vivaldi is running.
- Validates both JSON files before the first write.
- Refuses symlinked/reparse-point files.
- Writes atomically and verifies the result.
- Patches only `main.html`, never `window.html`.
- Requires exactly two `<script>` tags and exactly one `bundle.js` line before
  patching; anything else is refused.
- Adds exactly one marker line, and the marker is an HTML comment — no loader
  runs at startup.
- Leaves Vivaldi closed; it never launches the browser.
- No apt hooks, no update daemon, no background service, no network access.

## After a Vivaldi update

Vivaldi updates replace application files. Run `status`; if it reports repair
needed, close Vivaldi and run `apply` again. There is no daemon and no hook:
repair is a deliberate, manual step. See [UPDATES.md](UPDATES.md).

## Revert / uninstall

```sh
./vslim.sh revert            # restore main.html, Preferences, Local State
./vslim.sh revert --purge    # also remove CSS, legacy mods, and state
```

Windows uses `vslim.cmd revert` with the same flags. Restore `main.html` first
if a future Vivaldi build no longer matches the patch gate; do not copy an old
`main.html` over a new install.

## Windows

`vslim.cmd` maps POSIX-style flags to PowerShell parameters and runs
`vslim.ps1` with `-ExecutionPolicy Bypass` for that child process only; it does
not change the machine policy. See [WINDOWS.md](WINDOWS.md) for paths,
elevation, and the built-in `--self-test`.

## Privacy

`vslim` makes no network requests and collects nothing. The only telemetry it
leaves enabled is Vivaldi's own stats ping, because it shares a host with the
updater. Details and captured fields: [TELEMETRY.md](TELEMETRY.md).

## Development

The Linux fixture suite runs against throwaway copies and never touches a real
install:

```sh
./tests/run.sh
```

It needs only `bash` and Python 3.8+, so it works in any CI. Windows changes
should pass `vslim.cmd --self-test` on a real Windows machine. See
[CONTRIBUTING.md](CONTRIBUTING.md).

## Documentation

- [TELEMETRY.md](TELEMETRY.md) — exact keys and the stats-ping exception
- [UPDATES.md](UPDATES.md) — what happens after a Vivaldi update
- [WINDOWS.md](WINDOWS.md) — Windows paths, elevation, flag mapping, self-test
- [SECURITY.md](SECURITY.md) — what is written, privilege model, limitations
- [CHANGELOG.md](CHANGELOG.md) — version history

## License

MIT — see [LICENSE](LICENSE).
