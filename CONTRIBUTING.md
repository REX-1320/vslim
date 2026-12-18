# Contributing

Thanks for taking a look. This project is intentionally small: two engines
(Python for Linux, PowerShell for Windows), one CSS file, and a fixture suite.

## Before you open a PR

- Run the Linux fixture suite:

  ```sh
  ./tests/run.sh
  ```

  It uses temporary copies and never touches a real Vivaldi install.

- If you changed `vslim.ps1`, run the built-in self-test on a real Windows
  machine:

  ```bat
  .\vslim.cmd --self-test
  ```

- Keep both engines in sync. A behaviour change in `lib/vslim.py` usually needs
  the same change in `vslim.ps1`, and a test in `tests/run.sh`.

## Ground rules

- **No network access.** `vslim` must never fetch, phone home, or check for
  updates.
- **No background processes.** No daemons, services, hooks, or scheduled tasks.
- **No silent writes.** Keep the preflight checks, atomic writes, and
  post-write verification.
- **`main.html` stays comment-only.** Do not add a `<script>` tag or a loader;
  the marker must remain an HTML comment.
- **Never patch `window.html`.**
- **Keep the bundle portable.** Entry points must find their files relative to
  themselves; no hard-coded user paths.
- **No personal data in the repo.** Fixtures must be synthetic.

## Style

- Python: standard library only, type hints where the file already uses them.
- PowerShell: PowerShell 5.1 compatible (no `??`, no ternary).
- Shell: `set -euo pipefail`, quote paths.
- Docs: plain Markdown, no generated files.

## Reporting bugs

Include your Vivaldi version, OS, the command you ran, and the relevant
`status --json` output. Remove personal paths if you paste logs.
