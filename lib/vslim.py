#!/usr/bin/env python3
"""Vivaldi Slim — portable Vivaldi UI slimmer and telemetry switch.

Commands:
  apply     patch main.html, apply native prefs, disable telemetry and Proton VPN
  revert    restore the backed-up files (use --main-only to restore only main.html)
  status    read-only check; exit 0 = applied, 1 = repair needed, 2 = error
  doctor    like status, with a fix line for every failure

The tool never launches Vivaldi. It refuses to write while Vivaldi is running.
Linux: run as your normal user; sudo is requested only for the install-file write.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Iterable

TOOL = "vslim"
TOOL_VERSION = "1.0.6"
SCHEMA = 1

MARKER = "VSLIM-MARKER"
MARKER_LINE = "<!-- VSLIM-MARKER -->"
LEGACY_MARKER = "VPE-MARKER"
LEGACY_MARKER_LINE = '<!-- VPE-MARKER --><script src="rex-mods/loader.js"></script>'
BUNDLE_TAG = '<script src="bundle.js"></script>'
BACKGROUND_TAG = '<script src="background-common-bundle.js"></script>'

VPN_EXTENSION_ID = "jplgfhpmjnbigmhklmmbgecoobifkmpa"
PIP_EXTENSION_ID = "jffbochibkahlbbmanpmndnhmeliecah"
THEME_STORE_EXTENSION_ID = "lglfeioladcfajpjdnghbfgohdihdnfl"
VPN_EXTENSION_NAME = "Proton VPN: Fast & Secure"
# Two keys have to agree or Vivaldi turns the VPN back on by itself:
#   * vivaldi.policy.vpn_enabled is Vivaldi's own kill switch
#     (prefs_definitions.json: "when false the whole feature must be blocked").
#     Vivaldi then disables the extension, drops VPNButton from the navigation
#     toolbar, and the intro popup that re-enables the extension never mounts.
#   * disable_reasons: DISABLE_USER_ACTION (1) is what
#     chrome.management.setEnabled(id, false) writes; DISABLE_BLOCKED_BY_POLICY
#     (1 << 16) is what Vivaldi writes when the kill switch is off.
VPN_DISABLE_USER_ACTION = 1
VPN_DISABLE_POLICY = 65536
VPN_POLICY_KEY = "vpn_enabled"

PANEL_TOOLBAR_KEEP = ["PanelDownloads", "PanelHistory", "FlexibleSpacer"]
STATUS_BAR_HIDDEN = "overlay"
# Vivaldi rewrites "overlay" to 1 on a clean exit while the bar stays hidden;
# both values mean "hidden" for status purposes.
STATUS_BAR_HIDDEN_VALUES = {STATUS_BAR_HIDDEN, 1}
# Same allowlist as the shipped v1 settings applier. Anything else is REMOVE
# per docs/INVENTORY.md; unknown ids are reported before they are dropped.
PANEL_ELEMENTS_KEEP = [
    "PanelBookmarks",
    "PanelReadingList",
    "PanelDownloads",
    "PanelHistory",
    "PanelWindow",
    "PanelTranslate",
    "PanelSession",
]
KNOWN_REMOVE_PANELS = {
    "PanelMail",
    "PanelCalendar",
    "PanelTasks",
    "PanelFeeds",
    "PanelContacts",
    "PanelNotes",
    "PanelWeb",
    "PanelTranslate",
    "PanelReadingList",
    "PanelSession",
    "PanelWindow",
}
CSS_MODS_EXPERIMENT = "vivaldi-css-mods@1"

# Panels dropped only when --drop-extra-panels is requested (opt-in Tier 2).
EXTRA_PANELS = {"PanelReadingList", "PanelSession", "PanelWindow"}

VERSION_RE = re.compile(r"\d+\.\d+\.\d+\.\d+")

# Vivaldi 8.3 removed four Chromium/Vivaldi prefs that 8.2 still reads. Keep
# the legacy debloat set for 8.2, and use the 8.3+ set on newer builds.
LEGACY_DEBLOAT_LAST = (8, 2)
PERF_DEBLOAT_FIRST = (8, 3)

# Vivaldi 8.3 performance_tuning.* lives in Local State (prefs_definitions
# "chromium_local" group), not Preferences. Values from the bundled bundle.js:
#   Memory Saver (high_efficiency_mode):
#     Never = state 0; Minimum = state 2/aggressiveness 0;
#     Balanced = state 2/aggressiveness 1; Maximum = state 2/aggressiveness 2.
#   Energy Saver (battery_saver_mode.state):
#     Never = 0; Turn On at 20% = 1; On Battery = 2; Always Save Energy = 3.
MEMORY_SAVER_STATE_ON = 2
MEMORY_SAVER_MINIMUM = 0
MEMORY_SAVER_BALANCED = 1
MEMORY_SAVER_MAXIMUM = 2
BATTERY_SAVER_STATE = 1


def version_number(version: str) -> tuple[int, int] | None:
    match = re.match(r"(\d+)\.(\d+)", version or "")
    if not match:
        return None
    return int(match.group(1)), int(match.group(2))


def legacy_debloat_supported(version: str) -> bool:
    number = version_number(version)
    return number is not None and number <= LEGACY_DEBLOAT_LAST


def perf_debloat_supported(version: str) -> bool:
    number = version_number(version)
    return number is None or number >= PERF_DEBLOAT_FIRST


class VslimError(Exception):
    """A user-facing failure. main() prints it and exits 2."""


@dataclass
class Install:
    resources: Path
    root: Path
    version: str


@dataclass
class Profile:
    name: str
    directory: Path
    prefs: Path
    user_data: Path


@dataclass
class StatePaths:
    state_dir: Path
    backups: Path
    state_file: Path
    css_dir: Path


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def ensure_regular_file(path: Path, label: str) -> None:
    if not path.exists():
        raise VslimError(f"{label} not found: {path}")
    if path.is_symlink():
        raise VslimError(f"{label} is a symlink; refusing to write through it: {path}")
    if not path.is_file():
        raise VslimError(f"{label} is not a regular file: {path}")


def fsync_dir(path: Path) -> None:
    try:
        fd = os.open(path, os.O_RDONLY)
    except OSError:
        return
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def write_bytes_atomic(path: Path, data: bytes, mode: int | None = None) -> None:
    """Write via a sibling temp file + rename; never truncate in place."""
    path.parent.mkdir(parents=True, exist_ok=True)
    if mode is None:
        mode = stat.S_IMODE(path.stat().st_mode) if path.exists() else 0o644
    fd, tmp_name = tempfile.mkstemp(
        dir=str(path.parent), prefix=f".{path.name}.", suffix=".tmp"
    )
    tmp = Path(tmp_name)
    try:
        with os.fdopen(fd, "wb") as fh:
            fh.write(data)
            fh.flush()
            os.fsync(fh.fileno())
        os.chmod(tmp, mode)
        os.replace(tmp, path)
        fsync_dir(path.parent)
    except BaseException:
        tmp.unlink(missing_ok=True)
        raise


def read_json(path: Path, label: str) -> dict[str, Any]:
    ensure_regular_file(path, label)
    try:
        obj = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise VslimError(f"cannot read {label}: {exc}") from exc
    if not isinstance(obj, dict):
        raise VslimError(f"{label} root is not a JSON object: {path}")
    return obj


def write_json(path: Path, obj: dict[str, Any]) -> None:
    data = (json.dumps(obj, indent=2, sort_keys=True) + "\n").encode("utf-8")
    write_bytes_atomic(path, data, stat.S_IMODE(path.stat().st_mode) if path.exists() else 0o600)


def get_dict(parent: dict[str, Any], key: str, label: str) -> dict[str, Any]:
    value = parent.get(key)
    if value is None:
        value = {}
        parent[key] = value
    if not isinstance(value, dict):
        raise VslimError(f"{label} is not a JSON object")
    return value


def obj(value: Any) -> dict[str, Any]:
    """Read-only view: treat a missing or non-object value as an empty object."""
    return value if isinstance(value, dict) else {}


def vpn_disable_reasons(ext: dict[str, Any]) -> list[int]:
    """Return the integer disable reasons from an extension entry.

    Chromium stores this as a JSON list of bit values. A malformed value is
    treated as empty here; apply preflight rejects it before writing.
    """
    reasons = ext.get("disable_reasons")
    if not isinstance(reasons, list):
        return []
    return [r for r in reasons if isinstance(r, int) and not isinstance(r, bool)]


def vpn_is_disabled(ext: dict[str, Any]) -> bool:
    """True when the extension entry itself is disabled."""
    return bool({VPN_DISABLE_USER_ACTION, VPN_DISABLE_POLICY} & set(vpn_disable_reasons(ext)))


def vpn_policy_disabled(prefs: dict[str, Any]) -> bool:
    """True when Vivaldi's own kill switch is off.

    This is the authoritative switch: with vivaldi.policy.vpn_enabled false,
    Vivaldi blocks the feature, disables the extension itself and never mounts
    the intro popup that would call management.setEnabled(id, true).
    """
    return obj(obj(prefs.get("vivaldi")).get("policy")).get(VPN_POLICY_KEY) is False


def vpn_disabled_by_prefs(prefs: dict[str, Any]) -> bool:
    """True when the VPN is off by policy, by disable reasons, or both."""
    if vpn_policy_disabled(prefs):
        return True
    ext = obj(obj(prefs.get("extensions")).get("settings")).get(VPN_EXTENSION_ID)
    return isinstance(ext, dict) and vpn_is_disabled(ext)


def safe_profile_label(name: str) -> str:
    return re.sub(r"[^A-Za-z0-9_.-]+", "_", name) or "Default"


def detect_version(resources: Path, override: str | None) -> str:
    if override:
        return override
    env = os.environ.get("VSLIM_VIVALDI_VERSION")
    if env:
        return env
    for name in ("version", "VERSION"):
        candidate = resources / name
        if candidate.is_file():
            match = VERSION_RE.search(candidate.read_text(encoding="utf-8", errors="ignore"))
            if match:
                return match.group(0)
    root = resources.parent.parent
    for binary in (root / "vivaldi-bin", root / "vivaldi", resources / "vivaldi-bin"):
        if not binary.is_file() or not os.access(binary, os.X_OK):
            continue
        try:
            out = subprocess.run(
                [str(binary), "--version"],
                capture_output=True,
                text=True,
                timeout=10,
                check=False,
            ).stdout
        except (OSError, subprocess.SubprocessError):
            continue
        match = VERSION_RE.search(out)
        if match:
            return match.group(0)
    return "unknown"


def detect_install(args: argparse.Namespace) -> Install:
    override = args.install_dir or os.environ.get("VSLIM_INSTALL_DIR")
    candidates: list[Path] = []
    if override:
        candidates.append(Path(override).expanduser())
    else:
        home = Path.home()
        candidates.extend(
            [
                Path("/opt/vivaldi/resources/vivaldi"),
                Path("/usr/lib/vivaldi/resources/vivaldi"),
                Path("/usr/lib64/vivaldi/resources/vivaldi"),
                Path("/opt/vivaldi-snapshot/resources/vivaldi"),
                Path("/usr/lib/vivaldi-snapshot/resources/vivaldi"),
                home / ".local/opt/vivaldi/resources/vivaldi",
                home / ".local/share/vivaldi/resources/vivaldi",
                Path("/snap/vivaldi/current/opt/vivaldi/resources/vivaldi"),
            ]
        )
    seen: set[Path] = set()
    for candidate in candidates:
        try:
            candidate = candidate.resolve()
        except OSError:
            candidate = candidate.absolute()
        if candidate in seen:
            continue
        seen.add(candidate)
        if (candidate / "main.html").is_file():
            root = candidate.parent.parent
            return Install(candidate, root, detect_version(candidate, args.vivaldi_version))
    raise VslimError(
        "Vivaldi install not found. Pass --install-dir pointing at the "
        "resources/vivaldi folder, or install Vivaldi in a standard location."
    )


def detect_profile(args: argparse.Namespace, install: Install) -> Profile:
    name = args.profile or "Default"
    if not re.fullmatch(r"[A-Za-z0-9 _.-]+", name) or name in {".", ".."}:
        raise VslimError(f"invalid profile name: {name!r}")

    override = args.profile_dir or os.environ.get("VSLIM_PROFILE_DIR")
    if override:
        directory = Path(override).expanduser()
        prefs = directory / "Preferences"
        if not prefs.is_file():
            raise VslimError(f"Preferences not found in profile dir: {directory}")
        return Profile(name, directory, prefs, directory.parent)

    config_home = Path(os.environ.get("XDG_CONFIG_HOME", Path.home() / ".config"))
    roots: list[Path] = []
    if "snapshot" in install.root.name:
        roots.extend([config_home / "vivaldi-snapshot", config_home / "vivaldi"])
    else:
        roots.extend([config_home / "vivaldi", config_home / "vivaldi-snapshot"])

    for user_data in roots:
        directory = user_data / name
        prefs = directory / "Preferences"
        if prefs.is_file():
            return Profile(name, directory, prefs, user_data)

    available: list[str] = []
    for user_data in roots:
        if not user_data.is_dir():
            continue
        for child in sorted(user_data.iterdir()):
            if child.is_dir() and (child / "Preferences").is_file():
                available.append(child.name)
    hint = f" Available profiles: {', '.join(sorted(set(available)))}." if available else ""
    raise VslimError(f"Vivaldi profile {name!r} not found.{hint}")


def state_paths(args: argparse.Namespace) -> StatePaths:
    if args.state_dir or os.environ.get("VSLIM_STATE_DIR"):
        state_dir = Path(args.state_dir or os.environ["VSLIM_STATE_DIR"]).expanduser()
    else:
        xdg_state = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state"))
        state_dir = xdg_state / "vslim"

    if args.css_dir or os.environ.get("VSLIM_CSS_DIR"):
        css_dir = Path(args.css_dir or os.environ["VSLIM_CSS_DIR"]).expanduser()
    else:
        xdg_data = Path(os.environ.get("XDG_DATA_HOME", Path.home() / ".local/share"))
        css_dir = xdg_data / "vslim/css"

    backups = state_dir / "backups"
    return StatePaths(state_dir, backups, state_dir / "state.json", css_dir)


def profile_state_file(state_dir: Path, profile_name: str) -> Path:
    """Keep one state file per profile; Default keeps the plain state.json name."""
    if profile_name == "Default":
        return state_dir / "state.json"
    return state_dir / f"state.{safe_profile_label(profile_name)}.json"


def vivaldi_running() -> bool:
    for name in ("vivaldi-bin", "vivaldi"):
        try:
            rc = subprocess.run(
                ["pgrep", "-x", name], capture_output=True, text=True, check=False
            ).returncode
        except OSError:
            # No pgrep: fall back to ps.
            try:
                out = subprocess.run(
                    ["ps", "-eo", "comm="], capture_output=True, text=True, check=False
                ).stdout
            except OSError as exc:
                raise VslimError(f"cannot determine whether Vivaldi is running: {exc}") from exc
            if any(line.strip() in {name, "vivaldi-bin", "vivaldi"} for line in out.splitlines()):
                return True
            return False
        if rc == 0:
            return True
        if rc != 1:
            raise VslimError(f"pgrep failed with exit status {rc}")
    return False


def require_closed() -> None:
    if vivaldi_running():
        raise VslimError(
            "Vivaldi is running. Close it completely first; it rewrites "
            "Preferences and Local State on exit and would discard the changes."
        )


def acquire_lock(paths: StatePaths, enabled: bool) -> int | None:
    if not enabled:
        return None
    paths.state_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    lock_path = paths.state_dir / "vslim.lock"
    fd = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o600)
    try:
        import fcntl
    except ImportError:
        return fd
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError as exc:
        os.close(fd)
        raise VslimError("another vslim apply/revert is already running") from exc
    return fd


def marker_count(text: str, marker: str) -> int:
    return text.count(marker)


def script_count(text: str) -> int:
    return len(re.findall(r"<script\b", text, re.IGNORECASE))


def patched_bytes(pristine: bytes, marker_line: str = MARKER_LINE) -> bytes:
    try:
        text = pristine.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise VslimError(f"main.html is not valid UTF-8: {exc}") from exc
    if marker_line in text:
        raise VslimError("the marker is already present in the source file")
    lines = text.splitlines(keepends=True)
    hits = [
        i
        for i, line in enumerate(lines)
        if BUNDLE_TAG in line
    ]
    if len(hits) != 1:
        raise VslimError(
            f"expected exactly one bundle.js script line, found {len(hits)}"
        )
    index = hits[0]
    ending = "\r\n" if lines[index].endswith("\r\n") else "\n"
    lines.insert(index + 1, marker_line + ending)
    return "".join(lines).encode("utf-8")


def gate_pristine(data: bytes, path: Path) -> None:
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise VslimError(f"main.html is not valid UTF-8: {exc}") from exc
    for needle, label in (
        ("<!DOCTYPE html>", "doctype"),
        ("<head>", "<head>"),
        ("<body>", "<body>"),
        (BACKGROUND_TAG, "background-common-bundle.js tag"),
        (BUNDLE_TAG, "bundle.js tag"),
    ):
        if needle not in text:
            raise VslimError(f"sanity gate: {label} missing from {path}")
    if MARKER in text or LEGACY_MARKER in text:
        raise VslimError("sanity gate: a marker is already present")
    count = script_count(text)
    if count != 2:
        raise VslimError(
            f"sanity gate: found {count} <script> tags, expected exactly 2"
        )
    bundle_lines = [
        line
        for line in text.splitlines()
        if BUNDLE_TAG in line
    ]
    if len(bundle_lines) != 1:
        raise VslimError(
            f"sanity gate: expected one bundle.js line, found {len(bundle_lines)}"
        )


def backup_file(src: Path, dest: Path) -> Path:
    ensure_regular_file(src, "source file")
    data = src.read_bytes()
    digest = sha256_bytes(data)
    if dest.exists():
        if sha256_file(dest) != digest:
            raise VslimError(f"existing backup failed hash verification: {dest}")
        return dest
    dest.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    write_bytes_atomic(dest, data, stat.S_IMODE(src.stat().st_mode))
    if sha256_file(dest) != digest:
        dest.unlink(missing_ok=True)
        raise VslimError(f"backup copy failed verification: {dest}")
    return dest


def backup_glob(paths: StatePaths, label: str, version: str) -> list[Path]:
    return sorted(paths.backups.glob(f"{label}.{version}.*.orig"))


def find_matching_backup(
    paths: StatePaths, version: str, current: bytes, marker_line: str
) -> Path:
    matches: list[Path] = []
    for candidate in backup_glob(paths, "main.html", version):
        try:
            if patched_bytes(candidate.read_bytes(), marker_line) == current:
                matches.append(candidate)
        except (OSError, VslimError):
            continue
    if not matches:
        raise VslimError(
            f"main.html is patched but no matching pristine backup exists for version {version}"
        )
    return matches[0]


def legacy_backup_dirs(paths: StatePaths) -> list[Path]:
    bundle_root = Path(__file__).resolve().parent.parent
    candidates = [
        paths.backups,
        bundle_root.parent / "backups",
        Path.home() / ".local/state/vslim/backups",
    ]
    result: list[Path] = []
    seen: set[Path] = set()
    for candidate in candidates:
        if candidate in seen or not candidate.is_dir():
            continue
        seen.add(candidate)
        result.append(candidate)
    return result


def find_legacy_backup(paths: StatePaths, version: str, current: bytes) -> Path:
    for directory in legacy_backup_dirs(paths):
        for candidate in sorted(directory.glob(f"main.html.{version}.*.orig")):
            try:
                if patched_bytes(candidate.read_bytes(), LEGACY_MARKER_LINE) == current:
                    return candidate
            except (OSError, VslimError):
                continue
    raise VslimError(
        "legacy VPE marker found but no matching pristine backup exists; "
        "cannot migrate safely"
    )


def write_main_target(target: Path, data: bytes, paths: StatePaths) -> None:
    mode = stat.S_IMODE(target.stat().st_mode)
    try:
        write_bytes_atomic(target, data, mode)
        return
    except PermissionError:
        pass

    sudo = shutil.which("sudo")
    if not sudo:
        raise VslimError(
            f"cannot write {target}: permission denied and sudo is not installed. "
            "Run with an account that can write the Vivaldi install folder."
        )
    temp = paths.state_dir / f".vslim-main-{os.getpid()}.tmp"
    write_bytes_atomic(temp, data, 0o644)
    try:
        cmd = [
            sudo,
            sys.executable,
            str(Path(__file__).resolve()),
            "_write-main",
            str(target),
            str(temp),
        ]
        result = subprocess.run(cmd, check=False)
        if result.returncode != 0:
            raise VslimError(
                f"elevated write failed (exit {result.returncode}); no changes made"
            )
    finally:
        temp.unlink(missing_ok=True)


def write_main_helper(target: Path, source: Path) -> int:
    """Hidden elevated helper: atomically replace main.html from a prepared file."""
    if target.name != "main.html":
        print("error: helper only writes a file named main.html", file=sys.stderr)
        return 2
    ensure_regular_file(target, "target main.html")
    ensure_regular_file(source, "prepared main.html")
    data = source.read_bytes()
    mode = stat.S_IMODE(target.stat().st_mode)
    write_bytes_atomic(target, data, mode)
    print(f"wrote {target}")
    return 0


def apply_main(
    install: Install,
    paths: StatePaths,
    migrate_legacy: bool,
    dry_run: bool,
) -> tuple[str, Path | None]:
    main = install.resources / "main.html"
    ensure_regular_file(main, "main.html")
    current = main.read_bytes()
    try:
        text = current.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise VslimError(f"main.html is not valid UTF-8: {exc}") from exc

    vslim_count = marker_count(text, MARKER)
    legacy_count = marker_count(text, LEGACY_MARKER)

    if vslim_count:
        if vslim_count != 1:
            raise VslimError(f"expected exactly one VSLIM marker, found {vslim_count}")
        if legacy_count:
            raise VslimError("both VSLIM and legacy VPE markers are present")
        backup = find_matching_backup(paths, install.version, current, MARKER_LINE)
        return "already", backup

    if legacy_count:
        if not migrate_legacy:
            raise VslimError(
                "legacy VPE marker found. Re-run with --migrate-legacy to "
                "rewrite it to the comment-only VSLIM marker."
            )
        if legacy_count != 1:
            raise VslimError(f"expected exactly one legacy marker, found {legacy_count}")
        source = find_legacy_backup(paths, install.version, current)
        pristine = source.read_bytes()
        dest = paths.backups / f"main.html.{install.version}.{sha256_bytes(pristine)}.orig"
        backup = dest if dry_run else backup_file(source, dest)
        new = patched_bytes(pristine, MARKER_LINE)
        if not dry_run:
            write_main_target(main, new, paths)
        return "migrated", backup

    gate_pristine(current, main)
    dest = paths.backups / f"main.html.{install.version}.{sha256_bytes(current)}.orig"
    backup = dest if dry_run else backup_file(main, dest)
    new = patched_bytes(current, MARKER_LINE)
    if not dry_run:
        write_main_target(main, new, paths)
        check = main.read_bytes()
        if check != new:
            raise VslimError("post-write verification failed: main.html content differs")
        if marker_count(check.decode("utf-8"), MARKER) != 1:
            raise VslimError("post-write verification failed: marker count is not 1")
    return "patched", backup


def sync_css(source: Path, dest: Path, dry_run: bool) -> list[str]:
    if not source.is_dir():
        raise VslimError(f"CSS source folder not found: {source}")
    files = sorted(source.glob("*.css"))
    if not files:
        raise VslimError(f"no .css files found in {source}")
    if source.resolve() == dest.resolve():
        return [f.name for f in files]
    if not dry_run:
        dest.mkdir(parents=True, exist_ok=True)
        for file in files:
            target = dest / file.name
            shutil.copy2(file, target)
            os.chmod(target, 0o644)
        keep = {f.name for f in files}
        for stale in dest.glob("*.css"):
            if stale.name not in keep:
                stale.unlink()
    return [f.name for f in files]


def shared_state_file(paths: StatePaths) -> Path:
    """Local State is browser-wide, so its backup pointer is shared by profiles."""
    return paths.state_dir / "shared.json"


def state_backup_path(paths: StatePaths, key: str) -> Path | None:
    """Return a backup recorded in the profile state file, inside our backups dir."""
    if not paths.state_file.is_file():
        return None
    try:
        state = read_json(paths.state_file, paths.state_file.name)
    except VslimError:
        return None
    value = state.get(key)
    if not isinstance(value, str) or not value:
        return None
    candidate = Path(value)
    try:
        candidate.resolve().relative_to(paths.backups.resolve())
    except (OSError, ValueError):
        return None
    return candidate if candidate.is_file() else None


def shared_backup_path(paths: StatePaths, key: str) -> Path | None:
    path = shared_state_file(paths)
    if not path.is_file():
        return None
    try:
        state = read_json(path, "shared.json")
    except VslimError:
        return None
    value = state.get(key)
    if not isinstance(value, str) or not value:
        return None
    candidate = Path(value)
    try:
        candidate.resolve().relative_to(paths.backups.resolve())
    except (OSError, ValueError):
        return None
    return candidate if candidate.is_file() else None


def local_state_backup(
    paths: StatePaths,
    install: Install,
    local_state: Path,
    dry_run: bool,
) -> Path:
    """One shared backup for the browser-wide Local State file."""
    existing = shared_backup_path(paths, "local_state_backup")
    if existing is None:
        existing = state_backup_path(paths, "local_state_backup")
    if existing is not None:
        return existing
    dest = paths.backups / f"LocalState.{install.version}.{sha256_file(local_state)}.orig"
    backup = dest if dry_run else backup_file(local_state, dest)
    if not dry_run:
        shared_file = shared_state_file(paths)
        shared: dict[str, Any] = {}
        if shared_file.is_file():
            try:
                shared = read_json(shared_file, "shared.json")
            except VslimError:
                shared = {}
        shared["local_state_backup"] = str(backup)
        write_json(shared_file, shared)
    return backup


def prefs_look_applied(prefs: dict[str, Any], css_dir: Path) -> bool:
    v = obj(prefs.get("vivaldi"))
    if obj(v.get("toolbars")).get("panel") == PANEL_TOOLBAR_KEEP:
        return True
    if obj(v.get("appearance")).get("css_ui_mods_directory") == str(css_dir):
        return True
    return vpn_disabled_by_prefs(prefs)


def local_state_looks_applied(state: dict[str, Any]) -> bool:
    if obj(state.get("user_experience_metrics")).get("reporting_enabled") is False:
        return True
    if obj(state.get("url_keyed_anonymized_data_collection")).get("enabled") is False:
        return True
    if obj(state.get("vivaldi")).get("CrashReportingConsentGranted") is False:
        return True
    labs = obj(state.get("browser")).get("enabled_labs_experiments", [])
    return isinstance(labs, list) and CSS_MODS_EXPERIMENT in labs


def backup_for_change(
    paths: StatePaths,
    key: str,
    label: str,
    version: str,
    source: Path,
    looks_applied: bool,
    dry_run: bool,
) -> tuple[Path | None, bool]:
    """Reuse the original backup on repair, create one on a fresh apply.

    Revert must always be able to reach the pre-vslim file. Snapshotting an
    already-modified file on a repair run would make revert a no-op.
    """
    if looks_applied:
        existing = state_backup_path(paths, key)
        if existing is not None:
            return existing, False
    dest = paths.backups / f"{label}.{version}.{sha256_file(source)}.orig"
    if dry_run:
        return dest, True
    return backup_file(source, dest), True


def apply_prefs(
    profile: Profile,
    install: Install,
    paths: StatePaths,
    css_dir: Path,
    keep_vpn: bool,
    purge_vpn: bool,
    dry_run: bool,
    keep_debloat: bool = False,
    keep_mail: bool = False,
    keep_calendar: bool = False,
    keep_feeds: bool = False,
    keep_translate: bool = False,
    keep_background: bool = False,
    keep_promotions: bool = False,
    keep_suggestions: bool = False,
    keep_prefetch: bool = False,
    keep_sw_preload: bool = False,
    disable_pip: bool = False,
    disable_theme_store: bool = False,
    drop_extra_panels: bool = False,
) -> dict[str, Any]:
    prefs = read_json(profile.prefs, "Preferences")
    label = f"Preferences.{safe_profile_label(profile.name)}"
    looks_applied = prefs_look_applied(prefs, css_dir)

    v = get_dict(prefs, "vivaldi", "vivaldi")
    toolbars = get_dict(v, "toolbars", "vivaldi.toolbars")
    status_bar = get_dict(v, "status_bar", "vivaldi.status_bar")
    dashboard = get_dict(v, "dashboard", "vivaldi.dashboard")
    appearance = get_dict(v, "appearance", "vivaldi.appearance")

    changed: list[str] = []
    if toolbars.get("panel") != PANEL_TOOLBAR_KEEP:
        toolbars["panel"] = list(PANEL_TOOLBAR_KEEP)
        changed.append("panel toolbar")
    if status_bar.get("display") not in STATUS_BAR_HIDDEN_VALUES:
        status_bar["display"] = STATUS_BAR_HIDDEN
        changed.append("status bar")
    if dashboard.get("enabled") is not False:
        dashboard["enabled"] = False
        changed.append("dashboard")

    # Tier 1 debloat prefs. Each is written unless the user opted to keep it.
    debloat = not keep_debloat
    legacy = legacy_debloat_supported(install.version)
    if debloat and not keep_mail:
        feats = get_dict(v, "features", "vivaldi.features")
        if feats.get("mail") is not False:
            feats["mail"] = False
            changed.append("feature mail")
    if debloat and not keep_calendar:
        feats = get_dict(v, "features", "vivaldi.features")
        if feats.get("calendar") is not False:
            feats["calendar"] = False
            changed.append("feature calendar")
    if debloat and not keep_feeds:
        feats = get_dict(v, "features", "vivaldi.features")
        if feats.get("feeds") is not False:
            feats["feeds"] = False
            changed.append("feature feeds")
    if debloat and not keep_translate:
        tr = get_dict(v, "translate", "vivaldi.translate")
        if tr.get("enabled") is not False:
            tr["enabled"] = False
            changed.append("translate")
    if debloat and legacy and not keep_background:
        bg = prefs.get("background_mode")
        if not isinstance(bg, dict):
            bg = {}
            prefs["background_mode"] = bg
        if bg.get("enabled") is not False:
            bg["enabled"] = False
            changed.append("background mode")
    if debloat and legacy and not keep_promotions:
        browser = get_dict(prefs, "browser", "browser")
        if browser.get("promotions_enabled") is not False:
            browser["promotions_enabled"] = False
            changed.append("promotions")
    if debloat and not keep_suggestions:
        addr_search = get_dict(get_dict(v, "address_bar", "vivaldi.address_bar"), "search", "vivaldi.address_bar.search")
        if addr_search.get("suggest_enabled") is not False:
            addr_search["suggest_enabled"] = False
            changed.append("search suggestions")
        search = get_dict(prefs, "search", "search")
        if search.get("suggest_enabled") is not False:
            search["suggest_enabled"] = False
            changed.append("chromium search suggestions")
    if debloat and legacy and not keep_prefetch:
        preloading = get_dict(prefs, "preloading", "preloading")
        if preloading.get("prefetch_with_service_worker_enabled") is not False:
            preloading["prefetch_with_service_worker_enabled"] = False
            changed.append("prefetch")
    if debloat and legacy and not keep_sw_preload:
        worker = get_dict(prefs, "worker", "worker")
        if worker.get("service_worker_auto_preload_enabled") is not False:
            worker["service_worker_auto_preload_enabled"] = False
            changed.append("service worker preload")

    dropped: list[str] = []
    unknown: list[str] = []
    panels = v.get("panels")
    if isinstance(panels, dict):
        elements = panels.get("elements")
        if isinstance(elements, list):
            kept = []
            for entry in elements:
                if not isinstance(entry, dict):
                    raise VslimError("vivaldi.panels.elements contains a non-object entry")
                panel_id = entry.get("id")
                keep_panel = panel_id in PANEL_ELEMENTS_KEEP
                if keep_panel and panel_id == "PanelTranslate" and debloat and not keep_translate:
                    keep_panel = False
                if keep_panel and panel_id in EXTRA_PANELS and drop_extra_panels:
                    keep_panel = False
                if keep_panel:
                    kept.append(entry)
                    continue
                if isinstance(panel_id, str):
                    dropped.append(panel_id)
                    if panel_id not in KNOWN_REMOVE_PANELS and not panel_id.startswith(
                        "WEBPANEL_"
                    ):
                        unknown.append(panel_id)
            if kept != elements:
                panels["elements"] = kept
                changed.append("panels")
    if unknown:
        print(
            "warning: dropping panel ids not listed in the inventory: "
            + ", ".join(unknown),
            file=sys.stderr,
        )

    if appearance.get("css_ui_mods_directory") != str(css_dir):
        appearance["css_ui_mods_directory"] = str(css_dir)
        changed.append("css directory")

    vpn_present = False
    vpn_disabled = False
    vpn_removed = False

    extensions = prefs.get("extensions")
    if isinstance(extensions, dict):
        settings = extensions.get("settings")
        if isinstance(settings, dict) and isinstance(settings.get(VPN_EXTENSION_ID), dict):
            vpn_present = True
            vpn_entry = settings[VPN_EXTENSION_ID]
            if purge_vpn and not keep_vpn:
                settings.pop(VPN_EXTENSION_ID, None)
                vpn_removed = True
                changed.append("vpn removed")
            elif not keep_vpn:
                if not vpn_is_disabled(vpn_entry):
                    reasons = set(vpn_disable_reasons(vpn_entry))
                    reasons.add(VPN_DISABLE_USER_ACTION)
                    vpn_entry["disable_reasons"] = sorted(reasons)
                    vpn_entry.pop("state", None)
                    changed.append("vpn disabled")
                elif "state" in vpn_entry:
                    # Clean up the obsolete key left by vslim <= 1.0.0 or an
                    # older Vivaldi. Chromium ignores it.
                    del vpn_entry["state"]
                    changed.append("vpn legacy state removed")

    # The kill switch is the part that survives a launch. disable_reasons alone
    # is undone by Vivaldi's VPN button, which calls management.setEnabled(id,
    # true) as soon as the intro popup mounts; with vpn_enabled false that popup
    # never mounts and Vivaldi disables the extension itself.
    if not keep_vpn:
        if obj(v.get("policy")).get(VPN_POLICY_KEY) is not False:
            get_dict(v, "policy", "vivaldi.policy")[VPN_POLICY_KEY] = False
            changed.append("vpn policy off")
        vpn_disabled = vpn_disabled_by_prefs(prefs)
    else:
        # --keep-vpn: undo only what a previous vslim apply wrote. A value the
        # user turned off in Vivaldi's own settings is left alone.
        if recorded_vpn_disabled(paths):
            if obj(v.get("policy")).get(VPN_POLICY_KEY) is False:
                get_dict(v, "policy", "vivaldi.policy")[VPN_POLICY_KEY] = True
                changed.append("vpn policy restored")
            settings = obj(prefs.get("extensions")).get("settings")
            entry = obj(settings).get(VPN_EXTENSION_ID)
            if isinstance(entry, dict):
                reasons = vpn_disable_reasons(entry)
                kept = [r for r in reasons if r not in (VPN_DISABLE_USER_ACTION, VPN_DISABLE_POLICY)]
                if kept != reasons:
                    if kept:
                        entry["disable_reasons"] = kept
                    else:
                        entry.pop("disable_reasons", None)
                    changed.append("vpn re-enabled")
                if "state" in entry:
                    del entry["state"]
                    changed.append("vpn legacy state removed")
        vpn_disabled = vpn_disabled_by_prefs(prefs)

    # Tier 2: optionally disable the PiP and Theme Store component extensions.
    if disable_pip or disable_theme_store:
        ext_settings = obj(obj(prefs.get("extensions")).get("settings"))
        for ext_id, flag in (
            (PIP_EXTENSION_ID, disable_pip),
            (THEME_STORE_EXTENSION_ID, disable_theme_store),
        ):
            if not flag:
                continue
            entry = ext_settings.get(ext_id)
            if isinstance(entry, dict):
                reasons = set(vpn_disable_reasons(entry))
                reasons.add(VPN_DISABLE_USER_ACTION)
                entry["disable_reasons"] = sorted(reasons)
                entry.pop("state", None)
                changed.append(f"{ext_id} disabled")

    extension_dir = profile.directory / "Extensions" / VPN_EXTENSION_ID
    if purge_vpn and not keep_vpn and extension_dir.is_dir():
        if not dry_run:
            shutil.rmtree(extension_dir)
        vpn_removed = True
        if "vpn removed" not in changed:
            changed.append("vpn removed")

    if not changed:
        backup, _ = backup_for_change(
            paths, "prefs_backup", label, install.version, profile.prefs, looks_applied, dry_run
        )
        return {
            "backup": str(backup) if backup else None,
            "changed": False,
            "dropped_panels": dropped,
            "vpn_present": vpn_present,
            "vpn_disabled": vpn_disabled,
            "vpn_removed": vpn_removed,
        }

    backup, _ = backup_for_change(
        paths, "prefs_backup", label, install.version, profile.prefs, looks_applied, dry_run
    )
    if not dry_run:
        write_json(profile.prefs, prefs)
        check = read_json(profile.prefs, "Preferences")
        check_v = check.get("vivaldi", {})
        if check_v.get("appearance", {}).get("css_ui_mods_directory") != str(css_dir):
            raise VslimError("post-write verification failed: CSS directory pref not set")
        if check_v.get("toolbars", {}).get("panel") != PANEL_TOOLBAR_KEEP:
            raise VslimError("post-write verification failed: panel toolbar not set")
        if check_v.get("status_bar", {}).get("display") not in STATUS_BAR_HIDDEN_VALUES:
            raise VslimError("post-write verification failed: status bar not hidden")

    return {
        "backup": str(backup) if backup else None,
        "changed": True,
        "dropped_panels": dropped,
        "vpn_present": vpn_present,
        "vpn_disabled": vpn_disabled,
        "vpn_removed": vpn_removed,
    }


def apply_local_state(
    profile: Profile,
    install: Install,
    paths: StatePaths,
    dry_run: bool,
    high_efficiency: bool = False,
    high_efficiency_aggressive: bool = False,
    battery_saver: bool = False,
) -> dict[str, Any]:
    local_state = profile.user_data / "Local State"
    state = read_json(local_state, "Local State")
    looks_applied = local_state_looks_applied(state)

    metrics = get_dict(state, "user_experience_metrics", "user_experience_metrics")
    ukm = get_dict(
        state,
        "url_keyed_anonymized_data_collection",
        "url_keyed_anonymized_data_collection",
    )
    v = get_dict(state, "vivaldi", "vivaldi")
    browser = get_dict(state, "browser", "browser")
    labs = browser.get("enabled_labs_experiments")
    if labs is None:
        labs = []
        browser["enabled_labs_experiments"] = labs
    if not isinstance(labs, list):
        raise VslimError("browser.enabled_labs_experiments is not a list")

    changed: list[str] = []
    if metrics.get("reporting_enabled") is not False:
        metrics["reporting_enabled"] = False
        changed.append("uma")
    if ukm.get("enabled") is not False:
        ukm["enabled"] = False
        changed.append("ukm")
    if v.get("CrashReportingConsentGranted") is not False:
        v["CrashReportingConsentGranted"] = False
        changed.append("crash")
    if CSS_MODS_EXPERIMENT not in labs:
        labs.append(CSS_MODS_EXPERIMENT)
        changed.append("css experiment")

    # Opt-in Vivaldi 8.3+ performance tuning (Local State, Chromium integer
    # enums). Older Preferences copies from vslim 1.0.5 are intentionally left
    # untouched: Vivaldi ignores them.
    perf = perf_debloat_supported(install.version)
    he_enabled = high_efficiency or high_efficiency_aggressive
    if he_enabled and not perf:
        print(
            "warning: --high-efficiency is only supported on Vivaldi 8.3+; ignored",
            file=sys.stderr,
        )
    elif he_enabled:
        tuning = get_dict(state, "performance_tuning", "Local State performance_tuning")
        mode = get_dict(
            tuning,
            "high_efficiency_mode",
            "Local State performance_tuning.high_efficiency_mode",
        )
        if mode.get("state") != MEMORY_SAVER_STATE_ON:
            mode["state"] = MEMORY_SAVER_STATE_ON
            changed.append("high efficiency mode")
        target_aggr = (
            MEMORY_SAVER_MAXIMUM if high_efficiency_aggressive else MEMORY_SAVER_BALANCED
        )
        if mode.get("aggressiveness") != target_aggr:
            mode["aggressiveness"] = target_aggr
            changed.append("high efficiency aggressiveness")
    if battery_saver and not perf:
        print(
            "warning: --battery-saver is only supported on Vivaldi 8.3+; ignored",
            file=sys.stderr,
        )
    elif battery_saver:
        tuning = get_dict(state, "performance_tuning", "Local State performance_tuning")
        saver = get_dict(
            tuning,
            "battery_saver_mode",
            "Local State performance_tuning.battery_saver_mode",
        )
        if saver.get("state") != BATTERY_SAVER_STATE:
            saver["state"] = BATTERY_SAVER_STATE
            changed.append("battery saver mode")

    stats = v.get("stats") if isinstance(v.get("stats"), dict) else {}
    stats_info = {
        "present": bool(stats),
        "pings_since_last_month": stats.get("pings_since_last_month"),
        "unique_user_id_present": bool(v.get("unique_user_id")),
        "note": (
            "Vivaldi's own user-counting ping is not disabled in safe mode; "
            "it shares update.vivaldi.com with the updater."
        ),
    }

    backup = local_state_backup(paths, install, local_state, dry_run)
    if not changed:
        return {
            "backup": str(backup) if backup else None,
            "changed": False,
            "stats": stats_info,
        }
    if not dry_run:
        write_json(local_state, state)
        check = read_json(local_state, "Local State")
        if check.get("user_experience_metrics", {}).get("reporting_enabled") is not False:
            raise VslimError("post-write verification failed: UMA reporting not disabled")
        if check.get("url_keyed_anonymized_data_collection", {}).get("enabled") is not False:
            raise VslimError("post-write verification failed: UKM not disabled")
        if check.get("vivaldi", {}).get("CrashReportingConsentGranted") is not False:
            raise VslimError("post-write verification failed: crash consent not disabled")
        if CSS_MODS_EXPERIMENT not in check.get("browser", {}).get("enabled_labs_experiments", []):
            raise VslimError("post-write verification failed: CSS labs experiment not enabled")
        check_tuning = obj(check.get("performance_tuning"))
        if he_enabled and perf:
            check_mode = obj(check_tuning.get("high_efficiency_mode"))
            target_aggr = (
                MEMORY_SAVER_MAXIMUM if high_efficiency_aggressive else MEMORY_SAVER_BALANCED
            )
            if check_mode.get("state") != MEMORY_SAVER_STATE_ON:
                raise VslimError("post-write verification failed: high efficiency state not set")
            if check_mode.get("aggressiveness") != target_aggr:
                raise VslimError(
                    "post-write verification failed: high efficiency aggressiveness not set"
                )
        if battery_saver and perf:
            if obj(check_tuning.get("battery_saver_mode")).get("state") != BATTERY_SAVER_STATE:
                raise VslimError("post-write verification failed: battery saver state not set")

    return {
        "backup": str(backup) if backup else None,
        "changed": True,
        "stats": stats_info,
    }


def write_state(
    install: Install,
    profile: Profile,
    paths: StatePaths,
    main_backup: Path | None,
    prefs_info: dict[str, Any],
    local_state_info: dict[str, Any],
    css_files: list[str],
    dry_run: bool,
) -> None:
    if dry_run:
        return
    state = {
        "schema": SCHEMA,
        "tool": TOOL,
        "tool_version": TOOL_VERSION,
        "installed_version": install.version,
        "main_html": str(install.resources / "main.html"),
        "main_sha256": sha256_file(install.resources / "main.html"),
        "main_backup": str(main_backup) if main_backup else None,
        "profile": profile.name,
        "profile_dir": str(profile.directory),
        "prefs": str(profile.prefs),
        "prefs_backup": prefs_info.get("backup"),
        "local_state": str(profile.user_data / "Local State"),
        "local_state_backup": local_state_info.get("backup"),
        "css_dir": str(paths.css_dir),
        "css_files": css_files,
        "vpn_extension_id": VPN_EXTENSION_ID,
        "vpn_present": prefs_info.get("vpn_present"),
        "vpn_disabled": prefs_info.get("vpn_disabled"),
        "vpn_removed": prefs_info.get("vpn_removed"),
        "debloat_options": prefs_info.get("debloat_options"),
        "telemetry": {
            "user_experience_metrics.reporting_enabled": False,
            "url_keyed_anonymized_data_collection.enabled": False,
            "vivaldi.CrashReportingConsentGranted": False,
        },
        "vivaldi_stats": local_state_info.get("stats"),
        "updated_at": __import__("datetime").datetime.now(
            __import__("datetime").timezone.utc
        ).isoformat(),
    }
    write_json(paths.state_file, state)


def preflight(profile: Profile) -> None:
    """Validate both JSON files before any file is written."""
    prefs = read_json(profile.prefs, "Preferences")
    v = prefs.get("vivaldi")
    if v is not None and not isinstance(v, dict):
        raise VslimError('"vivaldi" is not a JSON object')
    for key in ("toolbars", "panels", "status_bar", "dashboard", "appearance", "policy"):
        value = obj(v).get(key)
        if value is not None and not isinstance(value, dict):
            raise VslimError(f'"vivaldi.{key}" is not a JSON object')
    policy_value = obj(obj(v).get("policy")).get(VPN_POLICY_KEY)
    if policy_value is not None and not isinstance(policy_value, bool):
        raise VslimError(f'"vivaldi.policy.{VPN_POLICY_KEY}" is not a boolean')
    elements = obj(obj(v).get("panels")).get("elements")
    if elements is not None:
        if not isinstance(elements, list) or any(not isinstance(e, dict) for e in elements):
            raise VslimError('"vivaldi.panels.elements" is not a list of objects')
    extensions = prefs.get("extensions")
    if extensions is not None and not isinstance(extensions, dict):
        raise VslimError('"extensions" is not a JSON object')
    settings = obj(extensions).get("settings")
    if settings is not None and not isinstance(settings, dict):
        raise VslimError('"extensions.settings" is not a JSON object')
    vpn = obj(settings).get(VPN_EXTENSION_ID)
    if vpn is not None and not isinstance(vpn, dict):
        raise VslimError("the Proton VPN extension entry is not a JSON object")
    if isinstance(vpn, dict):
        reasons = vpn.get("disable_reasons")
        if reasons is not None and (
            not isinstance(reasons, list)
            or any(not isinstance(r, int) or isinstance(r, bool) for r in reasons)
        ):
            raise VslimError(
                "the Proton VPN disable_reasons value is not a list of integers"
            )

    local_state = read_json(profile.user_data / "Local State", "Local State")
    for key in (
        "user_experience_metrics",
        "url_keyed_anonymized_data_collection",
        "vivaldi",
        "browser",
        "performance_tuning",
    ):
        value = local_state.get(key)
        if value is not None and not isinstance(value, dict):
            raise VslimError(f'"{key}" in Local State is not a JSON object')
    tuning = obj(local_state.get("performance_tuning"))
    for key in ("high_efficiency_mode", "battery_saver_mode"):
        value = tuning.get(key)
        if value is not None and not isinstance(value, dict):
            raise VslimError(f'"performance_tuning.{key}" in Local State is not a JSON object')
    labs = obj(local_state.get("browser")).get("enabled_labs_experiments")
    if labs is not None and not isinstance(labs, list):
        raise VslimError('"browser.enabled_labs_experiments" is not a list')


def apply_command(args: argparse.Namespace) -> int:
    install = detect_install(args)
    profile = detect_profile(args, install)
    paths = state_paths(args)
    paths.state_file = profile_state_file(paths.state_dir, profile.name)
    if not args.dry_run:
        require_closed()
    preflight(profile)
    main = install.resources / "main.html"
    ensure_regular_file(main, "main.html")
    css_source = Path(__file__).resolve().parent.parent / "css"
    if not css_source.is_dir():
        raise VslimError(f"CSS source folder not found: {css_source}")
    if not any(css_source.glob("*.css")):
        raise VslimError(f"no .css files found in {css_source}")
    lock_fd = acquire_lock(paths, enabled=not args.dry_run)
    try:
        css_files = sync_css(css_source, paths.css_dir, args.dry_run)
        action, main_backup = apply_main(
            install, paths, args.migrate_legacy, args.dry_run
        )
        debloat = bool(getattr(args, "debloat", False))
        disable_pip = bool(getattr(args, "disable_pip", False) or debloat)
        disable_theme_store = bool(getattr(args, "disable_theme_store", False) or debloat)
        drop_extra_panels = bool(getattr(args, "drop_extra_panels", False) or debloat)
        prefs_info = apply_prefs(
            profile,
            install,
            paths,
            paths.css_dir,
            args.keep_vpn,
            args.purge_vpn,
            args.dry_run,
            keep_debloat=args.keep_debloat,
            keep_mail=args.keep_mail,
            keep_calendar=args.keep_calendar,
            keep_feeds=args.keep_feeds,
            keep_translate=args.keep_translate,
            keep_background=args.keep_background,
            keep_promotions=args.keep_promotions,
            keep_suggestions=args.keep_suggestions,
            keep_prefetch=args.keep_prefetch,
            keep_sw_preload=args.keep_sw_preload,
            disable_pip=disable_pip,
            disable_theme_store=disable_theme_store,
            drop_extra_panels=drop_extra_panels,
        )
        local_state_info = apply_local_state(
            profile,
            install,
            paths,
            args.dry_run,
            high_efficiency=bool(
                getattr(args, "high_efficiency", False)
                or getattr(args, "high_efficiency_aggressive", False)
            ),
            high_efficiency_aggressive=bool(getattr(args, "high_efficiency_aggressive", False)),
            battery_saver=bool(getattr(args, "battery_saver", False)),
        )
        prefs_info["debloat_options"] = {
            "keep_debloat": bool(args.keep_debloat),
            "keep_mail": bool(args.keep_mail),
            "keep_calendar": bool(args.keep_calendar),
            "keep_feeds": bool(args.keep_feeds),
            "keep_translate": bool(args.keep_translate),
            "keep_background": bool(args.keep_background),
            "keep_promotions": bool(args.keep_promotions),
            "keep_suggestions": bool(args.keep_suggestions),
            "keep_prefetch": bool(args.keep_prefetch),
            "keep_sw_preload": bool(args.keep_sw_preload),
            "disable_pip": disable_pip,
            "disable_theme_store": disable_theme_store,
            "drop_extra_panels": drop_extra_panels,
            "high_efficiency": bool(getattr(args, "high_efficiency", False) or getattr(args, "high_efficiency_aggressive", False)),
            "high_efficiency_aggressive": bool(getattr(args, "high_efficiency_aggressive", False)),
            "battery_saver": bool(getattr(args, "battery_saver", False)),
        }
        write_state(
            install,
            profile,
            paths,
            main_backup,
            prefs_info,
            local_state_info,
            css_files,
            args.dry_run,
        )
    finally:
        if lock_fd is not None:
            os.close(lock_fd)

    prefix = "DRY RUN — would " if args.dry_run else ""
    print(f"{prefix}apply Vivaldi Slim")
    print(f"  install : {install.resources} ({install.version})")
    print(f"  profile : {profile.name} ({profile.directory})")
    print(f"  main    : {action}")
    print(f"  backup  : {main_backup}")
    print(f"  css     : {paths.css_dir} ({len(css_files)} file(s))")
    print(f"  panels  : dropped {prefs_info['dropped_panels'] or 'none'}")
    print(f"  vpn     : present={prefs_info['vpn_present']} disabled={prefs_info['vpn_disabled']} removed={prefs_info['vpn_removed']}")
    print("  telemetry: UMA=false UKM=false crash=false")
    print(f"  vivaldi stats: {local_state_info['stats']['note']}")
    if args.dry_run:
        print("  no files were written")
    return 0


def other_profile_applied(paths: StatePaths, current_name: str) -> str | None:
    """Return another profile that still has vslim prefs applied, if any.

    Local State is shared by every Vivaldi profile, so reverting it while a
    second profile is still slimmed would silently re-enable telemetry there.
    """
    if not paths.state_dir.is_dir():
        return None
    for state_file in sorted(paths.state_dir.glob("state*.json")):
        if state_file.name == paths.state_file.name:
            continue
        try:
            state = read_json(state_file, state_file.name)
        except VslimError:
            continue
        name = state.get("profile")
        prefs_path = state.get("prefs")
        if not isinstance(name, str) or name == current_name or not isinstance(prefs_path, str):
            continue
        css_dir = state.get("css_dir")
        css = Path(css_dir) if isinstance(css_dir, str) else paths.css_dir
        try:
            prefs = read_json(Path(prefs_path), "Preferences")
        except VslimError:
            continue
        if prefs_look_applied(prefs, css):
            return name
    return None


def recorded_vpn_disabled(paths: StatePaths) -> bool:
    """True when this profile's recorded apply disabled the VPN."""
    if not paths.state_file.is_file():
        return False
    try:
        state = read_json(paths.state_file, paths.state_file.name)
    except VslimError:
        return False
    return state.get("vpn_disabled") is True


def vpn_kept_by_state(paths: StatePaths) -> bool:
    """True when the recorded apply used --keep-vpn and nothing was purged."""
    if not paths.state_file.is_file():
        return False
    try:
        state = read_json(paths.state_file, paths.state_file.name)
    except VslimError:
        return False
    return (
        state.get("vpn_present") is True
        and state.get("vpn_disabled") is False
        and state.get("vpn_removed") is not True
    )


def debloat_options_from_state(paths: StatePaths) -> dict[str, bool]:
    """Return recorded debloat options (default all applied for new schema)."""
    if not paths.state_file.is_file():
        return {}
    try:
        state = read_json(paths.state_file, paths.state_file.name)
    except VslimError:
        return {}
    opts = state.get("debloat_options")
    if not isinstance(opts, dict):
        return {}
    return {k: bool(v) for k, v in opts.items() if isinstance(v, bool)}


def tier1_applied(opts: dict[str, bool], keep_key: str) -> bool:
    """True when a Tier 1 pref was meant to be changed by the recorded apply."""
    if not opts or opts.get("keep_debloat"):
        return False
    return not opts.get(keep_key, True)


def backup_matches_current(backup: Path, current: bytes, marker_line: str) -> bool:
    try:
        return patched_bytes(backup.read_bytes(), marker_line) == current
    except (OSError, VslimError):
        return False


def revert_command(args: argparse.Namespace) -> int:
    install = detect_install(args)
    profile = detect_profile(args, install)
    paths = state_paths(args)
    paths.state_file = profile_state_file(paths.state_dir, profile.name)
    require_closed()
    lock_fd = acquire_lock(paths, enabled=True)
    try:
        main = install.resources / "main.html"
        ensure_regular_file(main, "main.html")
        current = main.read_bytes()
        text = current.decode("utf-8")
        main_restored = False
        if MARKER in text:
            backup = state_backup_path(paths, "main_backup")
            if backup is None or not backup_matches_current(backup, current, MARKER_LINE):
                backup = find_matching_backup(paths, install.version, current, MARKER_LINE)
            write_main_target(main, backup.read_bytes(), paths)
            main_restored = True
        elif LEGACY_MARKER in text:
            backup = find_legacy_backup(paths, install.version, current)
            write_main_target(main, backup.read_bytes(), paths)
            main_restored = True

        prefs_restored = False
        local_state_restored = False
        local_state_skipped = False
        if not args.main_only:
            prefs = read_json(profile.prefs, "Preferences")
            if prefs_look_applied(prefs, paths.css_dir):
                prefs_backup = state_backup_path(paths, "prefs_backup")
                if prefs_backup is None:
                    prefs_backup = latest_backup(
                        paths, f"Preferences.{safe_profile_label(profile.name)}", install.version
                    )
                if prefs_backup is None:
                    raise VslimError(
                        "Preferences has vslim changes but no backup exists; "
                        "refusing a partial revert (use --main-only if that is intended)"
                    )
                read_json(prefs_backup, "Preferences backup")
                write_bytes_atomic(
                    profile.prefs,
                    prefs_backup.read_bytes(),
                    stat.S_IMODE(profile.prefs.stat().st_mode),
                )
                prefs_restored = True

            local_state = profile.user_data / "Local State"
            state = read_json(local_state, "Local State")
            if local_state_looks_applied(state):
                other = other_profile_applied(paths, profile.name)
                if other is not None:
                    local_state_skipped = True
                else:
                    local_state_backup = shared_backup_path(paths, "local_state_backup")
                    if local_state_backup is None:
                        local_state_backup = state_backup_path(paths, "local_state_backup")
                    if local_state_backup is None:
                        local_state_backup = latest_backup(paths, "LocalState", install.version)
                    if local_state_backup is None:
                        raise VslimError(
                            "Local State has vslim changes but no backup exists; "
                            "refusing a partial revert (use --main-only if that is intended)"
                        )
                    read_json(local_state_backup, "Local State backup")
                    write_bytes_atomic(
                        local_state,
                        local_state_backup.read_bytes(),
                        stat.S_IMODE(local_state.stat().st_mode),
                    )
                    local_state_restored = True

        if args.purge:
            if paths.css_dir.is_dir():
                shutil.rmtree(paths.css_dir)
            legacy_mods = install.resources / "rex-mods"
            if legacy_mods.is_dir():
                shutil.rmtree(legacy_mods)
            if paths.state_dir.is_dir():
                shutil.rmtree(paths.state_dir)
    finally:
        if lock_fd is not None:
            os.close(lock_fd)

    print("revert Vivaldi Slim")
    print(f"  install : {install.resources} ({install.version})")
    print(f"  profile : {profile.name} ({profile.directory})")
    print(f"  main    : {'restored' if main_restored else 'already clean'}")
    if not args.main_only:
        print(f"  prefs   : {'restored' if prefs_restored else 'already clean'}")
        if local_state_skipped:
            print("  state   : left applied (another profile still uses this browser-wide file)")
        else:
            print(f"  state   : {'restored' if local_state_restored else 'already clean'}")
    if args.purge:
        print("  purge   : removed CSS, legacy rex-mods, and vslim state")
    return 0


def latest_backup(paths: StatePaths, label: str, version: str) -> Path | None:
    matches = backup_glob(paths, label, version)
    if not matches:
        return None
    if len(matches) > 1:
        # Prefer the newest by mtime; all are pristine snapshots for this version.
        matches.sort(key=lambda p: p.stat().st_mtime, reverse=True)
    return matches[0]


def status_checks(
    args: argparse.Namespace,
) -> tuple[dict[str, Any], list[dict[str, str]], int]:
    result: dict[str, Any] = {"tool": TOOL, "tool_version": TOOL_VERSION}
    checks: list[dict[str, str]] = []

    def add(name: str, status: str, detail: str, fix: str = "") -> None:
        checks.append({"name": name, "status": status, "detail": detail, "fix": fix})

    try:
        install = detect_install(args)
        result["install"] = {
            "resources": str(install.resources),
            "version": install.version,
        }
        add("install", "pass", f"{install.resources} ({install.version})")
    except VslimError as exc:
        add("install", "fail", str(exc), "install Vivaldi or pass --install-dir")
        return result, checks, 2

    try:
        profile = detect_profile(args, install)
        result["profile"] = {
            "name": profile.name,
            "directory": str(profile.directory),
        }
        add("profile", "pass", f"{profile.name} ({profile.directory})")
    except VslimError as exc:
        add("profile", "fail", str(exc), "pass --profile <name>")
        return result, checks, 2

    paths = state_paths(args)
    paths.state_file = profile_state_file(paths.state_dir, profile.name)
    try:
        running = vivaldi_running()
        add(
            "vivaldi-running",
            "info",
            "running (close it before apply/revert)" if running else "closed",
        )
    except VslimError as exc:
        add("vivaldi-running", "fail", str(exc), "install pgrep or check manually")

    main = install.resources / "main.html"
    try:
        ensure_regular_file(main, "main.html")
        text = main.read_text(encoding="utf-8")
        vslim = marker_count(text, MARKER)
        legacy = marker_count(text, LEGACY_MARKER)
        result["main"] = {"marker": vslim, "legacy_marker": legacy}
        if vslim == 1 and legacy == 0:
            backup = find_matching_backup(paths, install.version, main.read_bytes(), MARKER_LINE)
            add("main-patch", "pass", f"one VSLIM marker; backup {backup.name}")
        elif legacy:
            add(
                "main-patch",
                "fail",
                f"legacy VPE marker(s): {legacy}",
                "run apply --migrate-legacy",
            )
        else:
            add("main-patch", "fail", f"VSLIM marker count: {vslim}", "run apply")
    except (OSError, VslimError) as exc:
        add("main-patch", "fail", str(exc), "run apply")

    try:
        prefs = read_json(profile.prefs, "Preferences")
        v = obj(prefs.get("vivaldi"))
        toolbar = obj(v.get("toolbars")).get("panel")
        status_bar = obj(v.get("status_bar")).get("display")
        dashboard = obj(v.get("dashboard")).get("enabled")
        css_pref = obj(v.get("appearance")).get("css_ui_mods_directory")
        elements = obj(v.get("panels")).get("elements", [])
        panels = [e.get("id") for e in elements if isinstance(e, dict)] if isinstance(elements, list) else []
        dropped = [p for p in panels if p not in PANEL_ELEMENTS_KEEP]
        ext = obj(obj(prefs.get("extensions")).get("settings")).get(VPN_EXTENSION_ID)
        vpn_present = isinstance(ext, dict)
        vpn_reasons = vpn_disable_reasons(ext) if vpn_present else []
        vpn_policy = vpn_policy_disabled(prefs)
        vpn_disabled = vpn_policy or bool(
            {VPN_DISABLE_USER_ACTION, VPN_DISABLE_POLICY} & set(vpn_reasons)
        )
        vpn_kept = vpn_present and not vpn_disabled and vpn_kept_by_state(paths)
        if not vpn_present:
            vpn_display = "absent"
        elif vpn_disabled:
            vpn_display = "disabled"
        elif vpn_kept:
            vpn_display = "enabled(kept)"
        else:
            vpn_display = "enabled"

        opts = debloat_options_from_state(paths)
        legacy = legacy_debloat_supported(install.version)
        perf = perf_debloat_supported(install.version)
        debloat_detail_parts = []
        debloat_ok = True

        feats = obj(v.get("features"))
        for feat in ("mail", "calendar", "feeds"):
            applied = tier1_applied(opts, "keep_" + feat)
            val = feats.get(feat)
            debloat_detail_parts.append(f"{feat}={val}")
            if applied and val is not False:
                debloat_ok = False
        applied = tier1_applied(opts, "keep_translate")
        tr_val = obj(v.get("translate")).get("enabled")
        debloat_detail_parts.append(f"translate={tr_val}")
        if applied and tr_val is not False:
            debloat_ok = False
        addr_sug = obj(obj(v.get("address_bar")).get("search")).get("suggest_enabled")
        top_sug = obj(prefs.get("search")).get("suggest_enabled")
        debloat_detail_parts.append(f"suggest={addr_sug}/{top_sug}")
        applied = tier1_applied(opts, "keep_suggestions")
        if applied and not (addr_sug is False and top_sug is False):
            debloat_ok = False

        # 8.2-only legacy prefs (removed in 8.3).
        bg_val = obj(prefs.get("background_mode")).get("enabled")
        promo_val = obj(prefs.get("browser")).get("promotions_enabled")
        pref_val = obj(prefs.get("preloading")).get("prefetch_with_service_worker_enabled")
        sw_val = obj(prefs.get("worker")).get("service_worker_auto_preload_enabled")
        if legacy:
            for key, keep_key, val in (
                ("bg", "keep_background", bg_val),
                ("promos", "keep_promotions", promo_val),
                ("prefetch", "keep_prefetch", pref_val),
                ("swpreload", "keep_sw_preload", sw_val),
            ):
                applied = tier1_applied(opts, keep_key)
                debloat_detail_parts.append(f"{key}={val}")
                if applied and val is not False:
                    debloat_ok = False
        else:
            debloat_detail_parts.append("bg=n/a promos=n/a prefetch=n/a swpreload=n/a")

        # Opt-in 8.3+ performance tuning lives in Local State (the 1.0.5
        # Preferences copy is ignored by Vivaldi).
        local_for_tuning = read_json(profile.user_data / "Local State", "Local State")
        tuning = obj(local_for_tuning.get("performance_tuning"))
        he_mode = obj(tuning.get("high_efficiency_mode"))
        he_state = he_mode.get("state")
        he_aggr = he_mode.get("aggressiveness")
        bs_state = obj(tuning.get("battery_saver_mode")).get("state")
        opt_high_eff = opts.get("high_efficiency") or opts.get("high_efficiency_aggressive")
        opt_high_eff_aggr = opts.get("high_efficiency_aggressive")
        if opt_high_eff and perf:
            expected_aggr = (
                MEMORY_SAVER_MAXIMUM if opt_high_eff_aggr else MEMORY_SAVER_BALANCED
            )
            if he_state != MEMORY_SAVER_STATE_ON or he_aggr != expected_aggr:
                debloat_ok = False
        if opts.get("battery_saver") and perf and bs_state != BATTERY_SAVER_STATE:
            debloat_ok = False
        if opt_high_eff:
            debloat_detail_parts.append(f"higheff={he_state}/{he_aggr}")
        if opts.get("battery_saver"):
            debloat_detail_parts.append(f"batterysaver={bs_state}")

        ext_settings = obj(obj(prefs.get("extensions")).get("settings"))
        pip_entry = ext_settings.get(PIP_EXTENSION_ID)
        ts_entry = ext_settings.get(THEME_STORE_EXTENSION_ID)
        pip_disabled = isinstance(pip_entry, dict) and vpn_is_disabled(pip_entry)
        ts_disabled = isinstance(ts_entry, dict) and vpn_is_disabled(ts_entry)
        # PiP and Theme Store are Chromium component extensions. Vivaldi clears
        # user-disable reasons from component extensions on each launch, so a
        # recorded --disable-pip / --disable-theme-store request is best-effort
        # and must not fail status when the extension is enabled again.
        best_effort = "best-effort (component; Vivaldi re-enables on launch)"
        pip_requested = bool(opts.get("disable_pip"))
        ts_requested = bool(opts.get("disable_theme_store"))
        if pip_entry is None:
            pip_state = "absent"
        elif pip_disabled:
            pip_state = "disabled"
        elif pip_requested:
            pip_state = best_effort
        else:
            pip_state = "present"
        if ts_entry is None:
            ts_state = "absent"
        elif ts_disabled:
            ts_state = "disabled"
        elif ts_requested:
            ts_state = best_effort
        else:
            ts_state = "present"
        debloat_detail_parts.append("pip=" + pip_state)
        debloat_detail_parts.append("themestore=" + ts_state)

        result["prefs"] = {
            "toolbar": toolbar,
            "status_bar": status_bar,
            "dashboard": dashboard,
            "css_dir": css_pref,
            "panels": panels,
            "vpn_present": vpn_present,
            "vpn_disabled": vpn_disabled,
            "vpn_policy_disabled": vpn_policy,
            "vpn_reasons": vpn_reasons,
            "debloat": {
                "mail": feats.get("mail"),
                "calendar": feats.get("calendar"),
                "feeds": feats.get("feeds"),
                "translate": tr_val,
                "background": bg_val,
                "promotions": promo_val,
                "suggest": addr_sug,
                "prefetch": pref_val,
                "sw_preload": sw_val,
                "high_efficiency": he_state,
                "high_efficiency_aggressiveness": he_aggr,
                "battery_saver": bs_state,
                "pip_disabled": pip_disabled,
                "theme_store_disabled": ts_disabled,
            },
        }
        prefs_ok = (
            toolbar == PANEL_TOOLBAR_KEEP
            and status_bar in STATUS_BAR_HIDDEN_VALUES
            and dashboard is False
            and css_pref == str(paths.css_dir)
            and not dropped
            and (not vpn_present or vpn_disabled or vpn_kept)
            and debloat_ok
        )
        add(
            "prefs",
            "pass" if prefs_ok else "fail",
            f"toolbar={toolbar} status={status_bar} dashboard={dashboard} css={css_pref} vpn={vpn_display}",
            "run apply" if not prefs_ok else "",
        )
        add(
            "debloat",
            "pass" if debloat_ok else "fail",
            " ".join(debloat_detail_parts),
            "run apply" if not debloat_ok else "",
        )
    except (OSError, VslimError) as exc:
        add("prefs", "fail", str(exc), "run apply")

    local_state = profile.user_data / "Local State"
    try:
        state = read_json(local_state, "Local State")
        uma = obj(state.get("user_experience_metrics")).get("reporting_enabled")
        ukm = obj(state.get("url_keyed_anonymized_data_collection")).get("enabled")
        crash = obj(state.get("vivaldi")).get("CrashReportingConsentGranted")
        labs = obj(state.get("browser")).get("enabled_labs_experiments", [])
        stats = obj(obj(state.get("vivaldi")).get("stats"))
        result["telemetry"] = {"uma": uma, "ukm": ukm, "crash": crash}
        result["vivaldi_stats"] = {
            "present": bool(stats),
            "pings_since_last_month": stats.get("pings_since_last_month"),
            "unique_user_id_present": bool(obj(state.get("vivaldi")).get("unique_user_id")),
        }
        telemetry_ok = uma is False and ukm is False and crash is False and CSS_MODS_EXPERIMENT in labs
        add(
            "telemetry",
            "pass" if telemetry_ok else "fail",
            f"UMA={uma} UKM={ukm} crash={crash} css-experiment={CSS_MODS_EXPERIMENT in labs}",
            "run apply" if not telemetry_ok else "",
        )
        add(
            "vivaldi-stats",
            "info",
            "not disabled in safe mode (shares update.vivaldi.com with the updater)",
            "blocking update.vivaldi.com would break updates; not supported by vslim",
        )
    except (OSError, VslimError) as exc:
        add("telemetry", "fail", str(exc), "run apply")

    css_file = paths.css_dir / "hide-decoration.css"
    if css_file.is_file():
        add("css", "pass", str(css_file))
    else:
        add("css", "fail", f"missing {css_file}", "run apply")

    if paths.state_file.is_file():
        missing_backups = []
        if state_backup_path(paths, "main_backup") is None:
            missing_backups.append("main.html")
        if state_backup_path(paths, "prefs_backup") is None:
            missing_backups.append("Preferences")
        if (
            shared_backup_path(paths, "local_state_backup") is None
            and state_backup_path(paths, "local_state_backup") is None
        ):
            missing_backups.append("Local State")
        if missing_backups:
            add(
                "backups",
                "fail",
                "missing or invalid: " + ", ".join(missing_backups),
                "run apply; if main.html is already patched without a backup, restore Vivaldi first",
            )
        else:
            add("backups", "pass", "main.html, Preferences, Local State")

    if paths.state_file.is_file():
        try:
            state = read_json(paths.state_file, paths.state_file.name)
            result["state"] = state
            if state.get("installed_version") != install.version:
                add(
                    "state",
                    "fail",
                    f"state version {state.get('installed_version')} != install {install.version}",
                    "run apply to repair after the update",
                )
            elif state.get("main_sha256") and state["main_sha256"] != sha256_file(main):
                add(
                    "state",
                    "fail",
                    "main.html changed since the last apply",
                    "run apply to re-check and repair",
                )
            else:
                add("state", "pass", f"version {install.version}")
        except VslimError as exc:
            add("state", "fail", str(exc), "run apply")
    else:
        add("state", "info", f"no state file yet ({paths.state_file.name})", "run apply")

    failed = any(c["status"] == "fail" for c in checks)
    result["checks"] = checks
    result["ok"] = not failed
    return result, checks, 1 if failed else 0


def status_command(args: argparse.Namespace, doctor: bool = False) -> int:
    result, checks, code = status_checks(args)
    if args.json:
        print(json.dumps(result, indent=2, sort_keys=True))
        return code
    print(f"{TOOL} {TOOL_VERSION} — {'doctor' if doctor else 'status'}")
    if "install" in result:
        print(f"install: {result['install']['resources']} ({result['install']['version']})")
    if "profile" in result:
        print(f"profile: {result['profile']['name']} ({result['profile']['directory']})")
    for check in checks:
        label = {"pass": "OK", "fail": "FAIL", "info": "INFO"}[check["status"]]
        print(f"[{label}] {check['name']}: {check['detail']}")
        if doctor and check["status"] == "fail" and check.get("fix"):
            print(f"       fix: {check['fix']}")
    if code == 0:
        print("result: applied and healthy")
    elif code == 1:
        print("result: repair needed (run apply)")
    else:
        print("result: cannot check (fix the errors above)")
    return code


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="vslim",
        description="Portable Vivaldi slimmer and telemetry switch.",
    )
    parser.add_argument("command", nargs="?", choices=["apply", "revert", "status", "doctor"])
    parser.add_argument("--profile", help="Vivaldi profile name (default: Default)")
    parser.add_argument("--install-dir", help="path to resources/vivaldi")
    parser.add_argument("--profile-dir", help="path to a profile directory")
    parser.add_argument("--state-dir", help="state/backup directory")
    parser.add_argument("--css-dir", help="CSS mod directory")
    parser.add_argument("--vivaldi-version", help="override detected Vivaldi version")
    parser.add_argument("--migrate-legacy", action="store_true", help="rewrite a VPE marker")
    parser.add_argument("--purge", action="store_true", help="remove vslim CSS, legacy rex-mods, and state after revert")
    parser.add_argument("--purge-vpn", action="store_true", help="delete the Proton VPN extension files (irreversible)")
    parser.add_argument("--main-only", action="store_true", help="revert only main.html")
    parser.add_argument("--keep-vpn", action="store_true", help="do not disable the Proton VPN extension")
    parser.add_argument("--keep-debloat", action="store_true", help="skip all Tier 1 debloat prefs")
    parser.add_argument("--keep-mail", action="store_true", help="keep Vivaldi Mail feature enabled")
    parser.add_argument("--keep-calendar", action="store_true", help="keep Vivaldi Calendar feature enabled")
    parser.add_argument("--keep-feeds", action="store_true", help="keep Vivaldi Feeds feature enabled")
    parser.add_argument("--keep-translate", action="store_true", help="keep Vivaldi Translate enabled")
    parser.add_argument("--keep-background", action="store_true", help="keep background mode enabled")
    parser.add_argument("--keep-promotions", action="store_true", help="keep Vivaldi promotions enabled")
    parser.add_argument("--keep-suggestions", action="store_true", help="keep search suggestions enabled")
    parser.add_argument("--keep-prefetch", action="store_true", help="keep prefetch with service worker enabled")
    parser.add_argument("--keep-sw-preload", action="store_true", help="keep service worker auto-preload enabled")
    parser.add_argument("--debloat", action="store_true", help="opt into Tier 2 debloat (PiP and Theme Store until the next Vivaldi launch, extra panels)")
    parser.add_argument("--disable-pip", action="store_true", help="disable the Picture-in-Picture component extension until the next Vivaldi launch (best-effort; Vivaldi re-enables component extensions on launch)")
    parser.add_argument("--disable-theme-store", action="store_true", help="disable the Theme Store component extension until the next Vivaldi launch (best-effort; Vivaldi re-enables component extensions on launch)")
    parser.add_argument("--drop-extra-panels", action="store_true", help="drop ReadingList/Session/Window panels")
    parser.add_argument("--high-efficiency", action="store_true", help="enable Memory Saver Balanced Savings in Local State (Vivaldi 8.3+)")
    parser.add_argument("--high-efficiency-aggressive", action="store_true", help="enable Memory Saver Maximum Savings (implies --high-efficiency; 8.3+)")
    parser.add_argument("--battery-saver", action="store_true", help="enable Energy Saver at 20%% battery or lower in Local State (Vivaldi 8.3+)")
    parser.add_argument("--dry-run", action="store_true", help="check and print the plan without writing")
    parser.add_argument("--json", action="store_true", help="machine-readable status/doctor")
    parser.add_argument("--version", action="store_true", help="print the tool version")
    return parser


def main(argv: list[str] | None = None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    if argv[:1] == ["_write-main"]:
        if len(argv) != 3:
            print("usage: vslim _write-main <main.html> <prepared-file>", file=sys.stderr)
            return 2
        return write_main_helper(Path(argv[1]), Path(argv[2]))

    parser = build_parser()
    args = parser.parse_args(argv)
    if args.version:
        print(f"{TOOL} {TOOL_VERSION}")
        return 0
    if not args.command:
        parser.print_help()
        return 0
    try:
        if args.keep_vpn and args.purge_vpn:
            raise VslimError("--keep-vpn and --purge-vpn cannot be combined")
        if args.command != "apply" and (args.keep_debloat or args.keep_mail or args.keep_calendar or args.keep_feeds or args.keep_translate or args.keep_background or args.keep_promotions or args.keep_suggestions or args.keep_prefetch or args.keep_sw_preload or args.debloat or args.disable_pip or args.disable_theme_store or args.drop_extra_panels or args.high_efficiency or args.high_efficiency_aggressive or args.battery_saver):
            raise VslimError("debloat flags only apply to the apply command")
        if args.dry_run and args.command != "apply":
            raise VslimError("--dry-run is only supported for apply")
        if args.command != "apply" and (args.purge_vpn or args.keep_vpn or args.migrate_legacy):
            raise VslimError("--purge-vpn, --keep-vpn, and --migrate-legacy only apply to the apply command")
        if args.command != "revert" and (args.purge or args.main_only):
            raise VslimError("--purge and --main-only only apply to revert")
        if args.command == "apply":
            return apply_command(args)
        if args.command == "revert":
            return revert_command(args)
        if args.command == "status":
            return status_command(args)
        if args.command == "doctor":
            return status_command(args, doctor=True)
        raise VslimError(f"unknown command: {args.command}")
    except VslimError as exc:
        print(f"{TOOL}: error: {exc}", file=sys.stderr)
        return 2
    except KeyboardInterrupt:
        print(f"{TOOL}: interrupted", file=sys.stderr)
        return 130


if __name__ == "__main__":
    sys.exit(main())
