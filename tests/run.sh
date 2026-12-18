#!/usr/bin/env bash
# vslim fixture tests. Plain bash, no frameworks, never touches a real install.
set -uo pipefail

TESTS_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
BUNDLE_ROOT="$(dirname "$TESTS_DIR")"

TESTTMP="$(mktemp -d "${TMPDIR:-/tmp}/vslim-tests.XXXXXX")"
trap 'rm -rf "$TESTTMP"' EXIT

VPN_ID="jplgfhpmjnbigmhklmmbgecoobifkmpa"
VERSION="8.2.4133.47"

PASS=0
FAIL=0
FAILED_NAMES=()

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

assert_eq() { # assert_eq <expected> <actual> <label>
  if [[ "$1" != "$2" ]]; then
    fail "${3:-assert_eq}: expected [$1] got [$2]"
  fi
}

assert_contains() { # assert_contains <haystack> <needle> <label>
  case "$1" in
    *"$2"*) ;;
    *) fail "${3:-assert_contains}: missing [$2] in output: $1" ;;
  esac
}

assert_file() { [[ -f "$1" ]] || fail "expected file: $1"; }
assert_dir() { [[ -d "$1" ]] || fail "expected directory: $1"; }
assert_no_file() { [[ ! -e "$1" ]] || fail "expected no file: $1"; }

sha() { sha256sum "$1" | awk '{print $1}'; }

new_fixture() {
  local base="$1"
  ROOT="$base"
  INSTALL="$ROOT/opt/vivaldi/resources/vivaldi"
  CONFIG="$ROOT/config"
  PROFILE="$CONFIG/vivaldi/Default"
  STATE="$ROOT/state"
  DATA="$ROOT/data"
  CSS="$DATA/vslim/css"
  rm -rf "$ROOT"
  mkdir -p "$INSTALL" "$PROFILE" "$ROOT/opt/vivaldi"
  printf '%s\n' "$VERSION" > "$INSTALL/version"

  cat > "$INSTALL/main.html" <<'HTML'
<!DOCTYPE html>
<html>
  <head>
    <meta charset="utf-8">
    <title>Vivaldi</title>
  </head>
  <body>
    <div id="portals" />

    <script src="background-common-bundle.js"></script>
    <script src="bundle.js"></script>
  </body>
</html>
HTML

  cat > "$PROFILE/Preferences" <<'JSON'
{
  "extensions": {
    "settings": {
      "jplgfhpmjnbigmhklmmbgecoobifkmpa": {
        "path": "jplgfhpmjnbigmhklmmbgecoobifkmpa/1.3.6"
      }
    }
  },
  "unrelated": {
    "keep": true,
    "nested": [1, 2, 3]
  },
  "vivaldi": {
    "appearance": {
      "css_ui_mods_directory": "/old/css"
    },
    "dashboard": {
      "enabled": true
    },
    "panels": {
      "elements": [
        {"id": "PanelBookmarks"},
        {"id": "PanelReadingList"},
        {"id": "PanelDownloads"},
        {"id": "PanelHistory"},
        {"id": "PanelMail"},
        {"id": "PanelCalendar"},
        {"id": "PanelTasks"},
        {"id": "PanelFeeds"},
        {"id": "PanelContacts"},
        {"id": "PanelNotes"},
        {"id": "WEBPANEL_abc"},
        {"id": "PanelWeb"},
        {"id": "PanelWindow"},
        {"id": "PanelTranslate"},
        {"id": "PanelSession"}
      ]
    },
    "status_bar": {
      "display": "on"
    },
    "toolbars": {
      "panel": [
        "PanelDownloads",
        "PanelHistory",
        "Divider",
        "PanelMail",
        "PanelContacts",
        "PanelCalendar",
        "PanelTasks",
        "PanelFeeds",
        "WEBPANEL_abc",
        "PanelWeb",
        "FlexibleSpacer"
      ]
    }
  }
}
JSON

  cat > "$CONFIG/vivaldi/Local State" <<'JSON'
{
  "browser": {
    "enabled_labs_experiments": ["other-experiment@1"]
  },
  "unrelated": 42,
  "url_keyed_anonymized_data_collection": {
    "enabled": true
  },
  "user_experience_metrics": {
    "reporting_enabled": true
  },
  "vivaldi": {
    "CrashReportingConsentGranted": true,
    "stats": {
      "pings_since_last_month": 3
    },
    "unique_user_id": "test-user"
  }
}
JSON

  mkdir -p "$PROFILE/Extensions/$VPN_ID/1.3.6"
  printf '{}\n' > "$PROFILE/Extensions/$VPN_ID/1.3.6/manifest.json"
}

run_vslim() {
  env \
    XDG_CONFIG_HOME="$CONFIG" \
    XDG_STATE_HOME="$STATE" \
    XDG_DATA_HOME="$DATA" \
    PATH="$TESTS_DIR/stubs:$PATH" \
    VSLIM_TEST_RUNNING="${VSLIM_TEST_RUNNING:-0}" \
    "$BUNDLE_ROOT/vslim.sh" \
    --install-dir "$INSTALL" \
    --profile-dir "$PROFILE" \
    --state-dir "$STATE/vslim" \
    --css-dir "$CSS" \
    "$@"
}

run_vslim_named() { # profile discovery path, no --profile-dir
  env \
    XDG_CONFIG_HOME="$CONFIG" \
    XDG_STATE_HOME="$STATE" \
    XDG_DATA_HOME="$DATA" \
    PATH="$TESTS_DIR/stubs:$PATH" \
    VSLIM_TEST_RUNNING="${VSLIM_TEST_RUNNING:-0}" \
    "$BUNDLE_ROOT/vslim.sh" \
    --install-dir "$INSTALL" \
    --state-dir "$STATE/vslim" \
    --css-dir "$CSS" \
    "$@"
}

json() { # json <file> <python-expression using d>
  python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print($2)" "$1"
}

prefs_value() { json "$PROFILE/Preferences" "$1"; }
local_value() { json "$CONFIG/vivaldi/Local State" "$1"; }

main_scripts() { grep -c '<script' "$INSTALL/main.html" || true; }
main_markers() { grep -c 'VSLIM-MARKER' "$INSTALL/main.html" || true; }

test_apply_patches_and_backs_up() {
  new_fixture "$TESTTMP/$FUNCNAME"
  local out
  out="$(run_vslim apply 2>&1)"

  assert_contains "$out" "apply Vivaldi Slim" "apply output"
  assert_eq "1" "$(main_markers)" "marker count"
  assert_eq "2" "$(main_scripts)" "script count"
  if grep -q 'loader.js' "$INSTALL/main.html"; then
    fail "patched main.html must not load a JS loader"
  fi
  grep -q '^<!-- VSLIM-MARKER -->$' "$INSTALL/main.html" \
    || fail "marker must be a comment-only line"

  assert_eq "$(find "$STATE/vslim/backups" -name 'main.html.*.orig' | wc -l)" "1" "main backup"
  assert_file "$STATE/vslim/state.json"
  assert_file "$CSS/hide-decoration.css"

  assert_eq "['PanelDownloads', 'PanelHistory', 'FlexibleSpacer']" "$(prefs_value 'd["vivaldi"]["toolbars"]["panel"]')" "toolbar"
  assert_eq "overlay" "$(prefs_value 'd["vivaldi"]["status_bar"]["display"]')" "status bar"
  assert_eq "False" "$(prefs_value 'd["vivaldi"]["dashboard"]["enabled"]')" "dashboard"
  assert_eq "$CSS" "$(prefs_value 'd["vivaldi"]["appearance"]["css_ui_mods_directory"]')" "css pref"
  assert_eq "['PanelBookmarks', 'PanelReadingList', 'PanelDownloads', 'PanelHistory', 'PanelWindow', 'PanelSession']" "$(prefs_value '[e["id"] for e in d["vivaldi"]["panels"]["elements"]]')" "panels"
  assert_eq "[1]" "$(prefs_value 'd["extensions"]["settings"]["'"$VPN_ID"'"]["disable_reasons"]')" "vpn disable reasons"
  assert_eq "None" "$(prefs_value 'd["extensions"]["settings"]["'"$VPN_ID"'"].get("state")')" "legacy vpn state absent"
  assert_eq "True" "$(prefs_value 'd["unrelated"]["keep"]')" "unrelated prefs"

  assert_eq "False" "$(local_value 'd["user_experience_metrics"]["reporting_enabled"]')" "UMA"
  assert_eq "False" "$(local_value 'd["url_keyed_anonymized_data_collection"]["enabled"]')" "UKM"
  assert_eq "False" "$(local_value 'd["vivaldi"]["CrashReportingConsentGranted"]')" "crash consent"
  assert_eq "True" "$(local_value '"vivaldi-css-mods@1" in d["browser"]["enabled_labs_experiments"]')" "css experiment"
  assert_eq "True" "$(local_value '"other-experiment@1" in d["browser"]["enabled_labs_experiments"]')" "existing experiment kept"
  assert_eq "3" "$(local_value 'd["vivaldi"]["stats"]["pings_since_last_month"]')" "stats untouched"
  assert_eq "test-user" "$(local_value 'd["vivaldi"]["unique_user_id"]')" "uid untouched"
}

test_apply_is_idempotent() {
  new_fixture "$TESTTMP/$FUNCNAME"
  run_vslim apply >/dev/null 2>&1
  local main_before prefs_before local_before out
  main_before="$(sha "$INSTALL/main.html")"
  prefs_before="$(sha "$PROFILE/Preferences")"
  local_before="$(sha "$CONFIG/vivaldi/Local State")"

  out="$(run_vslim apply 2>&1)"
  assert_contains "$out" "already" "second apply reports already"
  assert_eq "$main_before" "$(sha "$INSTALL/main.html")" "main unchanged"
  assert_eq "$prefs_before" "$(sha "$PROFILE/Preferences")" "prefs unchanged"
  assert_eq "$local_before" "$(sha "$CONFIG/vivaldi/Local State")" "local state unchanged"
  assert_eq "1" "$(main_markers)" "marker count"
}

test_apply_dry_run_writes_nothing() {
  new_fixture "$TESTTMP/$FUNCNAME"
  local main_before prefs_before local_before out
  main_before="$(sha "$INSTALL/main.html")"
  prefs_before="$(sha "$PROFILE/Preferences")"
  local_before="$(sha "$CONFIG/vivaldi/Local State")"

  out="$(run_vslim apply --dry-run 2>&1)"
  assert_contains "$out" "no files were written" "dry-run output"
  assert_eq "$main_before" "$(sha "$INSTALL/main.html")" "main unchanged"
  assert_eq "$prefs_before" "$(sha "$PROFILE/Preferences")" "prefs unchanged"
  assert_eq "$local_before" "$(sha "$CONFIG/vivaldi/Local State")" "local state unchanged"
  assert_no_file "$STATE/vslim/state.json"
  assert_no_file "$CSS/hide-decoration.css"
}

test_apply_refuses_while_running() {
  new_fixture "$TESTTMP/$FUNCNAME"
  local main_before out
  main_before="$(sha "$INSTALL/main.html")"
  if out="$(VSLIM_TEST_RUNNING=1 run_vslim apply 2>&1)"; then
    fail "apply must refuse while Vivaldi is running"
  fi
  assert_contains "$out" "Vivaldi is running" "running refusal"
  assert_eq "$main_before" "$(sha "$INSTALL/main.html")" "main unchanged"
}

test_apply_refuses_foreign_main_html() {
  new_fixture "$TESTTMP/$FUNCNAME"
  printf '<script src="something-else.js"></script>\n' >> "$INSTALL/main.html"
  local main_before out
  main_before="$(sha "$INSTALL/main.html")"
  if out="$(run_vslim apply 2>&1)"; then
    fail "apply must refuse unexpected script tags"
  fi
  assert_contains "$out" "expected exactly 2" "sanity gate"
  assert_eq "$main_before" "$(sha "$INSTALL/main.html")" "main unchanged"
  assert_no_file "$STATE/vslim/state.json"
}

test_apply_refuses_symlink_main() {
  new_fixture "$TESTTMP/$FUNCNAME"
  mv "$INSTALL/main.html" "$INSTALL/main.real.html"
  ln -s main.real.html "$INSTALL/main.html"
  local out
  if out="$(run_vslim apply 2>&1)"; then
    fail "apply must refuse a symlinked main.html"
  fi
  assert_contains "$out" "symlink" "symlink refusal"
}

test_revert_restores_byte_for_byte() {
  new_fixture "$TESTTMP/$FUNCNAME"
  local main_before prefs_before local_before out
  main_before="$(sha "$INSTALL/main.html")"
  prefs_before="$(sha "$PROFILE/Preferences")"
  local_before="$(sha "$CONFIG/vivaldi/Local State")"

  run_vslim apply >/dev/null 2>&1
  out="$(run_vslim revert 2>&1)"
  assert_contains "$out" "revert Vivaldi Slim" "revert output"
  assert_eq "$main_before" "$(sha "$INSTALL/main.html")" "main restored"
  assert_eq "$prefs_before" "$(sha "$PROFILE/Preferences")" "prefs restored"
  assert_eq "$local_before" "$(sha "$CONFIG/vivaldi/Local State")" "local state restored"
  assert_eq "0" "$(main_markers)" "marker removed"
}

test_revert_is_idempotent() {
  new_fixture "$TESTTMP/$FUNCNAME"
  run_vslim apply >/dev/null 2>&1
  run_vslim revert >/dev/null 2>&1
  local out
  out="$(run_vslim revert 2>&1)"
  assert_contains "$out" "already clean" "second revert"
}

test_revert_main_only() {
  new_fixture "$TESTTMP/$FUNCNAME"
  run_vslim apply >/dev/null 2>&1
  local main_before prefs_before
  main_before="$(sha "$INSTALL/main.html")"
  prefs_before="$(sha "$PROFILE/Preferences")"
  run_vslim revert --main-only >/dev/null 2>&1

  assert_eq "0" "$(main_markers)" "marker removed"
  assert_eq "$prefs_before" "$(sha "$PROFILE/Preferences")" "prefs untouched"
  assert_eq "overlay" "$(prefs_value 'd["vivaldi"]["status_bar"]["display"]')" "prefs still applied"
  [[ "$main_before" != "$(sha "$INSTALL/main.html")" ]] || fail "main should change"
}

test_status_clean_then_applied() {
  new_fixture "$TESTTMP/$FUNCNAME"
  local out
  if out="$(run_vslim status 2>&1)"; then
    fail "status must exit 1 on a pristine install"
  fi
  assert_contains "$out" "repair needed" "pristine status"
  assert_contains "$out" "run apply" "pristine fix"

  run_vslim apply >/dev/null 2>&1
  out="$(run_vslim status 2>&1)"
  assert_contains "$out" "applied and healthy" "applied status"
}

test_doctor_prints_fix() {
  new_fixture "$TESTTMP/$FUNCNAME"
  local out
  if out="$(run_vslim doctor 2>&1)"; then
    fail "doctor must exit 1 on a pristine install"
  fi
  assert_contains "$out" "fix:" "doctor fix line"
}

test_status_accepts_status_bar_1() {
  new_fixture "$TESTTMP/$FUNCNAME"
  run_vslim apply >/dev/null 2>&1
  python3 - "$PROFILE/Preferences" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["vivaldi"]["status_bar"]["display"] = 1
json.dump(d, open(p, "w"))
PY
  run_vslim status >/dev/null 2>&1 || fail "status must accept display=1 as hidden"
}

test_legacy_requires_flag() {
  new_fixture "$TESTTMP/$FUNCNAME"
  local pristine="$TESTTMP/$FUNCNAME-pristine.html"
  cp "$INSTALL/main.html" "$pristine"
  python3 - "$INSTALL/main.html" <<'PY'
import sys
p = sys.argv[1]
text = open(p).read()
line = '<!-- VPE-MARKER --><script src="rex-mods/loader.js"></script>\n'
text = text.replace('    <script src="bundle.js"></script>\n',
                    '    <script src="bundle.js"></script>\n' + line)
open(p, "w").write(text)
PY
  local current_before out
  current_before="$(sha "$INSTALL/main.html")"
  if out="$(run_vslim apply 2>&1)"; then
    fail "apply must refuse a legacy marker without --migrate-legacy"
  fi
  assert_contains "$out" "legacy VPE marker" "legacy refusal"
  assert_eq "$current_before" "$(sha "$INSTALL/main.html")" "legacy file unchanged"
}

test_legacy_migration() {
  new_fixture "$TESTTMP/$FUNCNAME"
  local pristine="$TESTTMP/$FUNCNAME-pristine.html"
  cp "$INSTALL/main.html" "$pristine"
  python3 - "$INSTALL/main.html" <<'PY'
import sys
p = sys.argv[1]
text = open(p).read()
line = '<!-- VPE-MARKER --><script src="rex-mods/loader.js"></script>\n'
text = text.replace('    <script src="bundle.js"></script>\n',
                    '    <script src="bundle.js"></script>\n' + line)
open(p, "w").write(text)
PY
  mkdir -p "$STATE/vslim/backups"
  cp "$pristine" "$STATE/vslim/backups/main.html.$VERSION.$(sha "$pristine").orig"

  local out
  out="$(run_vslim apply --migrate-legacy 2>&1)"
  assert_contains "$out" "migrated" "migration output"
  assert_eq "1" "$(main_markers)" "VSLIM marker"
  assert_eq "0" "$(grep -c 'VPE-MARKER' "$INSTALL/main.html" || true)" "legacy marker gone"
  assert_eq "2" "$(main_scripts)" "script count"

  run_vslim revert >/dev/null 2>&1
  assert_eq "$(sha "$pristine")" "$(sha "$INSTALL/main.html")" "legacy revert restores pristine"
}

test_css_sync_and_stale_removal() {
  new_fixture "$TESTTMP/$FUNCNAME"
  mkdir -p "$CSS"
  printf '/* stale */\n' > "$CSS/old.css"
  run_vslim apply >/dev/null 2>&1
  assert_file "$CSS/hide-decoration.css"
  assert_no_file "$CSS/old.css"
  assert_eq "$CSS" "$(prefs_value 'd["vivaldi"]["appearance"]["css_ui_mods_directory"]')" "css pref"
}

test_vpn_disabled() {
  new_fixture "$TESTTMP/$FUNCNAME"
  local out
  out="$(run_vslim apply 2>&1)"
  assert_contains "$out" "disabled=True" "vpn disabled output"
  assert_eq "[1]" "$(prefs_value 'd["extensions"]["settings"]["'"$VPN_ID"'"]["disable_reasons"]')" "vpn disable reasons"
  assert_eq "False" "$(prefs_value 'd["vivaldi"]["policy"]["vpn_enabled"]')" "vpn policy off"
  assert_dir "$PROFILE/Extensions/$VPN_ID"
  run_vslim status >/dev/null 2>&1 || fail "status must pass with the policy off"
}

test_keep_vpn() {
  new_fixture "$TESTTMP/$FUNCNAME"
  local out
  out="$(run_vslim apply --keep-vpn 2>&1)"
  assert_contains "$out" "disabled=False" "keep vpn output"
  assert_eq "None" "$(prefs_value 'd["extensions"]["settings"]["'"$VPN_ID"'"].get("disable_reasons")')" "vpn untouched"
  assert_eq "None" "$(prefs_value 'd["extensions"]["settings"]["'"$VPN_ID"'"].get("state")')" "legacy vpn state untouched"
  assert_eq "None" "$(prefs_value 'd["vivaldi"].get("policy", {}).get("vpn_enabled")')" "vpn policy untouched"
  run_vslim status >/dev/null 2>&1 || fail "status must accept a recorded --keep-vpn choice"

  run_vslim apply >/dev/null 2>&1
  assert_eq "[1]" "$(prefs_value 'd["extensions"]["settings"]["'"$VPN_ID"'"]["disable_reasons"]')" "later apply disables vpn"
  assert_eq "False" "$(prefs_value 'd["vivaldi"]["policy"]["vpn_enabled"]')" "later apply turns policy off"
  run_vslim status >/dev/null 2>&1 || fail "status must pass after vpn is disabled"

  # --keep-vpn after a disabling apply must hand the VPN back, not leave the
  # policy off behind the user's back.
  run_vslim apply --keep-vpn >/dev/null 2>&1
  assert_eq "None" "$(prefs_value 'd["extensions"]["settings"]["'"$VPN_ID"'"].get("disable_reasons")')" "keep vpn clears our disable reason"
  assert_eq "True" "$(prefs_value 'd["vivaldi"]["policy"]["vpn_enabled"]')" "keep vpn restores the policy"
  run_vslim status >/dev/null 2>&1 || fail "status must pass after --keep-vpn restores the vpn"
}

test_status_requires_vpn_disable() {
  new_fixture "$TESTTMP/$FUNCNAME"
  run_vslim apply >/dev/null 2>&1
  python3 - "$PROFILE/Preferences" "$VPN_ID" <<'PY'
import json, sys
p, vid = sys.argv[1], sys.argv[2]
d = json.load(open(p))
# Simulate an old vslim run or Vivaldi rewriting the entry: only the legacy
# "state" key is left, and the policy is back on. It must not count as disabled.
d["extensions"]["settings"][vid].pop("disable_reasons", None)
d["extensions"]["settings"][vid]["state"] = 0
d["vivaldi"].setdefault("policy", {})["vpn_enabled"] = True
json.dump(d, open(p, "w"))
PY
  local out
  if out="$(run_vslim status 2>&1)"; then
    fail "status must fail when the VPN entry only has the legacy state key"
  fi
  assert_contains "$out" "vpn=enabled" "vpn enabled shown"
  run_vslim apply >/dev/null 2>&1
  assert_eq "[1]" "$(prefs_value 'd["extensions"]["settings"]["'"$VPN_ID"'"]["disable_reasons"]')" "apply restores vpn disable reasons"
  assert_eq "None" "$(prefs_value 'd["extensions"]["settings"]["'"$VPN_ID"'"].get("state")')" "apply removes legacy vpn state"
  assert_eq "False" "$(prefs_value 'd["vivaldi"]["policy"]["vpn_enabled"]')" "apply restores the policy switch"
  run_vslim status >/dev/null 2>&1 || fail "status must pass after repair"
}

test_status_accepts_vpn_policy_states() {
  new_fixture "$TESTTMP/$FUNCNAME"
  run_vslim apply >/dev/null 2>&1

  # Vivaldi may replace disable_reasons with DISABLE_BLOCKED_BY_POLICY (65536)
  # or drop the list entirely; the policy switch alone must still count.
  python3 - "$PROFILE/Preferences" "$VPN_ID" <<'PY'
import json, sys
p, vid = sys.argv[1], sys.argv[2]
d = json.load(open(p))
d["extensions"]["settings"][vid].pop("disable_reasons", None)
json.dump(d, open(p, "w"))
PY
  run_vslim status >/dev/null 2>&1 || fail "status must accept policy-off without disable_reasons"

  python3 - "$PROFILE/Preferences" "$VPN_ID" <<'PY'
import json, sys
p, vid = sys.argv[1], sys.argv[2]
d = json.load(open(p))
d["extensions"]["settings"][vid]["disable_reasons"] = [65536]
json.dump(d, open(p, "w"))
PY
  run_vslim status >/dev/null 2>&1 || fail "status must accept DISABLE_BLOCKED_BY_POLICY"

  python3 - "$PROFILE/Preferences" "$VPN_ID" <<'PY'
import json, sys
p, vid = sys.argv[1], sys.argv[2]
d = json.load(open(p))
d["vivaldi"]["policy"].pop("vpn_enabled", None)
json.dump(d, open(p, "w"))
PY
  run_vslim status >/dev/null 2>&1 || fail "status must accept a 65536 disable reason on its own"
}

test_vpn_merges_disable_reasons() {
  new_fixture "$TESTTMP/$FUNCNAME"
  python3 - "$PROFILE/Preferences" "$VPN_ID" <<'PY'
import json, sys
p, vid = sys.argv[1], sys.argv[2]
d = json.load(open(p))
d["extensions"]["settings"][vid]["disable_reasons"] = [4]
json.dump(d, open(p, "w"))
PY
  run_vslim apply >/dev/null 2>&1
  assert_eq "[1, 4]" "$(prefs_value 'd["extensions"]["settings"]["'"$VPN_ID"'"]["disable_reasons"]')" "existing disable reasons kept"
  assert_eq "False" "$(prefs_value 'd["vivaldi"]["policy"]["vpn_enabled"]')" "policy turned off too"
  run_vslim status >/dev/null 2>&1 || fail "status must pass with a merged disable reason"
}

test_purge_vpn() {
  new_fixture "$TESTTMP/$FUNCNAME"
  local out
  out="$(run_vslim apply --purge-vpn 2>&1)"
  assert_contains "$out" "removed=True" "purge output"
  assert_eq "None" "$(prefs_value 'd["extensions"]["settings"].get("'"$VPN_ID"'")')" "vpn settings removed"
  assert_eq "False" "$(prefs_value 'd["vivaldi"]["policy"]["vpn_enabled"]')" "purge turns policy off"
  assert_no_file "$PROFILE/Extensions/$VPN_ID"
  run_vslim status >/dev/null 2>&1 || fail "status must pass after purge"
}

test_profile_selection() {
  new_fixture "$TESTTMP/$FUNCNAME"
  mkdir -p "$CONFIG/vivaldi/Work"
  cp "$PROFILE/Preferences" "$CONFIG/vivaldi/Work/Preferences"
  local default_before
  default_before="$(sha "$PROFILE/Preferences")"

  run_vslim_named apply --profile Work >/dev/null 2>&1
  assert_eq "$default_before" "$(sha "$PROFILE/Preferences")" "Default untouched"
  assert_eq "overlay" "$(json "$CONFIG/vivaldi/Work/Preferences" 'd["vivaldi"]["status_bar"]["display"]')" "Work applied"
}

test_profile_state_isolation() {
  new_fixture "$TESTTMP/$FUNCNAME"
  mkdir -p "$CONFIG/vivaldi/Work"
  cp "$PROFILE/Preferences" "$CONFIG/vivaldi/Work/Preferences"
  local default_before work_before
  default_before="$(sha "$PROFILE/Preferences")"
  work_before="$(sha "$CONFIG/vivaldi/Work/Preferences")"

  run_vslim apply >/dev/null 2>&1
  run_vslim_named apply --profile Work >/dev/null 2>&1
  assert_file "$STATE/vslim/state.json"
  assert_file "$STATE/vslim/state.Work.json"
  assert_eq "Default" "$(json "$STATE/vslim/state.json" 'd["profile"]')" "Default state profile"
  assert_eq "Work" "$(json "$STATE/vslim/state.Work.json" 'd["profile"]')" "Work state profile"

  run_vslim revert >/dev/null 2>&1
  assert_eq "$default_before" "$(sha "$PROFILE/Preferences")" "Default reverted"
  [[ "$(sha "$CONFIG/vivaldi/Work/Preferences")" != "$work_before" ]] || fail "Work must stay applied"
  assert_eq "False" "$(local_value 'd["user_experience_metrics"]["reporting_enabled"]')" "Local State stays applied for Work"

  run_vslim_named revert --profile Work >/dev/null 2>&1
  assert_eq "$work_before" "$(sha "$CONFIG/vivaldi/Work/Preferences")" "Work reverted"
  assert_eq "True" "$(local_value 'd["user_experience_metrics"]["reporting_enabled"]')" "Local State restored after the last profile"
}

test_purge_removes_state_and_legacy_mods() {
  new_fixture "$TESTTMP/$FUNCNAME"
  run_vslim apply >/dev/null 2>&1
  mkdir -p "$INSTALL/rex-mods"
  printf 'legacy\n' > "$INSTALL/rex-mods/loader.js"

  run_vslim revert --purge >/dev/null 2>&1
  assert_no_file "$CSS/hide-decoration.css"
  assert_no_file "$INSTALL/rex-mods"
  assert_no_file "$STATE/vslim"
  assert_eq "0" "$(main_markers)" "marker removed"
}

test_apply_repairs_drift_without_losing_backup() {
  new_fixture "$TESTTMP/$FUNCNAME"
  run_vslim apply >/dev/null 2>&1
  local backup_before
  backup_before="$(json "$STATE/vslim/state.json" 'd["prefs_backup"]')"

  python3 - "$PROFILE/Preferences" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["vivaldi"]["status_bar"]["display"] = "on"
d["vivaldi"]["dashboard"]["enabled"] = True
json.dump(d, open(p, "w"))
PY
  run_vslim apply >/dev/null 2>&1
  assert_eq "overlay" "$(prefs_value 'd["vivaldi"]["status_bar"]["display"]')" "status repaired"
  assert_eq "False" "$(prefs_value 'd["vivaldi"]["dashboard"]["enabled"]')" "dashboard repaired"
  assert_eq "$backup_before" "$(json "$STATE/vslim/state.json" 'd["prefs_backup"]')" "original backup reused"

  run_vslim revert >/dev/null 2>&1
  assert_eq "on" "$(prefs_value 'd["vivaldi"]["status_bar"]["display"]')" "original status restored"
}

test_malformed_prefs_aborts_before_write() {
  new_fixture "$TESTTMP/$FUNCNAME"
  printf '{"vivaldi": []}\n' > "$PROFILE/Preferences"
  local main_before out
  main_before="$(sha "$INSTALL/main.html")"
  if out="$(run_vslim apply 2>&1)"; then
    fail "apply must refuse malformed Preferences"
  fi
  assert_contains "$out" "not a JSON object" "malformed prefs"
  assert_eq "$main_before" "$(sha "$INSTALL/main.html")" "main unchanged"
  assert_no_file "$STATE/vslim/state.json"
}

test_malformed_local_state_tuning_aborts_before_write() {
  new_fixture "$TESTTMP/$FUNCNAME"
  printf '8.3.4191.59\n' > "$INSTALL/version"
  python3 - "$CONFIG/vivaldi/Local State" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["performance_tuning"] = {"high_efficiency_mode": "not-an-object"}
json.dump(d, open(p, "w"))
PY
  local main_before out
  main_before="$(sha "$INSTALL/main.html")"
  if out="$(run_vslim apply --high-efficiency 2>&1)"; then
    fail "apply must refuse malformed Local State performance_tuning"
  fi
  assert_contains "$out" "performance_tuning.high_efficiency_mode" "malformed Local State tuning"
  assert_eq "$main_before" "$(sha "$INSTALL/main.html")" "main unchanged"
  assert_no_file "$STATE/vslim/state.json"
}

test_corrupt_backup_blocks_revert() {
  new_fixture "$TESTTMP/$FUNCNAME"
  run_vslim apply >/dev/null 2>&1
  local backup
  backup="$(find "$STATE/vslim/backups" -name 'main.html.*.orig' | head -1)"
  printf 'corrupt\n' > "$backup"
  local out
  if out="$(run_vslim revert 2>&1)"; then
    fail "revert must refuse a corrupt main.html backup"
  fi
  assert_contains "$out" "no matching pristine backup" "corrupt backup"
}

test_crlf_preserved() {
  new_fixture "$TESTTMP/$FUNCNAME"
  python3 - "$INSTALL/main.html" <<'PY'
import sys
p = sys.argv[1]
data = open(p, "rb").read().replace(b"\n", b"\r\n")
open(p, "wb").write(data)
PY
  local before
  before="$(sha "$INSTALL/main.html")"
  run_vslim apply >/dev/null 2>&1
  python3 - "$INSTALL/main.html" <<'PY'
import sys
data = open(sys.argv[1], "rb").read()
assert b'<!-- VSLIM-MARKER -->\r\n' in data, "marker must use CRLF"
assert data.count(b"<script") == 2, "script count"
PY
  run_vslim revert >/dev/null 2>&1
  assert_eq "$before" "$(sha "$INSTALL/main.html")" "CRLF file restored"
}

test_debloat_defaults() {
  new_fixture "$TESTTMP/$FUNCNAME"
  run_vslim apply >/dev/null 2>&1
  assert_eq "False" "$(prefs_value 'd["vivaldi"]["features"]["mail"]')" "mail disabled"
  assert_eq "False" "$(prefs_value 'd["vivaldi"]["features"]["calendar"]')" "calendar disabled"
  assert_eq "False" "$(prefs_value 'd["vivaldi"]["features"]["feeds"]')" "feeds disabled"
  assert_eq "False" "$(prefs_value 'd["vivaldi"]["translate"]["enabled"]')" "translate disabled"
  assert_eq "False" "$(prefs_value 'd["vivaldi"]["address_bar"]["search"]["suggest_enabled"]')" "address bar suggestions disabled"
  assert_eq "False" "$(prefs_value 'd["search"]["suggest_enabled"]')" "search suggestions disabled"
  assert_eq "False" "$(prefs_value 'd["background_mode"]["enabled"]')" "8.2 background disabled"
  assert_eq "False" "$(prefs_value 'd["browser"]["promotions_enabled"]')" "8.2 promotions disabled"
  assert_eq "False" "$(prefs_value 'd["preloading"]["prefetch_with_service_worker_enabled"]')" "8.2 prefetch disabled"
  assert_eq "False" "$(prefs_value 'd["worker"]["service_worker_auto_preload_enabled"]')" "8.2 service worker preload disabled"
  assert_eq "False" "$(prefs_value '"PanelTranslate" in [e["id"] for e in d["vivaldi"]["panels"]["elements"]]')" "translate panel dropped"
  assert_eq "True" "$(prefs_value '"PanelReadingList" in [e["id"] for e in d["vivaldi"]["panels"]["elements"]]')" "extra panels kept by default"
  local out
  out="$(run_vslim status 2>&1)"
  assert_contains "$out" "[OK] prefs:" "prefs healthy after debloat"
  assert_contains "$out" "[OK] debloat:" "debloat healthy"
}

test_debloat_keep_flags() {
  new_fixture "$TESTTMP/$FUNCNAME"
  run_vslim apply \
    --keep-mail --keep-calendar --keep-feeds --keep-translate \
    --keep-background --keep-promotions --keep-suggestions \
    --keep-prefetch --keep-sw-preload >/dev/null 2>&1
  assert_eq "None" "$(prefs_value 'd["vivaldi"].get("features", {}).get("mail")')" "mail kept"
  assert_eq "None" "$(prefs_value 'd["vivaldi"].get("features", {}).get("calendar")')" "calendar kept"
  assert_eq "None" "$(prefs_value 'd["vivaldi"].get("features", {}).get("feeds")')" "feeds kept"
  assert_eq "None" "$(prefs_value 'd["vivaldi"].get("translate", {}).get("enabled")')" "translate kept"
  assert_eq "None" "$(prefs_value 'd["vivaldi"].get("address_bar", {}).get("search", {}).get("suggest_enabled")')" "address bar suggestions kept"
  assert_eq "None" "$(prefs_value 'd.get("search", {}).get("suggest_enabled")')" "search suggestions kept"
  assert_eq "None" "$(prefs_value 'd.get("background_mode", {}).get("enabled")')" "background kept"
  assert_eq "None" "$(prefs_value 'd.get("browser", {}).get("promotions_enabled")')" "promotions kept"
  assert_eq "None" "$(prefs_value 'd.get("preloading", {}).get("prefetch_with_service_worker_enabled")')" "prefetch kept"
  assert_eq "None" "$(prefs_value 'd.get("worker", {}).get("service_worker_auto_preload_enabled")')" "service worker preload kept"
  assert_eq "True" "$(prefs_value '"PanelTranslate" in [e["id"] for e in d["vivaldi"]["panels"]["elements"]]')" "translate panel kept"
  run_vslim status >/dev/null 2>&1 || fail "status must pass after individual keep flags"

  new_fixture "$TESTTMP/${FUNCNAME}-all"
  run_vslim apply --keep-debloat >/dev/null 2>&1
  assert_eq "None" "$(prefs_value 'd["vivaldi"].get("features", {}).get("mail")')" "keep-debloat keeps mail"
  assert_eq "None" "$(prefs_value 'd["vivaldi"].get("translate", {}).get("enabled")')" "keep-debloat keeps translate"
  assert_eq "None" "$(prefs_value 'd.get("background_mode", {}).get("enabled")')" "keep-debloat keeps background"
  assert_eq "None" "$(prefs_value 'd.get("search", {}).get("suggest_enabled")')" "keep-debloat keeps suggestions"
  assert_eq "True" "$(prefs_value '"PanelReadingList" in [e["id"] for e in d["vivaldi"]["panels"]["elements"]]')" "extra panels kept"
  local out
  out="$(run_vslim status 2>&1)"
  assert_contains "$out" "[OK] debloat:" "keep-debloat status healthy"
}

test_debloat_tier2_bundle() {
  new_fixture "$TESTTMP/$FUNCNAME"
  python3 - "$PROFILE/Preferences" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
s = d["extensions"]["settings"]
s["jffbochibkahlbbmanpmndnhmeliecah"] = {"disable_reasons": [4]}
s["lglfeioladcfajpjdnghbfgohdihdnfl"] = {"state": 1}
json.dump(d, open(p, "w"))
PY
  run_vslim apply --debloat >/dev/null 2>&1
  assert_eq "[1, 4]" "$(prefs_value 'd["extensions"]["settings"]["jffbochibkahlbbmanpmndnhmeliecah"]["disable_reasons"]')" "PiP disabled and existing reasons merged"
  assert_eq "[1]" "$(prefs_value 'd["extensions"]["settings"]["lglfeioladcfajpjdnghbfgohdihdnfl"]["disable_reasons"]')" "Theme Store disabled"
  assert_eq "None" "$(prefs_value 'd["extensions"]["settings"]["lglfeioladcfajpjdnghbfgohdihdnfl"].get("state")')" "Theme Store state removed"
  assert_eq "False" "$(prefs_value 'any(e["id"] in ("PanelTranslate", "PanelReadingList", "PanelSession", "PanelWindow") for e in d["vivaldi"]["panels"]["elements"])')" "translate and extra panels dropped"
  local out
  out="$(run_vslim status 2>&1)"
  assert_contains "$out" "[OK] debloat:" "tier2 status healthy"
}

test_debloat_individual_flags() {
  new_fixture "$TESTTMP/$FUNCNAME"
  python3 - "$PROFILE/Preferences" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
s = d["extensions"]["settings"]
s["jffbochibkahlbbmanpmndnhmeliecah"] = {"disable_reasons": []}
s["lglfeioladcfajpjdnghbfgohdihdnfl"] = {"disable_reasons": []}
json.dump(d, open(p, "w"))
PY
  run_vslim apply --keep-debloat --disable-pip --disable-theme-store --drop-extra-panels >/dev/null 2>&1
  assert_eq "[1]" "$(prefs_value 'd["extensions"]["settings"]["jffbochibkahlbbmanpmndnhmeliecah"]["disable_reasons"]')" "PiP disabled individually"
  assert_eq "[1]" "$(prefs_value 'd["extensions"]["settings"]["lglfeioladcfajpjdnghbfgohdihdnfl"]["disable_reasons"]')" "Theme Store disabled individually"
  assert_eq "None" "$(prefs_value 'd["vivaldi"].get("features", {}).get("mail")')" "keep-debloat skips tier 1"
  assert_eq "True" "$(prefs_value '"PanelTranslate" in [e["id"] for e in d["vivaldi"]["panels"]["elements"]]')" "translate panel kept without tier 1"
  assert_eq "False" "$(prefs_value 'any(e["id"] in ("PanelReadingList", "PanelSession", "PanelWindow") for e in d["vivaldi"]["panels"]["elements"])')" "extra panels dropped individually"
  run_vslim status >/dev/null 2>&1 || fail "status must pass after individual tier 2 flags"
}

test_debloat_component_best_effort() {
  new_fixture "$TESTTMP/$FUNCNAME"
  python3 - "$PROFILE/Preferences" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
s = d["extensions"]["settings"]
s["jffbochibkahlbbmanpmndnhmeliecah"] = {"disable_reasons": []}
s["lglfeioladcfajpjdnghbfgohdihdnfl"] = {"path": "lglfeioladcfajpjdnghbfgohdihdnfl/1.0"}
json.dump(d, open(p, "w"))
PY
  run_vslim apply --debloat >/dev/null 2>&1
  local out
  out="$(run_vslim status 2>&1)"
  assert_contains "$out" "[OK] debloat:" "tier2 status healthy after apply"
  assert_contains "$out" "pip=disabled" "PiP disabled after apply"
  assert_contains "$out" "themestore=disabled" "Theme Store disabled after apply"

  # Simulate Vivaldi clearing user-disable reasons for component extensions
  # on the next launch (ClearInapplicableDisableReasonsForComponentExtension).
  python3 - "$PROFILE/Preferences" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
s = d["extensions"]["settings"]
s["jffbochibkahlbbmanpmndnhmeliecah"]["disable_reasons"] = []
s["lglfeioladcfajpjdnghbfgohdihdnfl"]["disable_reasons"] = []
json.dump(d, open(p, "w"))
PY
  out="$(run_vslim status 2>&1)" || fail "status must pass when Vivaldi re-enables component extensions"
  assert_contains "$out" "[OK] debloat:" "re-enabled components are best-effort"
  assert_contains "$out" "pip=best-effort (component; Vivaldi re-enables on launch)" "PiP reported best-effort"
  assert_contains "$out" "themestore=best-effort (component; Vivaldi re-enables on launch)" "Theme Store reported best-effort"
  run_vslim status --json > "$TESTTMP/$FUNCNAME.json" || fail "status --json must pass with best-effort components"
  assert_eq "True" "$(json "$TESTTMP/$FUNCNAME.json" 'd["ok"]')" "status --json ok with best-effort components"
  assert_eq "False" "$(json "$TESTTMP/$FUNCNAME.json" 'd["prefs"]["debloat"]["pip_disabled"]')" "JSON keeps accurate PiP state"
  assert_eq "False" "$(json "$TESTTMP/$FUNCNAME.json" 'd["prefs"]["debloat"]["theme_store_disabled"]')" "JSON keeps accurate Theme Store state"

  # Real drift in another debloat pref still fails.
  python3 - "$PROFILE/Preferences" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["vivaldi"]["features"]["mail"] = True
json.dump(d, open(p, "w"))
PY
  if out="$(run_vslim status 2>&1)"; then
    fail "status must still fail on real debloat drift with re-enabled components"
  fi
  assert_contains "$out" "mail=True" "real drift still shown"
}

test_debloat_component_pip_reporting() {
  new_fixture "$TESTTMP/$FUNCNAME"
  python3 - "$PROFILE/Preferences" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
s = d["extensions"]["settings"]
s["jffbochibkahlbbmanpmndnhmeliecah"] = {"disable_reasons": []}
s["lglfeioladcfajpjdnghbfgohdihdnfl"] = {"disable_reasons": []}
json.dump(d, open(p, "w"))
PY
  run_vslim apply --keep-debloat --disable-theme-store >/dev/null 2>&1
  local out
  out="$(run_vslim status 2>&1)"
  assert_contains "$out" "[OK] debloat:" "theme-store-only status healthy"
  assert_contains "$out" "pip=present" "unrequested PiP reported present"
  assert_contains "$out" "themestore=disabled" "Theme Store disabled after apply"

  python3 - "$PROFILE/Preferences" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
s = d["extensions"]["settings"]
s["jffbochibkahlbbmanpmndnhmeliecah"]["disable_reasons"] = []
s["lglfeioladcfajpjdnghbfgohdihdnfl"]["disable_reasons"] = []
json.dump(d, open(p, "w"))
PY
  out="$(run_vslim status 2>&1)" || fail "status must pass after Theme Store re-enable"
  assert_contains "$out" "pip=present" "PiP stays accurate, not best-effort"
  assert_contains "$out" "themestore=best-effort (component; Vivaldi re-enables on launch)" "Theme Store reported best-effort"

  run_vslim apply --keep-debloat --disable-pip >/dev/null 2>&1
  python3 - "$PROFILE/Preferences" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
s = d["extensions"]["settings"]
s["jffbochibkahlbbmanpmndnhmeliecah"]["disable_reasons"] = []
json.dump(d, open(p, "w"))
PY
  out="$(run_vslim status 2>&1)" || fail "status must pass after PiP re-enable"
  assert_contains "$out" "[OK] debloat:" "PiP best-effort healthy"
  assert_contains "$out" "pip=best-effort (component; Vivaldi re-enables on launch)" "PiP reported best-effort"
  assert_contains "$out" "themestore=present" "unrequested Theme Store reported present"
}

test_debloat_version_aware_83() {
  new_fixture "$TESTTMP/$FUNCNAME"
  printf '8.3.4191.59\n' > "$INSTALL/version"
  run_vslim apply >/dev/null 2>&1
  assert_eq "False" "$(prefs_value 'd["vivaldi"]["features"]["mail"]')" "8.3 mail disabled"
  assert_eq "False" "$(prefs_value 'd["vivaldi"]["translate"]["enabled"]')" "8.3 translate disabled"
  assert_eq "False" "$(prefs_value 'd["search"]["suggest_enabled"]')" "8.3 suggestions disabled"
  assert_eq "None" "$(prefs_value 'd.get("background_mode")')" "8.3 skips legacy background"
  assert_eq "None" "$(prefs_value 'd.get("browser", {}).get("promotions_enabled")')" "8.3 skips legacy promotions"
  assert_eq "None" "$(prefs_value 'd.get("preloading")')" "8.3 skips legacy prefetch"
  assert_eq "None" "$(prefs_value 'd.get("worker")')" "8.3 skips legacy worker"
  local out
  out="$(run_vslim status 2>&1)"
  assert_contains "$out" "[OK] debloat:" "8.3 status healthy"
  assert_contains "$out" "bg=n/a" "8.3 legacy prefs shown as n/a"

  run_vslim apply --high-efficiency-aggressive --battery-saver >/dev/null 2>&1
  assert_eq "None" "$(prefs_value 'd.get("performance_tuning")')" "8.3 tuning not written to Preferences"
  assert_eq "2" "$(local_value 'd["performance_tuning"]["high_efficiency_mode"]["state"]')" "high efficiency state"
  assert_eq "2" "$(local_value 'd["performance_tuning"]["high_efficiency_mode"]["aggressiveness"]')" "high efficiency aggressive"
  assert_eq "1" "$(local_value 'd["performance_tuning"]["battery_saver_mode"]["state"]')" "battery saver state"
  out="$(run_vslim status 2>&1)"
  assert_contains "$out" "higheff=2/2" "status reports high efficiency"
  assert_contains "$out" "batterysaver=1" "status reports battery saver"
}

test_debloat_perf_requires_83() {
  new_fixture "$TESTTMP/$FUNCNAME"
  local out
  out="$(run_vslim apply --high-efficiency --battery-saver 2>&1)"
  assert_contains "$out" "warning: --high-efficiency is only supported on Vivaldi 8.3+" "8.2 perf warning"
  assert_contains "$out" "warning: --battery-saver is only supported on Vivaldi 8.3+" "8.2 battery saver warning"
  assert_eq "None" "$(prefs_value 'd.get("performance_tuning")')" "8.2 ignores perf prefs"
  assert_eq "None" "$(local_value 'd.get("performance_tuning")')" "8.2 ignores Local State perf flags"
  assert_eq "False" "$(prefs_value 'd["background_mode"]["enabled"]')" "8.2 legacy prefs still applied"
  run_vslim status >/dev/null 2>&1 || fail "status must pass after ignored perf flags"
}

test_debloat_perf_status_reads_local_state_83() {
  new_fixture "$TESTTMP/$FUNCNAME"
  printf '8.3.4191.59\n' > "$INSTALL/version"
  run_vslim apply --high-efficiency --battery-saver >/dev/null 2>&1
  assert_eq "2" "$(local_value 'd["performance_tuning"]["high_efficiency_mode"]["state"]')" "balanced state"
  assert_eq "1" "$(local_value 'd["performance_tuning"]["high_efficiency_mode"]["aggressiveness"]')" "balanced aggressiveness"
  assert_eq "1" "$(local_value 'd["performance_tuning"]["battery_saver_mode"]["state"]')" "battery saver state"
  local out
  out="$(run_vslim status 2>&1)"
  assert_contains "$out" "[OK] debloat:" "status passes with Local State tuning"
  assert_contains "$out" "higheff=2/1" "status reports balanced high efficiency"

  # Simulate a stale 1.0.5 Preferences copy while Local State has no tuning.
  python3 - "$PROFILE/Preferences" "$CONFIG/vivaldi/Local State" <<'PY'
import json, sys
prefs_path, local_path = sys.argv[1], sys.argv[2]
prefs = json.load(open(prefs_path))
prefs["performance_tuning"] = {
    "high_efficiency_mode": {"state": 1, "aggressiveness": 1},
    "battery_saver_mode": {"state": 1},
}
json.dump(prefs, open(prefs_path, "w"))
local = json.load(open(local_path))
local.pop("performance_tuning", None)
json.dump(local, open(local_path, "w"))
PY
  if out="$(run_vslim status 2>&1)"; then
    fail "status must fail when tuning only exists in Preferences"
  fi
  assert_contains "$out" "higheff=None/None" "missing Local State tuning shown"
  assert_contains "$out" "batterysaver=None" "missing Local State battery saver shown"

  run_vslim apply --high-efficiency --battery-saver >/dev/null 2>&1
  assert_eq "2" "$(local_value 'd["performance_tuning"]["high_efficiency_mode"]["state"]')" "repaired Local State state"
  assert_eq "1" "$(local_value 'd["performance_tuning"]["high_efficiency_mode"]["aggressiveness"]')" "repaired Local State aggressiveness"
  assert_eq "1" "$(local_value 'd["performance_tuning"]["battery_saver_mode"]["state"]')" "repaired Local State battery saver"
  assert_eq "1" "$(prefs_value 'd["performance_tuning"]["high_efficiency_mode"]["state"]')" "stale Preferences copy untouched"
  assert_eq "1" "$(prefs_value 'd["performance_tuning"]["high_efficiency_mode"]["aggressiveness"]')" "stale Preferences aggressiveness untouched"
  run_vslim status >/dev/null 2>&1 || fail "status must pass after Local State tuning repair"
}

test_debloat_perf_leaves_pip_untouched_83() {
  new_fixture "$TESTTMP/$FUNCNAME"
  printf '8.3.4191.59\n' > "$INSTALL/version"
  python3 - "$PROFILE/Preferences" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["extensions"]["settings"]["jffbochibkahlbbmanpmndnhmeliecah"] = {"disable_reasons": [4]}
json.dump(d, open(p, "w"))
PY
  run_vslim apply --high-efficiency-aggressive --battery-saver >/dev/null 2>&1
  assert_eq "[4]" "$(prefs_value 'd["extensions"]["settings"]["jffbochibkahlbbmanpmndnhmeliecah"]["disable_reasons"]')" "PiP disable_reasons untouched by perf flags"
  assert_eq "None" "$(prefs_value 'd["extensions"]["settings"]["jffbochibkahlbbmanpmndnhmeliecah"].get("state")')" "PiP state untouched"
  assert_eq "None" "$(prefs_value 'd["extensions"]["settings"].get("lglfeioladcfajpjdnghbfgohdihdnfl")')" "Theme Store not touched by perf flags"
  local out
  out="$(run_vslim status 2>&1)"
  assert_contains "$out" "pip=present" "PiP reported present"
  assert_contains "$out" "[OK] debloat:" "status passes with untouched PiP"
}

test_debloat_perf_revert_restores_local_state_83() {
  new_fixture "$TESTTMP/$FUNCNAME"
  printf '8.3.4191.59\n' > "$INSTALL/version"
  python3 - "$CONFIG/vivaldi/Local State" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["performance_tuning"] = {
    "high_efficiency_mode": {
        "state": 0,
        "aggressiveness": 0,
        "time_before_discard_in_minutes": 5,
    },
    "battery_saver_mode": {"state": 3},
}
json.dump(d, open(p, "w"))
PY
  local local_before
  local_before="$(sha "$CONFIG/vivaldi/Local State")"
  run_vslim apply --high-efficiency-aggressive --battery-saver >/dev/null 2>&1
  assert_eq "2" "$(local_value 'd["performance_tuning"]["high_efficiency_mode"]["state"]')" "applied state"
  assert_eq "2" "$(local_value 'd["performance_tuning"]["high_efficiency_mode"]["aggressiveness"]')" "applied aggressiveness"
  assert_eq "5" "$(local_value 'd["performance_tuning"]["high_efficiency_mode"]["time_before_discard_in_minutes"]')" "unmanaged tuning field preserved"
  assert_eq "1" "$(local_value 'd["performance_tuning"]["battery_saver_mode"]["state"]')" "applied battery saver"
  local backup
  backup="$(json "$STATE/vslim/shared.json" 'd["local_state_backup"]')"
  assert_eq "0" "$(json "$backup" 'd["performance_tuning"]["high_efficiency_mode"]["state"]')" "shared backup holds original tuning"
  run_vslim revert >/dev/null 2>&1
  assert_eq "$local_before" "$(sha "$CONFIG/vivaldi/Local State")" "Local State restored after tuning apply"
}

test_debloat_drift_repair_and_old_state() {
  new_fixture "$TESTTMP/$FUNCNAME"
  run_vslim apply >/dev/null 2>&1
  python3 - "$PROFILE/Preferences" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["vivaldi"]["features"]["mail"] = True
json.dump(d, open(p, "w"))
PY
  local out
  if out="$(run_vslim status 2>&1)"; then
    fail "status must fail when a debloat pref drifts"
  fi
  assert_contains "$out" "mail=True" "drift shown in debloat detail"
  run_vslim apply >/dev/null 2>&1
  assert_eq "False" "$(prefs_value 'd["vivaldi"]["features"]["mail"]')" "apply repairs debloat drift"

  python3 - "$STATE/vslim/state.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d.pop("debloat_options", None)
json.dump(d, open(p, "w"))
PY
  run_vslim status >/dev/null 2>&1 || fail "status must accept a 1.0.4 state without debloat_options"
}

run_test() {
  local name="$1" out rc
  if out="$( set -e; "$name" 2>&1 )"; then
    PASS=$((PASS + 1))
    printf 'ok   %s\n' "$name"
  else
    rc=$?
    FAIL=$((FAIL + 1))
    FAILED_NAMES+=("$name")
    printf 'FAIL %s\n' "$name"
    printf '%s\n' "$out" | sed 's/^/     /'
  fi
}

main() {
  chmod +x "$BUNDLE_ROOT/vslim.sh" "$TESTS_DIR/stubs/pgrep" 2>/dev/null || true
  local test
  for test in $(declare -F | awk '{print $3}' | grep '^test_' | sort); do
    run_test "$test"
  done
  printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
  if (( FAIL > 0 )); then
    printf 'failed: %s\n' "${FAILED_NAMES[*]}"
    return 1
  fi
  return 0
}

main "$@"
