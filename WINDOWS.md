# Windows

`.\vslim.cmd` is the entry point. It translates POSIX-style `--flags` to the
PowerShell parameters used by `vslim.ps1`, then starts Windows PowerShell 5.1.

Keep the folder together:

```
vslim\
  vslim.cmd
  vslim.ps1
  css\hide-decoration.css
```

## Requirements

- Windows 10 or 11 with the built-in Windows PowerShell 5.1.
- Vivaldi fully closed for `apply` and `revert`.
- An elevated prompt when Vivaldi is installed under `Program Files`. The
  script never self-elevates; it stops with an access-denied message instead.

`vslim.cmd` uses `-ExecutionPolicy Bypass` for the child PowerShell process
only. It does not change the machine or user execution policy.

## Quick start

Command Prompt or PowerShell:

```bat
cd vslim
.\vslim.cmd status
.\vslim.cmd apply --dry-run
.\vslim.cmd apply
.\vslim.cmd status
```

Run the built-in fixture test at any time:

```bat
.\vslim.cmd --self-test
```

It creates a temporary fake install and profile, applies, repairs, reverts, and
checks a dry run, including Tier 1/Tier 2 debloat prefs, version-aware 8.2/8.3
behavior, and the opt-in 8.3 performance flags in `Local State` (including
stale `Preferences` copies and status readback). It prints `SELFTEST OK` and
removes the temporary folder. It does not touch your real Vivaldi install or
profile.

## Flag mapping

The `.cmd` wrapper accepts the same flags as the Linux script:

| You type | PowerShell parameter |
| --- | --- |
| `--profile NAME` | `-ProfileName NAME` |
| `--install-dir PATH` | `-InstallDir PATH` |
| `--profile-dir PATH` | `-ProfileDir PATH` |
| `--state-dir PATH` | `-StateDir PATH` |
| `--css-dir PATH` | `-CssDir PATH` |
| `--vivaldi-version V` | `-VivaldiVersion V` |
| `--migrate-legacy` | `-MigrateLegacy` |
| `--purge` | `-Purge` |
| `--purge-vpn` | `-PurgeVpn` |
| `--main-only` | `-MainOnly` |
| `--keep-vpn` | `-KeepVpn` |
| `--keep-debloat` | `-KeepDebloat` |
| `--keep-mail` | `-KeepMail` |
| `--keep-calendar` | `-KeepCalendar` |
| `--keep-feeds` | `-KeepFeeds` |
| `--keep-translate` | `-KeepTranslate` |
| `--keep-background` | `-KeepBackground` |
| `--keep-promotions` | `-KeepPromotions` |
| `--keep-suggestions` | `-KeepSuggestions` |
| `--keep-prefetch` | `-KeepPrefetch` |
| `--keep-sw-preload` | `-KeepSwPreload` |
| `--debloat` | `-Debloat` |
| `--disable-pip` | `-DisablePip` |
| `--disable-theme-store` | `-DisableThemeStore` |
| `--drop-extra-panels` | `-DropExtraPanels` |
| `--high-efficiency` | `-HighEfficiency` |
| `--high-efficiency-aggressive` | `-HighEfficiencyAggressive` |
| `--battery-saver` | `-BatterySaver` |
| `--dry-run` | `-DryRun` |
| `--json` | `-Json` |
| `--self-test` | `-SelfTest` |
| `--assume-closed` | `-AssumeClosed` |
| `--version` | `-ShowVersion` |
| `--help` | `-Help` |

Unknown flags are passed through unchanged, so PowerShell spelling also works:

```bat
.\vslim.cmd apply -DryRun
```

## Paths

Install detection checks, in order:

```
%LOCALAPPDATA%\Vivaldi\Application\<version>\resources\vivaldi
%ProgramFiles%\Vivaldi\Application\<version>\resources\vivaldi
%ProgramFiles(x86)%\Vivaldi\Application\<version>\resources\vivaldi
<folder containing vslim.cmd>\Vivaldi\Application\<version>\resources\vivaldi
```

The version directory is chosen by numeric version, newest first.

Profiles are looked up under:

```
%LOCALAPPDATA%\Vivaldi\User Data\<profile>
<install root>\User Data\<profile>
```

The default profile is `Default`. `--profile Work` selects
`...\User Data\Work`. `--profile-dir` points directly at a folder containing
`Preferences`.

State and CSS:

```
%LOCALAPPDATA%\VivaldiSlim\state.json          Default profile
%LOCALAPPDATA%\VivaldiSlim\state.<name>.json   other profiles
%LOCALAPPDATA%\VivaldiSlim\shared.json         Local State backup pointer
%LOCALAPPDATA%\VivaldiSlim\backups\
%LOCALAPPDATA%\VivaldiSlim\css\
```

Override with `--state-dir` and `--css-dir`.

## What is the same as Linux

- Safe-mode telemetry: UMA, UKM, and crash consent off; Vivaldi's stats ping
  remains. See [TELEMETRY.md](TELEMETRY.md).
- Tier 1 debloat prefs on by default (Mail, Calendar, Feeds, Translate, search
  suggestions, plus the four 8.2-only prefs), with the same `--keep-*` /
  `--keep-debloat` opt-outs as Linux. On Vivaldi 8.3+ the four removed legacy
  prefs are skipped and `status` shows them as `n/a`.
- Tier 2 opt-in flags (`--debloat`, `--disable-pip`, `--disable-theme-store`,
  `--drop-extra-panels`) match Linux, including the best-effort PiP/Theme Store
  component-extension disables (they last until the next Vivaldi launch) and
  the `status`/`doctor` best-effort reporting when Vivaldi re-enables them.
  The 8.3+ performance flags (`--high-efficiency`,
  `--high-efficiency-aggressive`, `--battery-saver`) write `Local State` and are
  ignored with a warning on 8.2. Stale `Preferences` tuning keys from 1.0.5 are
  left untouched.
- Proton VPN extension `jplgfhpmjnbigmhklmmbgecoobifkmpa` disabled via
  `vivaldi.policy.vpn_enabled=false` plus `disable_reasons` (`1` = user action,
  `65536` = blocked by policy), not deleted unless `--purge-vpn`.
- `main.html` gets one comment-only marker after `bundle.js`; `window.html` is
  never modified.
- Exactly two `<script>` tags and one `bundle.js` line are required before
  patching.
- Version- and hash-named backups; repair reuses the original backup.
- `revert` restores the exact backups recorded in the state file.
- Per-profile state files; `Local State` is shared and is left applied while
  another profile is still slimmed.
- No network access, no service, no scheduled task, no self-elevation.

## Differences and limitations

- Process detection uses `Get-Process vivaldi`; Linux uses `pgrep`/`ps`.
- Symlink protection checks the Windows reparse-point attribute.
- Atomic replacement uses `File.Replace`, with a copy fallback.
- The Windows engine has Linux fixture parity and passes its built-in self-test
  under PowerShell 7.5.4 on Linux. Run `.\vslim.cmd --self-test` under Windows
  PowerShell 5.1 and then `.\vslim.cmd status` on the target machine; it has
  not been exercised against every Vivaldi installer variant.
- If Vivaldi is installed in a non-standard folder, pass `--install-dir`.
- If Vivaldi is running, `apply` and `revert` refuse. Close all windows,
  including background/tray processes.

## Troubleshooting

**`Vivaldi install not found`** — pass the `resources\vivaldi` folder:

```bat
.\vslim.cmd status --install-dir "%LOCALAPPDATA%\Vivaldi\Application\8.3.4191.59\resources\vivaldi"
```

**`cannot write ... run as Administrator`** — reopen Command Prompt or
PowerShell with **Run as administrator** and repeat.

**`Vivaldi profile 'X' not found`** — the error lists available profile folders.
Use one of those names, or pass `--profile-dir`.

**`Vivaldi is running`** — close Vivaldi completely. `status` and `doctor` are
safe while it runs; `apply` and `revert` are not.

**PowerShell says the script is blocked** — use `.\vslim.cmd`, which sets
`-ExecutionPolicy Bypass` for the child process. If your organization blocks
that, run `powershell -ExecutionPolicy Bypass -File vslim.ps1 ...` only if your
policy allows it.
