# vslim - portable Vivaldi slimmer (Windows PowerShell 5.1).
#
# Commands: apply, revert, status, doctor. Run through .\vslim.cmd so that
# POSIX-style flags (--profile, --dry-run, ...) are translated.
#
# The tool never launches Vivaldi. It refuses to write while Vivaldi is
# running. An install under Program Files needs an elevated prompt; this
# script never self-elevates.

[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$Command,

    [Alias("Profile")]
    [string]$ProfileName = "Default",

    [string]$InstallDir,
    [string]$ProfileDir,
    [string]$StateDir,
    [string]$CssDir,
    [string]$VivaldiVersion,

    [switch]$MigrateLegacy,
    [switch]$Purge,
    [switch]$PurgeVpn,
    [switch]$MainOnly,
    [switch]$KeepVpn,
    [switch]$KeepDebloat,
    [switch]$KeepMail,
    [switch]$KeepCalendar,
    [switch]$KeepFeeds,
    [switch]$KeepTranslate,
    [switch]$KeepBackground,
    [switch]$KeepPromotions,
    [switch]$KeepSuggestions,
    [switch]$KeepPrefetch,
    [switch]$KeepSwPreload,
    [switch]$Debloat,
    [switch]$DisablePip,
    [switch]$DisableThemeStore,
    [switch]$DropExtraPanels,
    [switch]$HighEfficiency,
    [switch]$HighEfficiencyAggressive,
    [switch]$BatterySaver,
    [switch]$DryRun,
    [switch]$Json,
    [switch]$SelfTest,
    [switch]$AssumeClosed,

    [Alias("Version")]
    [switch]$ShowVersion,

    [switch]$Help
)

$ErrorActionPreference = "Stop"

$script:Tool = "vslim"
$script:ToolVersion = "1.0.6"
$script:Schema = 1
$script:Marker = "VSLIM-MARKER"
$script:MarkerLine = "<!-- VSLIM-MARKER -->"
$script:LegacyMarker = "VPE-MARKER"
$script:LegacyMarkerLine = '<!-- VPE-MARKER --><script src="rex-mods/loader.js"></script>'
$script:BundleTag = '<script src="bundle.js"></script>'
$script:BackgroundTag = '<script src="background-common-bundle.js"></script>'
$script:VpnId = "jplgfhpmjnbigmhklmmbgecoobifkmpa"
# Two keys have to agree or Vivaldi turns the VPN back on by itself:
#   * vivaldi.policy.vpn_enabled is Vivaldi's own kill switch (when false the
#     whole feature is blocked, VPNButton is dropped from the toolbar and the
#     intro popup that re-enables the extension never mounts).
#   * disable_reasons: DISABLE_USER_ACTION (1) is what
#     chrome.management.setEnabled(id, false) writes; DISABLE_BLOCKED_BY_POLICY
#     (1 << 16) is what Vivaldi writes when the kill switch is off.
$script:VpnDisableUserAction = 1
$script:VpnDisablePolicy = 65536
$script:VpnPolicyKey = "vpn_enabled"
$script:PipExtensionId = "jffbochibkahlbbmanpmndnhmeliecah"
$script:ThemeStoreExtensionId = "lglfeioladcfajpjdnghbfgohdihdnfl"
$script:PanelToolbarKeep = @("PanelDownloads", "PanelHistory", "FlexibleSpacer")
$script:PanelElementsKeep = @(
    "PanelBookmarks",
    "PanelReadingList",
    "PanelDownloads",
    "PanelHistory",
    "PanelWindow",
    "PanelTranslate",
    "PanelSession"
)
$script:KnownRemovePanels = @(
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
    "PanelWindow"
)
$script:ExtraPanels = @("PanelReadingList", "PanelSession", "PanelWindow")

$script:StatusBarHidden = "overlay"
$script:CssExperiment = "vivaldi-css-mods@1"
# Vivaldi 8.3 performance_tuning.* lives in Local State (prefs_definitions
# "chromium_local" group), not Preferences. Values from the bundled bundle.js:
#   Memory Saver: Never=state 0; Minimum=state 2/aggressiveness 0;
#                 Balanced=state 2/aggressiveness 1; Maximum=state 2/aggressiveness 2.
#   Energy Saver: Never=0; 20% battery=1; on battery=2; Always Save Energy=3.
$script:MemorySaverStateOn = 2
$script:MemorySaverMinimum = 0
$script:MemorySaverBalanced = 1
$script:MemorySaverMaximum = 2
$script:BatterySaverState = 1

function Fail([string]$Message) {
    throw [System.Exception]::new($Message)
}

function Get-FullPath([string]$Path) {
    return [System.IO.Path]::GetFullPath($Path)
}

function Get-Sha256([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-SafeLabel([string]$Name) {
    $safe = $Name -replace '[^A-Za-z0-9_.-]+', '_'
    if (-not $safe) { $safe = "Default" }
    return $safe
}

function Test-Writable([string]$Path) {
    try {
        $stream = [System.IO.File]::Open(
            $Path,
            [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::ReadWrite,
            [System.IO.FileShare]::Read
        )
        $stream.Close()
        return $true
    } catch {
        return $false
    }
}

function Read-Text([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        Fail "file not found: $Path"
    }
    $item = Get-Item -LiteralPath $Path -Force
    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq [System.IO.FileAttributes]::ReparsePoint) {
        Fail "refusing to write through a symlink/reparse point: $Path"
    }
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function Write-BytesAtomic([string]$Path, [byte[]]$Bytes) {
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    $leaf = Split-Path -Leaf $Path
    $tmp = Join-Path $dir ("." + $leaf + "." + [guid]::NewGuid().ToString("N") + ".tmp")
    [System.IO.File]::WriteAllBytes($tmp, $Bytes)
    try {
        if (Test-Path -LiteralPath $Path) {
            try {
                [System.IO.File]::Replace($tmp, $Path, $null)
            } catch {
                Copy-Item -LiteralPath $tmp -Destination $Path -Force
                Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
            }
        } else {
            Move-Item -LiteralPath $tmp -Destination $Path
        }
    } catch {
        if (Test-Path -LiteralPath $tmp) {
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        }
        throw
    }
}

function Write-TextAtomic([string]$Path, [string]$Text) {
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    Write-BytesAtomic $Path $utf8.GetBytes($Text)
}

function Read-Json([string]$Path) {
    $text = Read-Text $Path
    try {
        $obj = $text | ConvertFrom-Json
    } catch {
        Fail "cannot read JSON ${Path}: $($_.Exception.Message)"
    }
    if ($null -eq $obj -or $obj -isnot [pscustomobject]) {
        Fail "JSON root is not an object: $Path"
    }
    return $obj
}

function Write-Json([string]$Path, $Object) {
    $text = ($Object | ConvertTo-Json -Depth 100) + "`r`n"
    Write-TextAtomic $Path $text
}

function Get-Value($Parent, [string]$Name, $Default = $null) {
    if ($null -eq $Parent) { return $Default }
    $prop = $Parent.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $Default }
    # PowerShell unrolls arrays returned from a function; the comma keeps a
    # one-element JSON array an array instead of turning it into a scalar.
    if ($prop.Value -is [System.Array]) { return ,$prop.Value }
    return $prop.Value
}

function Set-Value($Parent, [string]$Name, $Value) {
    $Parent | Add-Member -NotePropertyName $Name -NotePropertyValue $Value -Force
}

function Get-ObjectOrEmpty($Parent, [string]$Name) {
    if ($null -eq $Parent) { return $null }
    $prop = $Parent.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $null }
    if ($prop.Value -is [pscustomobject]) { return $prop.Value }
    return $null
}

function Ensure-Object($Parent, [string]$Name) {
    $prop = $Parent.PSObject.Properties[$Name]
    if ($null -eq $prop -or $null -eq $prop.Value) {
        $child = New-Object psobject
        $Parent | Add-Member -NotePropertyName $Name -NotePropertyValue $child -Force
        return $child
    }
    if ($prop.Value -isnot [pscustomobject]) {
        Fail "'$Name' is not a JSON object"
    }
    return $prop.Value
}

function Test-ArrayEqual($A, $B) {
    $aa = @($A)
    $bb = @($B)
    if ($aa.Count -ne $bb.Count) { return $false }
    for ($i = 0; $i -lt $aa.Count; $i++) {
        if ([string]$aa[$i] -ne [string]$bb[$i]) { return $false }
    }
    return $true
}

function Get-VpnReasons($Entry) {
    $reasons = @()
    if ($null -eq $Entry) { return @() }
    $raw = Get-Value $Entry "disable_reasons"
    if ($null -eq $raw) { return @() }
    foreach ($reason in @($raw)) {
        if ($reason -is [int] -or $reason -is [long]) {
            $reasons += [int]$reason
        }
    }
    return $reasons
}

function Test-VpnDisabled($Entry) {
    foreach ($reason in @(Get-VpnReasons $Entry)) {
        if ($reason -eq $script:VpnDisableUserAction -or $reason -eq $script:VpnDisablePolicy) {
            return $true
        }
    }
    return $false
}

function Test-VpnPolicyDisabled($Prefs) {
    $policy = Get-ObjectOrEmpty (Get-ObjectOrEmpty $Prefs "vivaldi") "policy"
    return ((Get-Value $policy $script:VpnPolicyKey) -eq $false)
}

function Test-VpnDisabledByPrefs($Prefs) {
    if (Test-VpnPolicyDisabled $Prefs) { return $true }
    $settings = Get-ObjectOrEmpty (Get-ObjectOrEmpty $Prefs "extensions") "settings"
    return (Test-VpnDisabled (Get-ObjectOrEmpty $settings $script:VpnId))
}

function Set-VpnPolicy($Prefs, [bool]$Enabled) {
    # $Enabled is the literal value of vivaldi.policy.vpn_enabled: false turns
    # the feature off, true turns it back on.
    $v = Ensure-Object $Prefs "vivaldi"
    $policy = Ensure-Object $v "policy"
    Set-Value $policy $script:VpnPolicyKey $Enabled
}

function Clear-VpnDisabled($Entry) {
    $kept = @(
        Get-VpnReasons $Entry |
            Where-Object { $_ -ne $script:VpnDisableUserAction -and $_ -ne $script:VpnDisablePolicy }
    )
    if ($kept.Count -gt 0) {
        Set-Value $Entry "disable_reasons" ([int[]]$kept)
    } else {
        $Entry.PSObject.Properties.Remove("disable_reasons")
    }
    $Entry.PSObject.Properties.Remove("state")
}

function Set-VpnDisabled($Entry) {
    $reasons = @(Get-VpnReasons $Entry)
    if ($reasons -notcontains $script:VpnDisableUserAction) {
        $reasons += $script:VpnDisableUserAction
    }
    $reasons = @($reasons | Sort-Object -Unique)
    Set-Value $Entry "disable_reasons" ([int[]]$reasons)
    $Entry.PSObject.Properties.Remove("state")
}

function Get-MarkerCount([string]$Text, [string]$Marker) {
    return ([regex]::Matches($Text, [regex]::Escape($Marker))).Count
}

function Get-ScriptCount([string]$Text) {
    return ([regex]::Matches(
        $Text,
        '<script\b',
        [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    )).Count
}

function Compare-Version([string]$A, [string]$B) {
    try {
        return ([version]$A).CompareTo([version]$B)
    } catch {
        return [string]::CompareOrdinal($A, $B)
    }
}

function Test-LegacyDebloatSupported([string]$Version) {
    $match = [regex]::Match($Version, '^(\d+)\.(\d+)')
    if (-not $match.Success) { return $false }
    $major = [int]$match.Groups[1].Value
    $minor = [int]$match.Groups[2].Value
    return ($major -lt 8 -or ($major -eq 8 -and $minor -le 2))
}

function Test-PerfDebloatSupported([string]$Version) {
    $match = [regex]::Match($Version, '^(\d+)\.(\d+)')
    if (-not $match.Success) { return $true }
    $major = [int]$match.Groups[1].Value
    $minor = [int]$match.Groups[2].Value
    return ($major -gt 8 -or ($major -eq 8 -and $minor -ge 3))
}

function Get-InstallVersion([string]$Path, [string]$Override) {
    if ($Override) { return $Override }
    $versionFile = Join-Path $Path "version"
    if (Test-Path -LiteralPath $versionFile -PathType Leaf) {
        $match = [regex]::Match(
            [System.IO.File]::ReadAllText($versionFile),
            '\d+\.\d+\.\d+\.\d+'
        )
        if ($match.Success) { return $match.Value }
    }
    $versionDir = Split-Path (Split-Path $Path -Parent) -Parent
    $leaf = Split-Path $versionDir -Leaf
    if ($leaf -match '^\d+\.\d+\.\d+\.\d+$') { return $leaf }
    $exe = Join-Path $versionDir "vivaldi.exe"
    if (Test-Path -LiteralPath $exe -PathType Leaf) {
        $match = [regex]::Match(
            (Get-Item -LiteralPath $exe).VersionInfo.ProductVersion,
            '\d+\.\d+\.\d+\.\d+'
        )
        if ($match.Success) { return $match.Value }
    }
    return "unknown"
}

function Resolve-InstallDir([string]$Path) {
    if (-not $Path) { return $null }
    try { $full = Get-FullPath $Path } catch { return $null }
    if (Test-Path -LiteralPath (Join-Path $full "main.html") -PathType Leaf) {
        return $full
    }
    $nested = Join-Path $full "resources\vivaldi"
    if (Test-Path -LiteralPath (Join-Path $nested "main.html") -PathType Leaf) {
        return $nested
    }
    $application = Join-Path $full "Application"
    if (Test-Path -LiteralPath $application -PathType Container) {
        $latest = Get-ChildItem -LiteralPath $application -Directory -ErrorAction SilentlyContinue |
            Sort-Object @{ Expression = { try { [version]$_.Name } catch { [version]"0.0.0.0" } } } -Descending |
            Select-Object -First 1
        if ($null -ne $latest) {
            $nested = Join-Path $latest.FullName "resources\vivaldi"
            if (Test-Path -LiteralPath (Join-Path $nested "main.html") -PathType Leaf) {
                return $nested
            }
        }
    }
    return $null
}

function Find-Install([string]$Override, [string]$VersionOverride) {
    $candidates = New-Object System.Collections.ArrayList
    if ($Override) {
        [void]$candidates.Add($Override)
    } else {
        $applications = New-Object System.Collections.ArrayList
        foreach ($base in @($env:LOCALAPPDATA, $env:ProgramFiles, ${env:ProgramFiles(x86)})) {
            if ($base) {
                [void]$applications.Add((Join-Path $base "Vivaldi\Application"))
            }
        }
        [void]$applications.Add((Join-Path $PSScriptRoot "Vivaldi\Application"))
        foreach ($application in $applications) {
            if (-not (Test-Path -LiteralPath $application -PathType Container)) { continue }
            foreach ($versionDir in @(Get-ChildItem -LiteralPath $application -Directory -ErrorAction SilentlyContinue)) {
                [void]$candidates.Add((Join-Path $versionDir.FullName "resources\vivaldi"))
            }
        }
    }

    $found = New-Object System.Collections.ArrayList
    foreach ($candidate in $candidates) {
        $resolved = Resolve-InstallDir $candidate
        if ($resolved) { [void]$found.Add($resolved) }
    }
    if ($found.Count -eq 0) {
        Fail "Vivaldi install not found. Pass -InstallDir pointing at the resources\vivaldi folder, or install Vivaldi in a standard location."
    }

    $best = $null
    $bestVersion = $null
    foreach ($candidate in $found) {
        $version = Get-InstallVersion $candidate $VersionOverride
        if ($null -eq $best -or (Compare-Version $version $bestVersion) -gt 0) {
            $best = $candidate
            $bestVersion = $version
        }
    }
    $root = Split-Path (Split-Path (Split-Path (Split-Path $best -Parent) -Parent) -Parent) -Parent
    return @{ Dir = $best; Version = $bestVersion; Root = $root }
}

function Find-Profile([string]$Install, [string]$Name, [string]$Override) {
    if ($Name -notmatch '^[A-Za-z0-9 _.-]+$' -or $Name -eq "." -or $Name -eq "..") {
        Fail "invalid profile name: '$Name'"
    }
    if ($Override) {
        $dir = Get-FullPath $Override
        if (-not (Test-Path -LiteralPath (Join-Path $dir "Preferences") -PathType Leaf)) {
            Fail "Preferences not found in profile dir: $dir"
        }
        return @{ Name = $Name; Dir = $dir; UserData = (Split-Path $dir -Parent) }
    }

    $installRoot = Split-Path (Split-Path (Split-Path (Split-Path $Install -Parent) -Parent) -Parent) -Parent
    $roots = New-Object System.Collections.ArrayList
    foreach ($base in @($env:LOCALAPPDATA, $env:APPDATA)) {
        if ($base) { [void]$roots.Add((Join-Path $base "Vivaldi\User Data")) }
    }
    [void]$roots.Add((Join-Path $installRoot "User Data"))

    foreach ($root in $roots) {
        $dir = Join-Path $root $Name
        if (Test-Path -LiteralPath (Join-Path $dir "Preferences") -PathType Leaf) {
            return @{ Name = $Name; Dir = $dir; UserData = $root }
        }
    }

    $available = New-Object System.Collections.ArrayList
    foreach ($root in $roots) {
        if (-not (Test-Path -LiteralPath $root -PathType Container)) { continue }
        foreach ($child in @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue)) {
            if (Test-Path -LiteralPath (Join-Path $child.FullName "Preferences") -PathType Leaf) {
                if (-not ($available -contains $child.Name)) { [void]$available.Add($child.Name) }
            }
        }
    }
    $hint = ""
    if ($available.Count -gt 0) {
        $hint = " Available profiles: " + (($available | Sort-Object) -join ", ") + "."
    }
    Fail "Vivaldi profile '$Name' not found.$hint"
}

function New-Context($Install, $ProfileInfo, [string]$StateDirArg, [string]$CssDirArg) {
    if ($StateDirArg) {
        $state = Get-FullPath $StateDirArg
    } elseif ($env:LOCALAPPDATA) {
        $state = Join-Path $env:LOCALAPPDATA "VivaldiSlim"
    } else {
        $state = Join-Path ([System.IO.Path]::GetTempPath()) "VivaldiSlim"
    }
    if ($CssDirArg) {
        $css = Get-FullPath $CssDirArg
    } else {
        $css = Join-Path $state "css"
    }
    if ($ProfileInfo.Name -eq "Default") {
        $stateFile = Join-Path $state "state.json"
    } else {
        $stateFile = Join-Path $state ("state." + (Get-SafeLabel $ProfileInfo.Name) + ".json")
    }
    return @{
        InstallDir = $Install.Dir
        Version = $Install.Version
        InstallRoot = $Install.Root
        ProfileName = $ProfileInfo.Name
        ProfileDir = $ProfileInfo.Dir
        UserData = $ProfileInfo.UserData
        MainPath = (Join-Path $Install.Dir "main.html")
        PrefsPath = (Join-Path $ProfileInfo.Dir "Preferences")
        LocalStatePath = (Join-Path $ProfileInfo.UserData "Local State")
        StateDir = $state
        BackupsDir = (Join-Path $state "backups")
        StateFile = $stateFile
        CssDir = $css
        DryRun = $false
        AssumeClosed = $false
        MigrateLegacy = $false
        KeepVpn = $false
        PurgeVpn = $false
        Purge = $false
        MainOnly = $false
    }
}

function Test-VivaldiRunning {
    foreach ($name in @("vivaldi", "vivaldi-bin")) {
        $procs = @(Get-Process -Name $name -ErrorAction SilentlyContinue)
        if ($procs.Count -gt 0) { return $true }
    }
    return $false
}

function Require-Closed($Ctx) {
    if ($Ctx.AssumeClosed) { return }
    if (Test-VivaldiRunning) {
        Fail "Vivaldi is running. Close it completely first; it rewrites Preferences and Local State on exit and would discard the changes."
    }
}

function Enter-Lock($Ctx) {
    New-Item -ItemType Directory -Force -Path $Ctx.StateDir | Out-Null
    $lockPath = Join-Path $Ctx.StateDir "vslim.lock"
    try {
        return [System.IO.File]::Open(
            $lockPath,
            [System.IO.FileMode]::OpenOrCreate,
            [System.IO.FileAccess]::ReadWrite,
            [System.IO.FileShare]::None
        )
    } catch {
        Fail "another vslim apply/revert is already running"
    }
}

function Patch-Text([string]$Text, [string]$MarkerLine) {
    $hits = [regex]::Matches($Text, [regex]::Escape($script:BundleTag))
    if ($hits.Count -ne 1) {
        Fail "expected exactly one bundle.js script line, found $($hits.Count)"
    }
    $index = $hits[0].Index

    $lineStart = $Text.LastIndexOf("`n", $index)
    if ($lineStart -lt 0) { $lineStart = 0 } else { $lineStart = $lineStart + 1 }
    $prefix = $Text.Substring($lineStart, $index - $lineStart)
    $indent = ""
    if ($prefix -match '^[ \t]*') { $indent = $Matches[0] }

    $lineEnd = $Text.IndexOf("`n", $index)
    if ($lineEnd -lt 0) {
        if ($Text.Contains("`r`n")) { $ending = "`r`n" } else { $ending = "`n" }
        return $Text + $ending + $indent + $MarkerLine
    }
    if ($lineEnd -gt 0 -and $Text[$lineEnd - 1] -eq "`r") {
        $ending = "`r`n"
    } else {
        $ending = "`n"
    }
    return $Text.Insert($lineEnd + 1, $indent + $MarkerLine + $ending)
}

function Gate-Pristine([string]$Text, [string]$Path) {
    foreach ($needle in @("<!DOCTYPE html>", "<head>", "<body>", $script:BackgroundTag, $script:BundleTag)) {
        if (-not $Text.Contains($needle)) {
            Fail "sanity gate: missing '$needle' in $Path"
        }
    }
    if ((Get-MarkerCount $Text $script:Marker) -ne 0 -or (Get-MarkerCount $Text $script:LegacyMarker) -ne 0) {
        Fail "sanity gate: a marker is already present"
    }
    $scripts = Get-ScriptCount $Text
    if ($scripts -ne 2) {
        Fail "sanity gate: found $scripts <script> tags, expected exactly 2"
    }
    $bundles = ([regex]::Matches($Text, [regex]::Escape($script:BundleTag))).Count
    if ($bundles -ne 1) {
        Fail "sanity gate: expected one bundle.js line, found $bundles"
    }
}

function Verify-Main($Ctx, [string]$Expected) {
    $check = Read-Text $Ctx.MainPath
    if ($check -ne $Expected) {
        Fail "post-write verification failed: main.html content differs"
    }
    if ((Get-MarkerCount $check $script:Marker) -ne 1) {
        Fail "post-write verification failed: marker count is not 1"
    }
    if ((Get-ScriptCount $check) -ne 2) {
        Fail "post-write verification failed: script count is not 2"
    }
}

function Backup-File([string]$Source, [string]$Dest) {
    $hash = Get-Sha256 $Source
    if (Test-Path -LiteralPath $Dest) {
        if ((Get-Sha256 $Dest) -ne $hash) {
            Fail "existing backup failed hash verification: $Dest"
        }
        return $Dest
    }
    New-Item -ItemType Directory -Force -Path (Split-Path $Dest -Parent) | Out-Null
    Write-BytesAtomic $Dest ([System.IO.File]::ReadAllBytes($Source))
    if ((Get-Sha256 $Dest) -ne $hash) {
        Remove-Item -LiteralPath $Dest -Force -ErrorAction SilentlyContinue
        Fail "backup copy failed verification: $Dest"
    }
    return $Dest
}

function Find-MatchingBackup($Ctx, [string]$Current) {
    $pattern = "main.html." + $Ctx.Version + ".*.orig"
    if (Test-Path -LiteralPath $Ctx.BackupsDir -PathType Container) {
        foreach ($file in @(Get-ChildItem -LiteralPath $Ctx.BackupsDir -Filter $pattern -File -ErrorAction SilentlyContinue)) {
            try {
                if ((Patch-Text (Read-Text $file.FullName) $script:MarkerLine) -eq $Current) {
                    return $file.FullName
                }
            } catch {
                continue
            }
        }
    }
    Fail "main.html is patched but no matching pristine backup exists for version $($Ctx.Version)"
}

function Find-LegacyBackup($Ctx, [string]$Current) {
    $dirs = New-Object System.Collections.ArrayList
    [void]$dirs.Add($Ctx.BackupsDir)
    $bundleParent = Split-Path $PSScriptRoot -Parent
    if ($bundleParent) { [void]$dirs.Add((Join-Path $bundleParent "backups")) }
    if ($env:LOCALAPPDATA) {
        [void]$dirs.Add((Join-Path $env:LOCALAPPDATA "VivaldiSlim\backups"))
    }
    $pattern = "main.html." + $Ctx.Version + ".*.orig"
    foreach ($dir in $dirs) {
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) { continue }
        foreach ($file in @(Get-ChildItem -LiteralPath $dir -Filter $pattern -File -ErrorAction SilentlyContinue)) {
            try {
                if ((Patch-Text (Read-Text $file.FullName) $script:LegacyMarkerLine) -eq $Current) {
                    return $file.FullName
                }
            } catch {
                continue
            }
        }
    }
    Fail "legacy VPE marker found but no matching pristine backup exists; cannot migrate safely"
}

function Test-BackupMatches([string]$Backup, [string]$Current, [string]$MarkerLine) {
    try {
        return ((Patch-Text (Read-Text $Backup) $MarkerLine) -eq $Current)
    } catch {
        return $false
    }
}

function Get-StateBackupFromState($Ctx, $State, [string]$Key) {
    $value = Get-Value $State $Key
    if (-not $value) { return $null }
    try {
        $full = [System.IO.Path]::GetFullPath([string]$value)
        $root = [System.IO.Path]::GetFullPath($Ctx.BackupsDir)
        $separator = [string][System.IO.Path]::DirectorySeparatorChar
        if (-not $root.EndsWith($separator, [System.StringComparison]::OrdinalIgnoreCase)) {
            $root = $root + $separator
        }
        if (-not $full.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $null
        }
    } catch {
        return $null
    }
    if (Test-Path -LiteralPath $full -PathType Leaf) { return $full }
    return $null
}

function Get-StateBackup($Ctx, [string]$Key) {
    if (-not (Test-Path -LiteralPath $Ctx.StateFile -PathType Leaf)) { return $null }
    try {
        $state = Read-Json $Ctx.StateFile
    } catch {
        return $null
    }
    return Get-StateBackupFromState $Ctx $state $Key
}

function Get-SharedStateFile($Ctx) {
    return (Join-Path $Ctx.StateDir "shared.json")
}

function Get-SharedBackup($Ctx, [string]$Key) {
    $path = Get-SharedStateFile $Ctx
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    try {
        $state = Read-Json $path
    } catch {
        return $null
    }
    return Get-StateBackupFromState $Ctx $state $Key
}

function Get-OtherProfileApplied($Ctx) {
    if (-not (Test-Path -LiteralPath $Ctx.StateDir -PathType Container)) { return $null }
    $current = Split-Path $Ctx.StateFile -Leaf
    foreach ($file in @(Get-ChildItem -LiteralPath $Ctx.StateDir -Filter "state*.json" -File -ErrorAction SilentlyContinue)) {
        if ($file.Name -eq $current) { continue }
        try {
            $state = Read-Json $file.FullName
        } catch {
            continue
        }
        $name = Get-Value $state "profile"
        $prefsPath = Get-Value $state "prefs"
        if (-not $name -or $name -eq $Ctx.ProfileName -or -not $prefsPath) { continue }
        $css = Get-Value $state "css_dir"
        if (-not $css) { $css = $Ctx.CssDir }
        try {
            $prefs = Read-Json ([string]$prefsPath)
        } catch {
            continue
        }
        if (Test-PrefsApplied $prefs ([string]$css)) { return $name }
    }
    return $null
}

function Test-VpnRecordedDisabled($Ctx) {
    if (-not (Test-Path -LiteralPath $Ctx.StateFile -PathType Leaf)) { return $false }
    try {
        $state = Read-Json $Ctx.StateFile
    } catch {
        return $false
    }
    return ((Get-Value $state "vpn_disabled") -eq $true)
}

function Test-VpnKeptByState($Ctx) {
    if (-not (Test-Path -LiteralPath $Ctx.StateFile -PathType Leaf)) { return $false }
    try {
        $state = Read-Json $Ctx.StateFile
    } catch {
        return $false
    }
    $present = Get-Value $state "vpn_present"
    $disabled = Get-Value $state "vpn_disabled"
    $removed = Get-Value $state "vpn_removed"
    return ($present -eq $true -and $disabled -eq $false -and $removed -ne $true)
}

function Get-DebloatOptionsFromState($Ctx) {
    if (-not (Test-Path -LiteralPath $Ctx.StateFile -PathType Leaf)) { return @{} }
    try { $state = Read-Json $Ctx.StateFile } catch { return @{} }
    $opts = $state.debloat_options
    if ($null -eq $opts) { return @{} }
    $r = @{}
    foreach ($p in $opts.PSObject.Properties) { $r[$p.Name] = [bool]$p.Value }
    return $r
}

function Test-DebloatApplied($HasOpts, $Opts, [string]$Key) {
    if (-not $HasOpts) { return $false }
    if ($Opts.ContainsKey("keep_debloat") -and $Opts["keep_debloat"]) { return $false }
    if (-not $Opts.ContainsKey($Key)) { return $false }
    return (-not $Opts[$Key])
}

function Get-LatestBackup($Ctx, [string]$Label) {
    if (-not (Test-Path -LiteralPath $Ctx.BackupsDir -PathType Container)) { return $null }
    $pattern = $Label + "." + $Ctx.Version + ".*.orig"
    $files = @(
        Get-ChildItem -LiteralPath $Ctx.BackupsDir -Filter $pattern -File -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending
    )
    if ($files.Count -gt 0) { return $files[0].FullName }
    return $null
}

function Get-BackupForChange($Ctx, [string]$Key, [string]$Label, [string]$Source, [bool]$LooksApplied) {
    if ($LooksApplied) {
        $existing = Get-StateBackup $Ctx $Key
        if ($existing) { return $existing }
    }
    $dest = Join-Path $Ctx.BackupsDir ($Label + "." + $Ctx.Version + "." + (Get-Sha256 $Source) + ".orig")
    if ($Ctx.DryRun) { return $dest }
    return Backup-File $Source $dest
}

function Get-LocalStateBackup($Ctx) {
    $existing = Get-SharedBackup $Ctx "local_state_backup"
    if ($existing) { return $existing }
    $existing = Get-StateBackup $Ctx "local_state_backup"
    if ($existing) { return $existing }
    $dest = Join-Path $Ctx.BackupsDir ("LocalState." + $Ctx.Version + "." + (Get-Sha256 $Ctx.LocalStatePath) + ".orig")
    if ($Ctx.DryRun) { return $dest }
    $backup = Backup-File $Ctx.LocalStatePath $dest
    $sharedPath = Get-SharedStateFile $Ctx
    if (Test-Path -LiteralPath $sharedPath -PathType Leaf) {
        try {
            $shared = Read-Json $sharedPath
        } catch {
            $shared = [ordered]@{ local_state_backup = $backup }
        }
        if ($shared -is [pscustomobject]) {
            Set-Value $shared "local_state_backup" $backup
        } else {
            $shared["local_state_backup"] = $backup
        }
    } else {
        $shared = [ordered]@{ local_state_backup = $backup }
    }
    Write-Json $sharedPath $shared
    return $backup
}

function Invoke-ApplyMain($Ctx) {
    $current = Read-Text $Ctx.MainPath
    $vslimCount = Get-MarkerCount $current $script:Marker
    $legacyCount = Get-MarkerCount $current $script:LegacyMarker

    if ($vslimCount -gt 0) {
        if ($vslimCount -ne 1) {
            Fail "expected exactly one VSLIM marker, found $vslimCount"
        }
        if ($legacyCount -gt 0) {
            Fail "both VSLIM and legacy VPE markers are present"
        }
        $backup = Find-MatchingBackup $Ctx $current
        return @{ Action = "already"; Backup = $backup }
    }

    if ($legacyCount -gt 0) {
        if (-not $Ctx.MigrateLegacy) {
            Fail "legacy VPE marker found. Re-run with --migrate-legacy to rewrite it to the comment-only VSLIM marker."
        }
        if ($legacyCount -ne 1) {
            Fail "expected exactly one legacy marker, found $legacyCount"
        }
        $source = Find-LegacyBackup $Ctx $current
        $pristine = Read-Text $source
        $dest = Join-Path $Ctx.BackupsDir ("main.html." + $Ctx.Version + "." + (Get-Sha256 $source) + ".orig")
        if ($Ctx.DryRun) {
            $backup = $dest
        } else {
            $backup = Backup-File $source $dest
        }
        $new = Patch-Text $pristine $script:MarkerLine
        if (-not $Ctx.DryRun) {
            Write-TextAtomic $Ctx.MainPath $new
            Verify-Main $Ctx $new
        }
        return @{ Action = "migrated"; Backup = $backup }
    }

    Gate-Pristine $current $Ctx.MainPath
    $dest = Join-Path $Ctx.BackupsDir ("main.html." + $Ctx.Version + "." + (Get-Sha256 $Ctx.MainPath) + ".orig")
    if ($Ctx.DryRun) {
        $backup = $dest
    } else {
        $backup = Backup-File $Ctx.MainPath $dest
    }
    $new = Patch-Text $current $script:MarkerLine
    if (-not $Ctx.DryRun) {
        Write-TextAtomic $Ctx.MainPath $new
        Verify-Main $Ctx $new
    }
    return @{ Action = "patched"; Backup = $backup }
}

function Test-StatusBarHidden($Value) {
    return ($Value -eq $script:StatusBarHidden -or $Value -eq 1 -or $Value -eq "1")
}

function Test-PrefsApplied($Prefs, [string]$CssDir) {
    $v = Get-ObjectOrEmpty $Prefs "vivaldi"
    if ($null -eq $v) { return $false }
    if (Test-ArrayEqual (Get-Value (Get-ObjectOrEmpty $v "toolbars") "panel") $script:PanelToolbarKeep) {
        return $true
    }
    if ([string](Get-Value (Get-ObjectOrEmpty $v "appearance") "css_ui_mods_directory") -eq $CssDir) {
        return $true
    }
    $settings = Get-ObjectOrEmpty (Get-ObjectOrEmpty $Prefs "extensions") "settings"
    $vpn = Get-ObjectOrEmpty $settings $script:VpnId
    if (Test-VpnDisabled $vpn) { return $true }
    if (Test-VpnPolicyDisabled $Prefs) { return $true }
    return $false
}

function Test-LocalStateApplied($State) {
    if ((Get-Value (Get-ObjectOrEmpty $State "user_experience_metrics") "reporting_enabled") -eq $false) {
        return $true
    }
    if ((Get-Value (Get-ObjectOrEmpty $State "url_keyed_anonymized_data_collection") "enabled") -eq $false) {
        return $true
    }
    if ((Get-Value (Get-ObjectOrEmpty $State "vivaldi") "CrashReportingConsentGranted") -eq $false) {
        return $true
    }
    $labs = Get-Value (Get-ObjectOrEmpty $State "browser") "enabled_labs_experiments"
    return (@($labs) -contains $script:CssExperiment)
}

function Assert-ObjectIfPresent($Parent, [string]$Name, [string]$Label) {
    if ($null -eq $Parent) { return }
    $prop = $Parent.PSObject.Properties[$Name]
    if ($null -eq $prop -or $null -eq $prop.Value) { return }
    if ($prop.Value -isnot [pscustomobject]) {
        Fail "$Label is not a JSON object"
    }
}

function Preflight($Ctx) {
    $null = Read-Text $Ctx.MainPath
    $prefs = Read-Json $Ctx.PrefsPath
    Assert-ObjectIfPresent $prefs "vivaldi" '"vivaldi"'
    $v = Get-ObjectOrEmpty $prefs "vivaldi"
    foreach ($key in @("toolbars", "panels", "status_bar", "dashboard", "appearance", "policy")) {
        Assert-ObjectIfPresent $v $key ('"vivaldi.' + $key + '"')
    }
    $policyValue = Get-Value (Get-ObjectOrEmpty $v "policy") $script:VpnPolicyKey
    if ($null -ne $policyValue -and $policyValue -isnot [bool]) {
        Fail ('"vivaldi.policy.' + $script:VpnPolicyKey + '" is not a boolean')
    }
    $elements = Get-Value (Get-ObjectOrEmpty $v "panels") "elements"
    if ($null -ne $elements) {
        if ($elements -isnot [System.Array]) {
            Fail '"vivaldi.panels.elements" is not a list'
        }
        foreach ($entry in $elements) {
            if ($entry -isnot [pscustomobject]) {
                Fail '"vivaldi.panels.elements" contains a non-object entry'
            }
        }
    }
    Assert-ObjectIfPresent $prefs "extensions" '"extensions"'
    $extensions = Get-ObjectOrEmpty $prefs "extensions"
    Assert-ObjectIfPresent $extensions "settings" '"extensions.settings"'
    $settings = Get-ObjectOrEmpty $extensions "settings"
    if ($null -ne $settings) {
        $vpn = $settings.PSObject.Properties[$script:VpnId]
        if ($null -ne $vpn -and $null -ne $vpn.Value -and $vpn.Value -isnot [pscustomobject]) {
            Fail "the Proton VPN extension entry is not a JSON object"
        }
        if ($null -ne $vpn -and $vpn.Value -is [pscustomobject]) {
            $reasons = $vpn.Value.PSObject.Properties["disable_reasons"]
            if ($null -ne $reasons) {
                if ($reasons.Value -isnot [System.Array]) {
                    Fail "the Proton VPN disable_reasons value is not a list of integers"
                }
                foreach ($reason in $reasons.Value) {
                    if ($reason -isnot [int] -and $reason -isnot [long]) {
                        Fail "the Proton VPN disable_reasons value is not a list of integers"
                    }
                }
            }
        }
    }

    $local = Read-Json $Ctx.LocalStatePath
    foreach ($key in @("user_experience_metrics", "url_keyed_anonymized_data_collection", "vivaldi", "browser", "performance_tuning")) {
        Assert-ObjectIfPresent $local $key ('"' + $key + '" in Local State')
    }
    $tuning = Get-ObjectOrEmpty $local "performance_tuning"
    foreach ($key in @("high_efficiency_mode", "battery_saver_mode")) {
        Assert-ObjectIfPresent $tuning $key ('"performance_tuning.' + $key + '" in Local State')
    }
    $labs = Get-Value (Get-ObjectOrEmpty $local "browser") "enabled_labs_experiments"
    if ($null -ne $labs -and $labs -isnot [System.Array]) {
        Fail '"browser.enabled_labs_experiments" is not a list'
    }
}

function Test-WritableOrFail($Ctx, [switch]$MainOnly) {
    if ($Ctx.DryRun) { return }
    $paths = @($Ctx.MainPath)
    if (-not $MainOnly) {
        $paths += @($Ctx.PrefsPath, $Ctx.LocalStatePath)
    }
    foreach ($path in $paths) {
        if (-not (Test-Writable $path)) {
            Fail "cannot write $path; close Vivaldi and run .\vslim.cmd as Administrator if Vivaldi is installed under Program Files"
        }
    }
}

function Sync-Css($Ctx) {
    $source = Join-Path $PSScriptRoot "css"
    if (-not (Test-Path -LiteralPath $source -PathType Container)) {
        Fail "CSS source folder not found: $source"
    }
    $files = @(Get-ChildItem -LiteralPath $source -Filter "*.css" -File -ErrorAction SilentlyContinue)
    if ($files.Count -eq 0) {
        Fail "no .css files found in $source"
    }
    if (-not $Ctx.DryRun) {
        New-Item -ItemType Directory -Force -Path $Ctx.CssDir | Out-Null
        foreach ($file in $files) {
            Copy-Item -LiteralPath $file.FullName -Destination (Join-Path $Ctx.CssDir $file.Name) -Force
        }
        $keep = @($files | ForEach-Object { $_.Name })
        foreach ($stale in @(Get-ChildItem -LiteralPath $Ctx.CssDir -Filter "*.css" -File -ErrorAction SilentlyContinue)) {
            if ($keep -notcontains $stale.Name) {
                Remove-Item -LiteralPath $stale.FullName -Force
            }
        }
    }
    return @($files | ForEach-Object { $_.Name })
}

function Invoke-ApplyPrefs($Ctx) {
    $prefs = Read-Json $Ctx.PrefsPath
    $looksApplied = Test-PrefsApplied $prefs $Ctx.CssDir

    $v = Ensure-Object $prefs "vivaldi"
    $toolbars = Ensure-Object $v "toolbars"
    $statusBar = Ensure-Object $v "status_bar"
    $dashboard = Ensure-Object $v "dashboard"
    $appearance = Ensure-Object $v "appearance"
    $changed = New-Object System.Collections.ArrayList

    if (-not (Test-ArrayEqual (Get-Value $toolbars "panel") $script:PanelToolbarKeep)) {
        Set-Value $toolbars "panel" @($script:PanelToolbarKeep)
        [void]$changed.Add("panel toolbar")
    }
    if (-not (Test-StatusBarHidden (Get-Value $statusBar "display"))) {
        Set-Value $statusBar "display" $script:StatusBarHidden
        [void]$changed.Add("status bar")
    }
    if ((Get-Value $dashboard "enabled") -ne $false) {
        Set-Value $dashboard "enabled" $false
        [void]$changed.Add("dashboard")
    }

    $keepDebloat = [bool]$Ctx.KeepDebloat
    $debloat = -not $keepDebloat
    $dropExtraPanels = [bool]$Ctx.DropExtraPanels -or [bool]$Ctx.Debloat
    $legacy = Test-LegacyDebloatSupported $Ctx.Version

    # Tier 1 debloat prefs. Each is written unless the user opted to keep it.
    if ($debloat -and -not [bool]$Ctx.KeepMail) {
        $feats = Ensure-Object $v "features"
        if ((Get-Value $feats "mail") -ne $false) {
            Set-Value $feats "mail" $false
            [void]$changed.Add("feature mail")
        }
    }
    if ($debloat -and -not [bool]$Ctx.KeepCalendar) {
        $feats = Ensure-Object $v "features"
        if ((Get-Value $feats "calendar") -ne $false) {
            Set-Value $feats "calendar" $false
            [void]$changed.Add("feature calendar")
        }
    }
    if ($debloat -and -not [bool]$Ctx.KeepFeeds) {
        $feats = Ensure-Object $v "features"
        if ((Get-Value $feats "feeds") -ne $false) {
            Set-Value $feats "feeds" $false
            [void]$changed.Add("feature feeds")
        }
    }
    if ($debloat -and -not [bool]$Ctx.KeepTranslate) {
        $tr = Ensure-Object $v "translate"
        if ((Get-Value $tr "enabled") -ne $false) {
            Set-Value $tr "enabled" $false
            [void]$changed.Add("translate")
        }
    }
    if ($debloat -and $legacy -and -not [bool]$Ctx.KeepBackground) {
        $bg = Ensure-Object $prefs "background_mode"
        if ((Get-Value $bg "enabled") -ne $false) {
            Set-Value $bg "enabled" $false
            [void]$changed.Add("background mode")
        }
    }
    if ($debloat -and $legacy -and -not [bool]$Ctx.KeepPromotions) {
        $browser = Ensure-Object $prefs "browser"
        if ((Get-Value $browser "promotions_enabled") -ne $false) {
            Set-Value $browser "promotions_enabled" $false
            [void]$changed.Add("promotions")
        }
    }
    if ($debloat -and -not [bool]$Ctx.KeepSuggestions) {
        $addrBar = Ensure-Object $v "address_bar"
        $addrSearch = Ensure-Object $addrBar "search"
        if ((Get-Value $addrSearch "suggest_enabled") -ne $false) {
            Set-Value $addrSearch "suggest_enabled" $false
            [void]$changed.Add("search suggestions")
        }
        $search = Ensure-Object $prefs "search"
        if ((Get-Value $search "suggest_enabled") -ne $false) {
            Set-Value $search "suggest_enabled" $false
            [void]$changed.Add("chromium search suggestions")
        }
    }
    if ($debloat -and $legacy -and -not [bool]$Ctx.KeepPrefetch) {
        $preloading = Ensure-Object $prefs "preloading"
        if ((Get-Value $preloading "prefetch_with_service_worker_enabled") -ne $false) {
            Set-Value $preloading "prefetch_with_service_worker_enabled" $false
            [void]$changed.Add("prefetch")
        }
    }
    if ($debloat -and $legacy -and -not [bool]$Ctx.KeepSwPreload) {
        $worker = Ensure-Object $prefs "worker"
        if ((Get-Value $worker "service_worker_auto_preload_enabled") -ne $false) {
            Set-Value $worker "service_worker_auto_preload_enabled" $false
            [void]$changed.Add("service worker preload")
        }
    }

    $dropped = New-Object System.Collections.ArrayList
    $unknown = New-Object System.Collections.ArrayList
    $panels = Get-ObjectOrEmpty $v "panels"
    if ($null -ne $panels) {
        $elements = Get-Value $panels "elements"
        if ($null -ne $elements) {
            if ($elements -isnot [System.Array]) {
                Fail "vivaldi.panels.elements is not an array"
            }
            $kept = New-Object System.Collections.ArrayList
            foreach ($entry in $elements) {
                if ($entry -isnot [pscustomobject]) {
                    Fail "vivaldi.panels.elements contains a non-object entry"
                }
                $id = [string](Get-Value $entry "id")
                $keepPanel = $script:PanelElementsKeep -contains $id
                if ($keepPanel -and $id -eq "PanelTranslate" -and $debloat -and -not [bool]$Ctx.KeepTranslate) {
                    $keepPanel = $false
                }
                if ($keepPanel -and ($script:ExtraPanels -contains $id) -and $dropExtraPanels) {
                    $keepPanel = $false
                }
                if ($keepPanel) {
                    [void]$kept.Add($entry)
                } else {
                    [void]$dropped.Add($id)
                    if (-not ($script:KnownRemovePanels -contains $id) -and -not $id.StartsWith("WEBPANEL_")) {
                        [void]$unknown.Add($id)
                    }
                }
            }
            if ($kept.Count -ne @($elements).Count) {
                Set-Value $panels "elements" $kept.ToArray()
                [void]$changed.Add("panels")
            }
        }
    }
    if ($unknown.Count -gt 0) {
        [Console]::Error.WriteLine(
            "warning: dropping panel ids not listed in the inventory: " + ($unknown -join ", ")
        )
    }

    if ([string](Get-Value $appearance "css_ui_mods_directory") -ne $Ctx.CssDir) {
        Set-Value $appearance "css_ui_mods_directory" $Ctx.CssDir
        [void]$changed.Add("css directory")
    }

    $vpnPresent = $false
    $vpnDisabled = $false
    $vpnRemoved = $false
    $extensions = Get-ObjectOrEmpty $prefs "extensions"
    if ($null -ne $extensions) {
        $settings = Get-ObjectOrEmpty $extensions "settings"
        if ($null -ne $settings) {
            $vpnProp = $settings.PSObject.Properties[$script:VpnId]
            if ($null -ne $vpnProp -and $vpnProp.Value -is [pscustomobject]) {
                $vpnPresent = $true
                $vpnDisabled = Test-VpnDisabled $vpnProp.Value
                if ($Ctx.PurgeVpn -and -not $Ctx.KeepVpn) {
                    $settings.PSObject.Properties.Remove($script:VpnId)
                    $vpnRemoved = $true
                    [void]$changed.Add("vpn removed")
                } elseif (-not $Ctx.KeepVpn) {
                    if (-not $vpnDisabled) {
                        Set-VpnDisabled $vpnProp.Value
                        $vpnDisabled = $true
                        [void]$changed.Add("vpn disabled")
                    } elseif ($null -ne $vpnProp.Value.PSObject.Properties["state"]) {
                        $vpnProp.Value.PSObject.Properties.Remove("state")
                        [void]$changed.Add("vpn legacy state removed")
                    }
                }
            }
        }
    }
    $disablePip = [bool]$Ctx.DisablePip -or [bool]$Ctx.Debloat
    $disableThemeStore = [bool]$Ctx.DisableThemeStore -or [bool]$Ctx.Debloat

    $extSettings = Get-ObjectOrEmpty $prefs "extensions"
    $extSettings = Get-ObjectOrEmpty $extSettings "settings"
    if ($disablePip -and $null -ne $extSettings) {
        $pipProp = $extSettings.PSObject.Properties[$script:PipExtensionId]
        if ($null -ne $pipProp -and $pipProp.Value -is [pscustomobject]) {
            Set-VpnDisabled $pipProp.Value
            [void]$changed.Add(($script:PipExtensionId + " disabled"))
        }
    }
    if ($disableThemeStore -and $null -ne $extSettings) {
        $tsProp = $extSettings.PSObject.Properties[$script:ThemeStoreExtensionId]
        if ($null -ne $tsProp -and $tsProp.Value -is [pscustomobject]) {
            Set-VpnDisabled $tsProp.Value
            [void]$changed.Add(($script:ThemeStoreExtensionId + " disabled"))
        }
    }

    $extensionDir = Join-Path $Ctx.ProfileDir ("Extensions\" + $script:VpnId)
    if ($Ctx.PurgeVpn -and -not $Ctx.KeepVpn -and (Test-Path -LiteralPath $extensionDir -PathType Container)) {
        if (-not $Ctx.DryRun) {
            Remove-Item -LiteralPath $extensionDir -Recurse -Force
        }
        $vpnRemoved = $true
        if (-not ($changed -contains "vpn removed")) {
            [void]$changed.Add("vpn removed")
        }
    }

    # The kill switch is the part that survives a launch. disable_reasons alone
    # is undone by Vivaldi's VPN button, which calls management.setEnabled(id,
    # true) as soon as the intro popup mounts; with vpn_enabled false that popup
    # never mounts and Vivaldi disables the extension itself.
    if (-not $Ctx.KeepVpn) {
        if (-not (Test-VpnPolicyDisabled $prefs)) {
            Set-VpnPolicy $prefs $false
            [void]$changed.Add("vpn policy off")
        }
        $vpnDisabled = Test-VpnDisabledByPrefs $prefs
    } else {
        # --keep-vpn: undo only what a previous vslim apply wrote. A value the
        # user turned off in Vivaldi's own settings is left alone.
        if ((Test-VpnPolicyDisabled $prefs) -and (Test-VpnRecordedDisabled $Ctx)) {
            Set-VpnPolicy $prefs $true
            [void]$changed.Add("vpn policy restored")
            if ($vpnPresent) {
                $entry = $vpnProp.Value
                $ours = @(
                    Get-VpnReasons $entry |
                        Where-Object {
                            $_ -eq $script:VpnDisableUserAction -or $_ -eq $script:VpnDisablePolicy
                        }
                )
                if ($ours.Count -gt 0 -or $null -ne $entry.PSObject.Properties["state"]) {
                    Clear-VpnDisabled $entry
                    [void]$changed.Add("vpn re-enabled")
                }
            }
        }
        $vpnDisabled = Test-VpnDisabledByPrefs $prefs
    }

    $highEfficiency = [bool]$Ctx.HighEfficiency -or [bool]$Ctx.HighEfficiencyAggressive
    $debloatOptions = [ordered]@{
        keep_debloat = [bool]$Ctx.KeepDebloat
        keep_mail = [bool]$Ctx.KeepMail
        keep_calendar = [bool]$Ctx.KeepCalendar
        keep_feeds = [bool]$Ctx.KeepFeeds
        keep_translate = [bool]$Ctx.KeepTranslate
        keep_background = [bool]$Ctx.KeepBackground
        keep_promotions = [bool]$Ctx.KeepPromotions
        keep_suggestions = [bool]$Ctx.KeepSuggestions
        keep_prefetch = [bool]$Ctx.KeepPrefetch
        keep_sw_preload = [bool]$Ctx.KeepSwPreload
        disable_pip = $disablePip
        disable_theme_store = $disableThemeStore
        drop_extra_panels = $dropExtraPanels
        high_efficiency = $highEfficiency
        high_efficiency_aggressive = [bool]$Ctx.HighEfficiencyAggressive
        battery_saver = [bool]$Ctx.BatterySaver
    }

    $label = "Preferences." + (Get-SafeLabel $Ctx.ProfileName)
    if ($changed.Count -eq 0) {
        $backup = Get-BackupForChange $Ctx "prefs_backup" $label $Ctx.PrefsPath $looksApplied
        return @{
            Backup = $backup
            Changed = $false
            Dropped = @($dropped)
            VpnPresent = $vpnPresent
            VpnDisabled = $vpnDisabled
            VpnRemoved = $vpnRemoved
            DebloatOptions = $debloatOptions
        }
    }

    $backup = Get-BackupForChange $Ctx "prefs_backup" $label $Ctx.PrefsPath $looksApplied
    if (-not $Ctx.DryRun) {
        Write-Json $Ctx.PrefsPath $prefs
        $check = Read-Json $Ctx.PrefsPath
        $checkV = Get-ObjectOrEmpty $check "vivaldi"
        if ([string](Get-Value (Get-ObjectOrEmpty $checkV "appearance") "css_ui_mods_directory") -ne $Ctx.CssDir) {
            Fail "post-write verification failed: CSS directory pref not set"
        }
        if (-not (Test-ArrayEqual (Get-Value (Get-ObjectOrEmpty $checkV "toolbars") "panel") $script:PanelToolbarKeep)) {
            Fail "post-write verification failed: panel toolbar not set"
        }
        if (-not (Test-StatusBarHidden (Get-Value (Get-ObjectOrEmpty $checkV "status_bar") "display"))) {
            Fail "post-write verification failed: status bar not hidden"
        }
    }
    return @{
        Backup = $backup
        Changed = $true
        Dropped = @($dropped)
        VpnPresent = $vpnPresent
        VpnDisabled = $vpnDisabled
        VpnRemoved = $vpnRemoved
        DebloatOptions = $debloatOptions
    }
}

function Invoke-ApplyLocalState($Ctx) {
    $state = Read-Json $Ctx.LocalStatePath
    $looksApplied = Test-LocalStateApplied $state

    $metrics = Ensure-Object $state "user_experience_metrics"
    $ukm = Ensure-Object $state "url_keyed_anonymized_data_collection"
    $v = Ensure-Object $state "vivaldi"
    $browser = Ensure-Object $state "browser"
    $changed = New-Object System.Collections.ArrayList

    if ((Get-Value $metrics "reporting_enabled") -ne $false) {
        Set-Value $metrics "reporting_enabled" $false
        [void]$changed.Add("uma")
    }
    if ((Get-Value $ukm "enabled") -ne $false) {
        Set-Value $ukm "enabled" $false
        [void]$changed.Add("ukm")
    }
    if ((Get-Value $v "CrashReportingConsentGranted") -ne $false) {
        Set-Value $v "CrashReportingConsentGranted" $false
        [void]$changed.Add("crash")
    }

    $labs = Get-Value $browser "enabled_labs_experiments"
    if ($null -eq $labs) {
        $labs = @()
        Set-Value $browser "enabled_labs_experiments" $labs
    }
    if ($labs -isnot [System.Array]) {
        Fail "browser.enabled_labs_experiments is not a list"
    }
    if (-not ($labs -contains $script:CssExperiment)) {
        $labs = @($labs) + $script:CssExperiment
        Set-Value $browser "enabled_labs_experiments" $labs
        [void]$changed.Add("css experiment")
    }

    # Opt-in Vivaldi 8.3+ performance tuning (Local State, Chromium integer
    # enums). Older Preferences copies from vslim 1.0.5 are intentionally left
    # untouched: Vivaldi ignores them.
    $perf = Test-PerfDebloatSupported $Ctx.Version
    $heEnabled = [bool]$Ctx.HighEfficiency -or [bool]$Ctx.HighEfficiencyAggressive
    if ($heEnabled -and -not $perf) {
        [Console]::Error.WriteLine(
            "warning: --high-efficiency is only supported on Vivaldi 8.3+; ignored"
        )
    } elseif ($heEnabled) {
        $tuning = Ensure-Object $state "performance_tuning"
        $mode = Ensure-Object $tuning "high_efficiency_mode"
        if ((Get-Value $mode "state") -ne $script:MemorySaverStateOn) {
            Set-Value $mode "state" $script:MemorySaverStateOn
            [void]$changed.Add("high efficiency mode")
        }
        $targetAggr = $script:MemorySaverBalanced
        if ([bool]$Ctx.HighEfficiencyAggressive) {
            $targetAggr = $script:MemorySaverMaximum
        }
        if ((Get-Value $mode "aggressiveness") -ne $targetAggr) {
            Set-Value $mode "aggressiveness" $targetAggr
            [void]$changed.Add("high efficiency aggressiveness")
        }
    }
    if ([bool]$Ctx.BatterySaver -and -not $perf) {
        [Console]::Error.WriteLine(
            "warning: --battery-saver is only supported on Vivaldi 8.3+; ignored"
        )
    } elseif ([bool]$Ctx.BatterySaver) {
        $tuning = Ensure-Object $state "performance_tuning"
        $saver = Ensure-Object $tuning "battery_saver_mode"
        if ((Get-Value $saver "state") -ne $script:BatterySaverState) {
            Set-Value $saver "state" $script:BatterySaverState
            [void]$changed.Add("battery saver mode")
        }
    }

    $stats = Get-ObjectOrEmpty $v "stats"
    $statsInfo = [ordered]@{
        present = ($null -ne $stats)
        pings_since_last_month = (Get-Value $stats "pings_since_last_month")
        unique_user_id_present = [bool](Get-Value $v "unique_user_id")
        note = "Vivaldi's own user-counting ping is not disabled in safe mode; it shares update.vivaldi.com with the updater."
    }

    $backup = Get-LocalStateBackup $Ctx
    if ($changed.Count -eq 0) {
        return @{
            Backup = $backup
            Changed = $false
            Stats = $statsInfo
        }
    }
    if (-not $Ctx.DryRun) {
        Write-Json $Ctx.LocalStatePath $state
        $check = Read-Json $Ctx.LocalStatePath
        if ((Get-Value (Get-ObjectOrEmpty $check "user_experience_metrics") "reporting_enabled") -ne $false) {
            Fail "post-write verification failed: UMA reporting not disabled"
        }
        if ((Get-Value (Get-ObjectOrEmpty $check "url_keyed_anonymized_data_collection") "enabled") -ne $false) {
            Fail "post-write verification failed: UKM not disabled"
        }
        if ((Get-Value (Get-ObjectOrEmpty $check "vivaldi") "CrashReportingConsentGranted") -ne $false) {
            Fail "post-write verification failed: crash consent not disabled"
        }
        $checkLabs = Get-Value (Get-ObjectOrEmpty $check "browser") "enabled_labs_experiments"
        if (-not (@($checkLabs) -contains $script:CssExperiment)) {
            Fail "post-write verification failed: CSS labs experiment not enabled"
        }
        $checkTuning = Get-ObjectOrEmpty $check "performance_tuning"
        if ($heEnabled -and $perf) {
            $checkMode = Get-ObjectOrEmpty $checkTuning "high_efficiency_mode"
            if ((Get-Value $checkMode "state") -ne $script:MemorySaverStateOn) {
                Fail "post-write verification failed: high efficiency state not set"
            }
            if ((Get-Value $checkMode "aggressiveness") -ne $targetAggr) {
                Fail "post-write verification failed: high efficiency aggressiveness not set"
            }
        }
        if ([bool]$Ctx.BatterySaver -and $perf) {
            $checkSaver = Get-ObjectOrEmpty $checkTuning "battery_saver_mode"
            if ((Get-Value $checkSaver "state") -ne $script:BatterySaverState) {
                Fail "post-write verification failed: battery saver state not set"
            }
        }
    }
    return @{
        Backup = $backup
        Changed = $true
        Stats = $statsInfo
    }
}

function Write-State($Ctx, [string]$Action, [string]$MainBackup, $PrefsInfo, $LocalInfo, $CssFiles) {
    if ($Ctx.DryRun) { return }
    $state = [ordered]@{
        schema = $script:Schema
        tool = $script:Tool
        tool_version = $script:ToolVersion
        installed_version = $Ctx.Version
        main_html = $Ctx.MainPath
        main_sha256 = (Get-Sha256 $Ctx.MainPath)
        main_backup = $MainBackup
        profile = $Ctx.ProfileName
        profile_dir = $Ctx.ProfileDir
        prefs = $Ctx.PrefsPath
        prefs_backup = $PrefsInfo.Backup
        local_state = $Ctx.LocalStatePath
        local_state_backup = $LocalInfo.Backup
        css_dir = $Ctx.CssDir
        css_files = @($CssFiles)
        vpn_extension_id = $script:VpnId
        vpn_present = $PrefsInfo.VpnPresent
        vpn_disabled = $PrefsInfo.VpnDisabled
        vpn_removed = $PrefsInfo.VpnRemoved
        debloat_options = $PrefsInfo.DebloatOptions
        telemetry = [ordered]@{
            "user_experience_metrics.reporting_enabled" = $false
            "url_keyed_anonymized_data_collection.enabled" = $false
            "vivaldi.CrashReportingConsentGranted" = $false
        }
        vivaldi_stats = $LocalInfo.Stats
        updated_at = (Get-Date).ToUniversalTime().ToString("o")
    }
    Write-Json $Ctx.StateFile $state
}

function Invoke-Apply($Ctx) {
    if (-not $Ctx.DryRun) { Require-Closed $Ctx }
    Preflight $Ctx
    Test-WritableOrFail $Ctx

    $lock = $null
    if (-not $Ctx.DryRun) { $lock = Enter-Lock $Ctx }
    try {
        $cssFiles = Sync-Css $Ctx
        $main = Invoke-ApplyMain $Ctx
        $prefs = Invoke-ApplyPrefs $Ctx
        $local = Invoke-ApplyLocalState $Ctx
        Write-State $Ctx $main.Action $main.Backup $prefs $local $cssFiles
    } finally {
        if ($lock) { $lock.Dispose() }
    }

    if ($Ctx.DryRun) {
        Write-Output "DRY RUN - would apply Vivaldi Slim"
    } else {
        Write-Output "apply Vivaldi Slim"
    }
    Write-Output ("  install : " + $Ctx.InstallDir + " (" + $Ctx.Version + ")")
    Write-Output ("  profile : " + $Ctx.ProfileName + " (" + $Ctx.ProfileDir + ")")
    Write-Output ("  main    : " + $main.Action)
    Write-Output ("  backup  : " + $main.Backup)
    Write-Output ("  css     : " + $Ctx.CssDir + " (" + @($cssFiles).Count + " file(s))")
    $droppedText = "none"
    if (@($prefs.Dropped).Count -gt 0) { $droppedText = (@($prefs.Dropped) -join ", ") }
    Write-Output ("  panels  : dropped " + $droppedText)
    Write-Output (
        "  vpn     : present=" + $prefs.VpnPresent +
        " disabled=" + $prefs.VpnDisabled +
        " removed=" + $prefs.VpnRemoved
    )
    Write-Output "  telemetry: UMA=false UKM=false crash=false"
    Write-Output ("  vivaldi stats: " + $local.Stats.note)
    if ($Ctx.DryRun) { Write-Output "  no files were written" }
}

function Invoke-Revert($Ctx) {
    Require-Closed $Ctx
    Test-WritableOrFail $Ctx -MainOnly:$Ctx.MainOnly

    $lock = Enter-Lock $Ctx
    try {
        $state = $null
        if (Test-Path -LiteralPath $Ctx.StateFile -PathType Leaf) {
            try { $state = Read-Json $Ctx.StateFile } catch { $state = $null }
        }

        $current = Read-Text $Ctx.MainPath
        $mainRestored = $false
        if ((Get-MarkerCount $current $script:Marker) -gt 0) {
            $backup = $null
            if ($null -ne $state) {
                $backup = Get-StateBackupFromState $Ctx $state "main_backup"
            }
            if (-not $backup -or -not (Test-BackupMatches $backup $current $script:MarkerLine)) {
                $backup = Find-MatchingBackup $Ctx $current
            }
            Write-BytesAtomic $Ctx.MainPath ([System.IO.File]::ReadAllBytes($backup))
            $mainRestored = $true
        } elseif ((Get-MarkerCount $current $script:LegacyMarker) -gt 0) {
            $backup = Find-LegacyBackup $Ctx $current
            Write-BytesAtomic $Ctx.MainPath ([System.IO.File]::ReadAllBytes($backup))
            $mainRestored = $true
        }

        $prefsRestored = $false
        $localRestored = $false
        $localSkipped = $false
        if (-not $Ctx.MainOnly) {
            $prefs = Read-Json $Ctx.PrefsPath
            if (Test-PrefsApplied $prefs $Ctx.CssDir) {
                $backup = $null
                if ($null -ne $state) {
                    $backup = Get-StateBackupFromState $Ctx $state "prefs_backup"
                }
                if (-not $backup) {
                    $backup = Get-LatestBackup $Ctx ("Preferences." + (Get-SafeLabel $Ctx.ProfileName))
                }
                if (-not $backup) {
                    Fail "Preferences has vslim changes but no backup exists; refusing a partial revert (use --main-only if that is intended)"
                }
                $null = Read-Json $backup
                Write-BytesAtomic $Ctx.PrefsPath ([System.IO.File]::ReadAllBytes($backup))
                $prefsRestored = $true
            }

            $local = Read-Json $Ctx.LocalStatePath
            if (Test-LocalStateApplied $local) {
                $other = Get-OtherProfileApplied $Ctx
                if ($other) {
                    $localSkipped = $true
                } else {
                    $backup = Get-SharedBackup $Ctx "local_state_backup"
                    if (-not $backup -and $null -ne $state) {
                        $backup = Get-StateBackupFromState $Ctx $state "local_state_backup"
                    }
                    if (-not $backup) {
                        $backup = Get-LatestBackup $Ctx "LocalState"
                    }
                    if (-not $backup) {
                        Fail "Local State has vslim changes but no backup exists; refusing a partial revert (use --main-only if that is intended)"
                    }
                    $null = Read-Json $backup
                    Write-BytesAtomic $Ctx.LocalStatePath ([System.IO.File]::ReadAllBytes($backup))
                    $localRestored = $true
                }
            }
        }
    } finally {
        if ($lock) { $lock.Dispose() }
    }

    if ($Ctx.Purge) {
        if (Test-Path -LiteralPath $Ctx.CssDir -PathType Container) {
            Remove-Item -LiteralPath $Ctx.CssDir -Recurse -Force
        }
        $legacyMods = Join-Path $Ctx.InstallDir "rex-mods"
        if (Test-Path -LiteralPath $legacyMods -PathType Container) {
            Remove-Item -LiteralPath $legacyMods -Recurse -Force
        }
        if (Test-Path -LiteralPath $Ctx.StateDir -PathType Container) {
            Remove-Item -LiteralPath $Ctx.StateDir -Recurse -Force
        }
    }

    Write-Output "revert Vivaldi Slim"
    Write-Output ("  install : " + $Ctx.InstallDir + " (" + $Ctx.Version + ")")
    Write-Output ("  profile : " + $Ctx.ProfileName + " (" + $Ctx.ProfileDir + ")")
    if ($mainRestored) { Write-Output "  main    : restored" } else { Write-Output "  main    : already clean" }
    if (-not $Ctx.MainOnly) {
        if ($prefsRestored) { Write-Output "  prefs   : restored" } else { Write-Output "  prefs   : already clean" }
        if ($localSkipped) {
            Write-Output "  state   : left applied (another profile still uses this browser-wide file)"
        } elseif ($localRestored) {
            Write-Output "  state   : restored"
        } else {
            Write-Output "  state   : already clean"
        }
    }
    if ($Ctx.Purge) { Write-Output "  purge   : removed CSS, legacy rex-mods, and vslim state" }
}

function Add-Check($Checks, [string]$Name, [string]$Status, [string]$Detail, [string]$Fix = "") {
    [void]$Checks.Add([pscustomobject]@{
        name = $Name
        status = $Status
        detail = $Detail
        fix = $Fix
    })
}

function Get-Status($Ctx) {
    $checks = New-Object System.Collections.ArrayList
    $result = [ordered]@{
        tool = $script:Tool
        tool_version = $script:ToolVersion
        ok = $false
    }

    $result["install"] = [ordered]@{
        resources = $Ctx.InstallDir
        version = $Ctx.Version
    }
    Add-Check $checks "install" "pass" ($Ctx.InstallDir + " (" + $Ctx.Version + ")")

    $result["profile"] = [ordered]@{
        name = $Ctx.ProfileName
        directory = $Ctx.ProfileDir
    }
    Add-Check $checks "profile" "pass" ($Ctx.ProfileName + " (" + $Ctx.ProfileDir + ")")

    $running = $false
    try { $running = Test-VivaldiRunning } catch { }
    if ($running) {
        Add-Check $checks "vivaldi-running" "info" "running (close it before apply/revert)"
    } else {
        Add-Check $checks "vivaldi-running" "info" "closed"
    }

    try {
        $text = Read-Text $Ctx.MainPath
        $vslim = Get-MarkerCount $text $script:Marker
        $legacy = Get-MarkerCount $text $script:LegacyMarker
        $result["main"] = [ordered]@{ marker = $vslim; legacy_marker = $legacy }
        if ($vslim -eq 1 -and $legacy -eq 0) {
            $backup = Find-MatchingBackup $Ctx $text
            Add-Check $checks "main-patch" "pass" ("one VSLIM marker; backup " + (Split-Path $backup -Leaf))
        } elseif ($legacy -gt 0) {
            Add-Check $checks "main-patch" "fail" ("legacy VPE marker(s): " + $legacy) "run apply --migrate-legacy"
        } else {
            Add-Check $checks "main-patch" "fail" ("VSLIM marker count: " + $vslim) "run apply"
        }
    } catch {
        Add-Check $checks "main-patch" "fail" $_.Exception.Message "run apply"
    }

    try {
        $prefs = Read-Json $Ctx.PrefsPath
        $v = Get-ObjectOrEmpty $prefs "vivaldi"
        $toolbar = Get-Value (Get-ObjectOrEmpty $v "toolbars") "panel"
        $statusBar = Get-Value (Get-ObjectOrEmpty $v "status_bar") "display"
        $dashboard = Get-Value (Get-ObjectOrEmpty $v "dashboard") "enabled"
        $cssPref = Get-Value (Get-ObjectOrEmpty $v "appearance") "css_ui_mods_directory"
        $elements = Get-Value (Get-ObjectOrEmpty $v "panels") "elements"
        $panels = @()
        if ($null -ne $elements) {
            if ($elements -isnot [System.Array]) {
                Fail "vivaldi.panels.elements is not a list"
            }
            foreach ($entry in $elements) {
                if ($entry -isnot [pscustomobject]) {
                    Fail "vivaldi.panels.elements contains a non-object entry"
                }
                $panels += [string](Get-Value $entry "id")
            }
        }
        $dropped = @($panels | Where-Object { $script:PanelElementsKeep -notcontains $_ })
        $settings = Get-ObjectOrEmpty (Get-ObjectOrEmpty $prefs "extensions") "settings"
        $vpnEntry = Get-ObjectOrEmpty $settings $script:VpnId
        $vpnPresent = ($null -ne $vpnEntry)
        $vpnReasons = @(Get-VpnReasons $vpnEntry)
        $vpnPolicy = Test-VpnPolicyDisabled $prefs
        $vpnDisabled = ($vpnPolicy -or (Test-VpnDisabled $vpnEntry))
        $vpnKept = ($vpnPresent -and -not $vpnDisabled -and (Test-VpnKeptByState $Ctx))
        if (-not $vpnPresent) {
            $vpnDisplay = "absent"
        } elseif ($vpnDisabled) {
            $vpnDisplay = "disabled"
        } elseif ($vpnKept) {
            $vpnDisplay = "enabled(kept)"
        } else {
            $vpnDisplay = "enabled"
        }
        $opts = Get-DebloatOptionsFromState $Ctx
        $hasOpts = ($opts.Count -gt 0)
        $legacy = Test-LegacyDebloatSupported $Ctx.Version
        $perf = Test-PerfDebloatSupported $Ctx.Version
        $debloatOk = $true
        $debloatDetail = New-Object System.Collections.ArrayList

        $feats = Get-ObjectOrEmpty $v "features"
        foreach ($feat in @("mail","calendar","feeds")) {
            $applied = Test-DebloatApplied $hasOpts $opts ("keep_" + $feat)
            $val = Get-Value $feats $feat
            [void]$debloatDetail.Add(($feat + "=" + $val))
            if ($applied -and $val -ne $false) { $debloatOk = $false }
        }
        $applied = Test-DebloatApplied $hasOpts $opts "keep_translate"
        $trVal = Get-Value (Get-ObjectOrEmpty $v "translate") "enabled"
        [void]$debloatDetail.Add(("translate=" + $trVal))
        if ($applied -and $trVal -ne $false) { $debloatOk = $false }

        $applied = Test-DebloatApplied $hasOpts $opts "keep_suggestions"
        $addrSug = Get-Value (Get-ObjectOrEmpty (Get-ObjectOrEmpty $v "address_bar") "search") "suggest_enabled"
        $topSug = Get-Value (Get-ObjectOrEmpty $prefs "search") "suggest_enabled"
        [void]$debloatDetail.Add(("suggest=" + $addrSug + "/" + $topSug))
        if ($applied -and (-not ($addrSug -eq $false -and $topSug -eq $false))) { $debloatOk = $false }

        # 8.2-only legacy prefs (removed in 8.3).
        $bgVal = Get-Value (Get-ObjectOrEmpty $prefs "background_mode") "enabled"
        $promoVal = Get-Value (Get-ObjectOrEmpty $prefs "browser") "promotions_enabled"
        $prefVal = Get-Value (Get-ObjectOrEmpty $prefs "preloading") "prefetch_with_service_worker_enabled"
        $swVal = Get-Value (Get-ObjectOrEmpty $prefs "worker") "service_worker_auto_preload_enabled"
        if ($legacy) {
            foreach ($item in @(
                @("keep_background", "bg", $bgVal),
                @("keep_promotions", "promos", $promoVal),
                @("keep_prefetch", "prefetch", $prefVal),
                @("keep_sw_preload", "swpreload", $swVal)
            )) {
                $applied = Test-DebloatApplied $hasOpts $opts $item[0]
                [void]$debloatDetail.Add(($item[1] + "=" + $item[2]))
                if ($applied -and $item[2] -ne $false) { $debloatOk = $false }
            }
        } else {
            [void]$debloatDetail.Add("bg=n/a promos=n/a prefetch=n/a swpreload=n/a")
        }

        # Opt-in 8.3+ performance tuning lives in Local State (the 1.0.5
        # Preferences copy is ignored by Vivaldi).
        $localForTuning = Read-Json $Ctx.LocalStatePath
        $tuning = Get-ObjectOrEmpty $localForTuning "performance_tuning"
        $heMode = Get-ObjectOrEmpty $tuning "high_efficiency_mode"
        $heState = Get-Value $heMode "state"
        $heAggr = Get-Value $heMode "aggressiveness"
        $bsState = Get-Value (Get-ObjectOrEmpty $tuning "battery_saver_mode") "state"
        $optHighEffAggr = ($hasOpts -and $opts.ContainsKey("high_efficiency_aggressive") -and $opts["high_efficiency_aggressive"])
        $optHighEff = (
            ($hasOpts -and $opts.ContainsKey("high_efficiency") -and $opts["high_efficiency"]) -or
            $optHighEffAggr
        )
        $optBatterySaver = ($hasOpts -and $opts.ContainsKey("battery_saver") -and $opts["battery_saver"])
        if ($optHighEff -and $perf) {
            $expectedAggr = $script:MemorySaverBalanced
            if ($optHighEffAggr) { $expectedAggr = $script:MemorySaverMaximum }
            if ($heState -ne $script:MemorySaverStateOn -or $heAggr -ne $expectedAggr) {
                $debloatOk = $false
            }
        }
        if ($optBatterySaver -and $perf -and $bsState -ne $script:BatterySaverState) { $debloatOk = $false }
        if ($optHighEff) { [void]$debloatDetail.Add("higheff=" + $heState + "/" + $heAggr) }
        if ($optBatterySaver) { [void]$debloatDetail.Add("batterysaver=" + $bsState) }

        $extSettings2 = Get-ObjectOrEmpty (Get-ObjectOrEmpty $prefs "extensions") "settings"
        $pipEntry = Get-ObjectOrEmpty $extSettings2 $script:PipExtensionId
        $tsEntry = Get-ObjectOrEmpty $extSettings2 $script:ThemeStoreExtensionId
        $pipDisabled = $false
        if ($null -ne $pipEntry -and $pipEntry -is [pscustomobject]) { $pipDisabled = Test-VpnDisabled $pipEntry }
        $tsDisabled = $false
        if ($null -ne $tsEntry -and $tsEntry -is [pscustomobject]) { $tsDisabled = Test-VpnDisabled $tsEntry }
        if ($hasOpts -and $opts.ContainsKey("disable_pip") -and $opts["disable_pip"]) {
            $optDisablePip = $true
        } else {
            $optDisablePip = $false
        }
        if ($hasOpts -and $opts.ContainsKey("disable_theme_store") -and $opts["disable_theme_store"]) {
            $optDisableThemeStore = $true
        } else {
            $optDisableThemeStore = $false
        }
        # PiP and Theme Store are Chromium component extensions. Vivaldi clears
        # user-disable reasons from component extensions on each launch, so a
        # recorded --disable-pip / --disable-theme-store request is best-effort
        # and must not fail status when the extension is enabled again.
        $componentBestEffort = "best-effort (component; Vivaldi re-enables on launch)"
        if ($null -eq $pipEntry) {
            $pipState = "absent"
        } elseif ($pipDisabled) {
            $pipState = "disabled"
        } elseif ($optDisablePip) {
            $pipState = $componentBestEffort
        } else {
            $pipState = "present"
        }
        if ($null -eq $tsEntry) {
            $tsState = "absent"
        } elseif ($tsDisabled) {
            $tsState = "disabled"
        } elseif ($optDisableThemeStore) {
            $tsState = $componentBestEffort
        } else {
            $tsState = "present"
        }
        [void]$debloatDetail.Add("pip=" + $pipState)
        [void]$debloatDetail.Add("themestore=" + $tsState)

        $result["prefs"] = [ordered]@{
            toolbar = $toolbar
            status_bar = $statusBar
            dashboard = $dashboard
            css_dir = $cssPref
            panels = @($panels)
            vpn_present = $vpnPresent
            vpn_disabled = $vpnDisabled
            vpn_policy_disabled = $vpnPolicy
            vpn_reasons = @($vpnReasons)
            debloat = [ordered]@{
                mail = (Get-Value $feats "mail")
                calendar = (Get-Value $feats "calendar")
                feeds = (Get-Value $feats "feeds")
                translate = $trVal
                background = $bgVal
                promotions = $promoVal
                suggest = $addrSug
                prefetch = $prefVal
                sw_preload = $swVal
                high_efficiency = $heState
                high_efficiency_aggressiveness = $heAggr
                battery_saver = $bsState
                pip_disabled = $pipDisabled
                theme_store_disabled = $tsDisabled
            }
        }
        $prefsOk = (
            (Test-ArrayEqual $toolbar $script:PanelToolbarKeep) -and
            (Test-StatusBarHidden $statusBar) -and
            ($dashboard -eq $false) -and
            ([string]$cssPref -eq $Ctx.CssDir) -and
            (@($dropped).Count -eq 0) -and
            (-not $vpnPresent -or $vpnDisabled -or $vpnKept) -and
            $debloatOk
        )
        if ($prefsOk) {
            Add-Check $checks "prefs" "pass" (
                "toolbar=" + ($toolbar -join ",") +
                " status=" + $statusBar +
                " dashboard=" + $dashboard +
                " css=" + $cssPref +
                " vpn=" + $vpnDisplay
            )
        } else {
            Add-Check $checks "prefs" "fail" (
                "toolbar=" + ($toolbar -join ",") +
                " status=" + $statusBar +
                " dashboard=" + $dashboard +
                " css=" + $cssPref +
                " vpn=" + $vpnDisplay
            ) "run apply"
        }
        Add-Check $checks "debloat" ($(if ($debloatOk) { "pass" } else { "fail" })) ($debloatDetail -join " ") "run apply"
    } catch {
        Add-Check $checks "prefs" "fail" $_.Exception.Message "run apply"
    }

    try {
        $local = Read-Json $Ctx.LocalStatePath
        $uma = Get-Value (Get-ObjectOrEmpty $local "user_experience_metrics") "reporting_enabled"
        $ukm = Get-Value (Get-ObjectOrEmpty $local "url_keyed_anonymized_data_collection") "enabled"
        $crash = Get-Value (Get-ObjectOrEmpty $local "vivaldi") "CrashReportingConsentGranted"
        $labs = Get-Value (Get-ObjectOrEmpty $local "browser") "enabled_labs_experiments"
        $stats = Get-ObjectOrEmpty (Get-ObjectOrEmpty $local "vivaldi") "stats"
        $result["telemetry"] = [ordered]@{ uma = $uma; ukm = $ukm; crash = $crash }
        $result["vivaldi_stats"] = [ordered]@{
            present = ($null -ne $stats)
            pings_since_last_month = (Get-Value $stats "pings_since_last_month")
            unique_user_id_present = [bool](Get-Value (Get-ObjectOrEmpty $local "vivaldi") "unique_user_id")
        }
        $telemetryOk = (
            ($uma -eq $false) -and
            ($ukm -eq $false) -and
            ($crash -eq $false) -and
            (@($labs) -contains $script:CssExperiment)
        )
        if ($telemetryOk) {
            Add-Check $checks "telemetry" "pass" (
                "UMA=" + $uma + " UKM=" + $ukm + " crash=" + $crash + " css-experiment=True"
            )
        } else {
            Add-Check $checks "telemetry" "fail" (
                "UMA=" + $uma + " UKM=" + $ukm + " crash=" + $crash +
                " css-experiment=" + (@($labs) -contains $script:CssExperiment)
            ) "run apply"
        }
        Add-Check $checks "vivaldi-stats" "info" "not disabled in safe mode (shares update.vivaldi.com with the updater)" "blocking update.vivaldi.com would break updates; not supported by vslim"
    } catch {
        Add-Check $checks "telemetry" "fail" $_.Exception.Message "run apply"
    }

    $cssFile = Join-Path $Ctx.CssDir "hide-decoration.css"
    if (Test-Path -LiteralPath $cssFile -PathType Leaf) {
        Add-Check $checks "css" "pass" $cssFile
    } else {
        Add-Check $checks "css" "fail" ("missing " + $cssFile) "run apply"
    }

    if (Test-Path -LiteralPath $Ctx.StateFile -PathType Leaf) {
        $missing = New-Object System.Collections.ArrayList
        if (-not (Get-StateBackup $Ctx "main_backup")) {
            [void]$missing.Add("main.html")
        }
        if (-not (Get-StateBackup $Ctx "prefs_backup")) {
            [void]$missing.Add("Preferences")
        }
        if (-not (Get-SharedBackup $Ctx "local_state_backup") -and -not (Get-StateBackup $Ctx "local_state_backup")) {
            [void]$missing.Add("Local State")
        }
        if ($missing.Count -gt 0) {
            Add-Check $checks "backups" "fail" ("missing or invalid: " + ($missing -join ", ")) "run apply; if main.html is already patched without a backup, restore Vivaldi first"
        } else {
            Add-Check $checks "backups" "pass" "main.html, Preferences, Local State"
        }
    }

    if (Test-Path -LiteralPath $Ctx.StateFile -PathType Leaf) {
        try {
            $state = Read-Json $Ctx.StateFile
            $result["state"] = $state
            $stateVersion = Get-Value $state "installed_version"
            $stateMainSha = Get-Value $state "main_sha256"
            if ($stateVersion -ne $Ctx.Version) {
                Add-Check $checks "state" "fail" (
                    "state version " + $stateVersion + " != install " + $Ctx.Version
                ) "run apply to repair after the update"
            } elseif ($stateMainSha -and $stateMainSha -ne (Get-Sha256 $Ctx.MainPath)) {
                Add-Check $checks "state" "fail" "main.html changed since the last apply" "run apply to re-check and repair"
            } else {
                Add-Check $checks "state" "pass" ("version " + $Ctx.Version)
            }
        } catch {
            Add-Check $checks "state" "fail" $_.Exception.Message "run apply"
        }
    } else {
        Add-Check $checks "state" "info" ("no state file yet (" + (Split-Path $Ctx.StateFile -Leaf) + ")") "run apply"
    }

    $failed = @($checks | Where-Object { $_.status -eq "fail" }).Count -gt 0
    $result["ok"] = -not $failed
    $result["checks"] = $checks
    return $result
}

function Write-Status($Result, [bool]$Doctor, [bool]$JsonOutput) {
    if ($JsonOutput) {
        $Result | ConvertTo-Json -Depth 20
        return
    }
    $title = "status"
    if ($Doctor) { $title = "doctor" }
    Write-Output ("vslim " + $script:ToolVersion + " - " + $title)
    if ($Result["install"]) {
        Write-Output ("install: " + $Result["install"].resources + " (" + $Result["install"].version + ")")
    }
    if ($Result["profile"]) {
        Write-Output ("profile: " + $Result["profile"].name + " (" + $Result["profile"].directory + ")")
    }
    foreach ($check in $Result["checks"]) {
        $label = "INFO"
        if ($check.status -eq "pass") { $label = "OK" }
        if ($check.status -eq "fail") { $label = "FAIL" }
        Write-Output ("[" + $label + "] " + $check.name + ": " + $check.detail)
        if ($Doctor -and $check.status -eq "fail" -and $check.fix) {
            Write-Output ("       fix: " + $check.fix)
        }
    }
    if ($Result["ok"]) {
        Write-Output "result: applied and healthy"
    } else {
        Write-Output "result: repair needed (run apply)"
    }
}

function Assert-SelfTest([bool]$Condition, [string]$Message) {
    if (-not $Condition) { Fail ("SELFTEST: " + $Message) }
}

function Invoke-SelfTest {
    $root = Join-Path ([System.IO.Path]::GetTempPath()) ("vslim-selftest-" + [guid]::NewGuid().ToString("N"))
    try {
        $install = Join-Path $root "opt\vivaldi\resources\vivaldi"
        $profile = Join-Path $root "config\vivaldi\Default"
        $userData = Split-Path $profile -Parent
        $state = Join-Path $root "state"
        New-Item -ItemType Directory -Force -Path $install | Out-Null
        New-Item -ItemType Directory -Force -Path $profile | Out-Null
        New-Item -ItemType Directory -Force -Path (Join-Path $profile ("Extensions\" + $script:VpnId + "\1.3.6")) | Out-Null

        $mainText = @'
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
'@
        $prefsText = @'
{
  "extensions": {
    "settings": {
      "jplgfhpmjnbigmhklmmbgecoobifkmpa": {
        "state": 1
      },
      "jffbochibkahlbbmanpmndnhmeliecah": {
        "disable_reasons": []
      },
      "lglfeioladcfajpjdnghbfgohdihdnfl": {
        "path": "lglfeioladcfajpjdnghbfgohdihdnfl/1.0"
      }
    }
  },
  "unrelated": {
    "keep": true
  },
  "vivaldi": {
    "appearance": {
      "css_ui_mods_directory": "C:\\old"
    },
    "dashboard": {
      "enabled": true
    },
    "panels": {
      "elements": [
        {"id": "PanelBookmarks"},
        {"id": "PanelMail"},
        {"id": "WEBPANEL_abc"},
        {"id": "PanelDownloads"},
        {"id": "PanelTranslate"},
        {"id": "PanelReadingList"},
        {"id": "PanelSession"},
        {"id": "PanelWindow"}
      ]
    },
    "status_bar": {
      "display": "on"
    },
    "toolbars": {
      "panel": ["PanelDownloads", "Divider", "PanelMail", "FlexibleSpacer"]
    }
  }
}
'@
        $localText = @'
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
'@
        Write-TextAtomic (Join-Path $install "main.html") $mainText
        Write-TextAtomic (Join-Path $install "version") ("8.2.4133.47`r`n")
        Write-TextAtomic (Join-Path $profile "Preferences") $prefsText
        Write-TextAtomic (Join-Path $userData "Local State") $localText

        $ctx = @{
            InstallDir = $install
            Version = "8.2.4133.47"
            InstallRoot = (Split-Path (Split-Path (Split-Path (Split-Path $install -Parent) -Parent) -Parent) -Parent)
            ProfileName = "Default"
            ProfileDir = $profile
            UserData = $userData
            MainPath = (Join-Path $install "main.html")
            PrefsPath = (Join-Path $profile "Preferences")
            LocalStatePath = (Join-Path $userData "Local State")
            StateDir = $state
            BackupsDir = (Join-Path $state "backups")
            StateFile = (Join-Path $state "state.json")
            CssDir = (Join-Path $state "css")
            DryRun = $false
            AssumeClosed = $true
            MigrateLegacy = $false
            KeepVpn = $false
            PurgeVpn = $false
            Purge = $false
            MainOnly = $false
            KeepDebloat = $false
            KeepMail = $false
            KeepCalendar = $false
            KeepFeeds = $false
            KeepTranslate = $false
            KeepBackground = $false
            KeepPromotions = $false
            KeepSuggestions = $false
            KeepPrefetch = $false
            KeepSwPreload = $false
            Debloat = $false
            DisablePip = $false
            DisableThemeStore = $false
            DropExtraPanels = $false
            HighEfficiency = $false
            HighEfficiencyAggressive = $false
            BatterySaver = $false
        }

        Assert-SelfTest ((Test-LegacyDebloatSupported "8.2.4133.47") -and -not (Test-LegacyDebloatSupported "8.3.4191.59")) "legacy debloat version gate"
        Assert-SelfTest ((Test-PerfDebloatSupported "8.3.4191.59") -and -not (Test-PerfDebloatSupported "8.2.4133.47")) "perf debloat version gate"

        $mainHash = Get-Sha256 $ctx.MainPath
        $prefsHash = Get-Sha256 $ctx.PrefsPath
        $localHash = Get-Sha256 $ctx.LocalStatePath

        $applyOutput = @(Invoke-Apply $ctx)
        Assert-SelfTest ($applyOutput -contains "apply Vivaldi Slim") "apply prints its summary"
        Assert-SelfTest ((Get-MarkerCount (Read-Text $ctx.MainPath) $script:Marker) -eq 1) "apply marker"
        Assert-SelfTest ((Get-ScriptCount (Read-Text $ctx.MainPath)) -eq 2) "apply script count"
        Assert-SelfTest (Test-PrefsApplied (Read-Json $ctx.PrefsPath) $ctx.CssDir) "prefs applied"
        Assert-SelfTest (Test-VpnPolicyDisabled (Read-Json $ctx.PrefsPath)) "apply turns the VPN policy off"
        Assert-SelfTest ($applyOutput -contains "  vpn     : present=True disabled=True removed=False") "apply summary reports the VPN disabled"
        Assert-SelfTest (Test-LocalStateApplied (Read-Json $ctx.LocalStatePath)) "telemetry applied"
        Assert-SelfTest (Test-Path -LiteralPath (Join-Path $ctx.CssDir "hide-decoration.css") -PathType Leaf) "css copied"
        $status = Get-Status $ctx
        Assert-SelfTest ([bool]$status["ok"]) "status healthy"
        $debloatCheck = @($status["checks"] | Where-Object { $_.name -eq "debloat" })[0]
        Assert-SelfTest ($debloatCheck.detail.Contains("pip=present")) "status reports untouched PiP as present"
        $prefsApplied = Read-Json $ctx.PrefsPath
        $vApplied = Get-ObjectOrEmpty $prefsApplied "vivaldi"
        Assert-SelfTest ((Get-Value (Get-ObjectOrEmpty $vApplied "features") "mail") -eq $false) "debloat mail"
        Assert-SelfTest ((Get-Value (Get-ObjectOrEmpty $vApplied "features") "calendar") -eq $false) "debloat calendar"
        Assert-SelfTest ((Get-Value (Get-ObjectOrEmpty $vApplied "features") "feeds") -eq $false) "debloat feeds"
        Assert-SelfTest ((Get-Value (Get-ObjectOrEmpty $vApplied "translate") "enabled") -eq $false) "debloat translate"
        Assert-SelfTest ((Get-Value (Get-ObjectOrEmpty $prefsApplied "background_mode") "enabled") -eq $false) "8.2 background debloat"
        Assert-SelfTest ((Get-Value (Get-ObjectOrEmpty $prefsApplied "browser") "promotions_enabled") -eq $false) "8.2 promotions debloat"
        Assert-SelfTest ((Get-Value (Get-ObjectOrEmpty $prefsApplied "search") "suggest_enabled") -eq $false) "chromium search suggestions debloat"
        Assert-SelfTest ((Get-Value (Get-ObjectOrEmpty $prefsApplied "preloading") "prefetch_with_service_worker_enabled") -eq $false) "8.2 prefetch debloat"
        Assert-SelfTest ((Get-Value (Get-ObjectOrEmpty $prefsApplied "worker") "service_worker_auto_preload_enabled") -eq $false) "8.2 service worker preload debloat"

        # An older state file without debloat_options must not fail status.
        $stateOld = Read-Json $ctx.StateFile
        $stateOld.PSObject.Properties.Remove("debloat_options")
        Write-Json $ctx.StateFile $stateOld
        $statusOld = Get-Status $ctx
        Assert-SelfTest ([bool]$statusOld["ok"]) "status accepts a state without debloat_options"
        $null = Invoke-Apply $ctx

        $prefsAppliedHash = Get-Sha256 $ctx.PrefsPath
        $null = Invoke-Apply $ctx
        Assert-SelfTest ((Get-Sha256 $ctx.PrefsPath) -eq $prefsAppliedHash) "second apply is idempotent"
        Assert-SelfTest ((Get-MarkerCount (Read-Text $ctx.MainPath) $script:Marker) -eq 1) "second apply marker"

        $prefs = Read-Json $ctx.PrefsPath
        $vpn = Get-ObjectOrEmpty (Get-ObjectOrEmpty $prefs "extensions") "settings"
        $vpn = Get-ObjectOrEmpty $vpn $script:VpnId
        $vpn.PSObject.Properties.Remove("disable_reasons")
        Set-Value $vpn "state" 0
        $v = Ensure-Object $prefs "vivaldi"
        Set-Value (Ensure-Object $v "policy") $script:VpnPolicyKey $true
        Write-Json $ctx.PrefsPath $prefs
        $status = Get-Status $ctx
        Assert-SelfTest (-not [bool]$status["ok"]) "status detects a legacy state-only VPN entry"
        $null = Invoke-Apply $ctx
        $status = Get-Status $ctx
        Assert-SelfTest ([bool]$status["ok"]) "status healthy after VPN repair"
        $prefs = Read-Json $ctx.PrefsPath
        $vpn = Get-ObjectOrEmpty (Get-ObjectOrEmpty $prefs "extensions") "settings"
        $vpn = Get-ObjectOrEmpty $vpn $script:VpnId
        Assert-SelfTest (
            (Test-VpnDisabled $vpn) -and
            ($null -eq $vpn.PSObject.Properties["state"]) -and
            (Test-VpnPolicyDisabled $prefs)
        ) "VPN uses disable_reasons and the policy switch"

        # Vivaldi may drop the reasons or replace them with
        # DISABLE_BLOCKED_BY_POLICY; the policy switch alone must still count.
        $prefs = Read-Json $ctx.PrefsPath
        $vpn = Get-ObjectOrEmpty (Get-ObjectOrEmpty $prefs "extensions") "settings"
        $vpn = Get-ObjectOrEmpty $vpn $script:VpnId
        $vpn.PSObject.Properties.Remove("disable_reasons")
        Write-Json $ctx.PrefsPath $prefs
        $status = Get-Status $ctx
        Assert-SelfTest ([bool]$status["ok"]) "status accepts policy-off without disable_reasons"

        # --keep-vpn after a disabling apply hands the VPN back.
        $ctx.KeepVpn = $true
        $null = Invoke-Apply $ctx
        $ctx.KeepVpn = $false
        $prefs = Read-Json $ctx.PrefsPath
        $vpn = Get-ObjectOrEmpty (Get-ObjectOrEmpty $prefs "extensions") "settings"
        $vpn = Get-ObjectOrEmpty $vpn $script:VpnId
        Assert-SelfTest (
            (-not (Test-VpnDisabledByPrefs $prefs)) -and
            ($null -eq $vpn.PSObject.Properties["disable_reasons"])
        ) "keep-vpn restores the vpn"
        $null = Invoke-Apply $ctx

        $prefs = Read-Json $ctx.PrefsPath
        $v = Ensure-Object $prefs "vivaldi"
        Set-Value (Ensure-Object $v "status_bar") "display" "on"
        Write-Json $ctx.PrefsPath $prefs
        $backupBefore = Get-Value (Read-Json $ctx.StateFile) "prefs_backup"
        $null = Invoke-Apply $ctx
        $prefs = Read-Json $ctx.PrefsPath
        $statusValue = Get-Value (Get-ObjectOrEmpty (Get-ObjectOrEmpty $prefs "vivaldi") "status_bar") "display"
        Assert-SelfTest (Test-StatusBarHidden $statusValue) "drift repaired"
        $backupAfter = Get-Value (Read-Json $ctx.StateFile) "prefs_backup"
        Assert-SelfTest ($backupBefore -eq $backupAfter) "original backup reused"

        $null = Invoke-Revert $ctx
        Assert-SelfTest ((Get-Sha256 $ctx.MainPath) -eq $mainHash) "main restored"
        Assert-SelfTest ((Get-Sha256 $ctx.PrefsPath) -eq $prefsHash) "prefs restored"
        Assert-SelfTest ((Get-Sha256 $ctx.LocalStatePath) -eq $localHash) "local state restored"

        # 8.3: legacy prefs skipped; opt-in performance tuning and Tier 2 debloat.
        Remove-Item -LiteralPath $ctx.StateDir -Recurse -Force
        $ctx.Version = "8.3.4191.59"
        $ctx.Debloat = $true
        $ctx.HighEfficiency = $true
        $ctx.HighEfficiencyAggressive = $true
        $ctx.BatterySaver = $true
        $null = Invoke-Apply $ctx
        $prefs83 = Read-Json $ctx.PrefsPath
        $v83 = Get-ObjectOrEmpty $prefs83 "vivaldi"
        $local83 = Read-Json $ctx.LocalStatePath
        $tuning83 = Get-ObjectOrEmpty $local83 "performance_tuning"
        Assert-SelfTest ($null -eq (Get-ObjectOrEmpty $prefs83 "background_mode")) "8.3 skips legacy background pref"
        Assert-SelfTest ($null -eq (Get-ObjectOrEmpty $prefs83 "browser")) "8.3 skips legacy promotions pref"
        Assert-SelfTest ($null -eq (Get-ObjectOrEmpty $prefs83 "preloading")) "8.3 skips legacy prefetch pref"
        Assert-SelfTest ($null -eq (Get-ObjectOrEmpty $prefs83 "worker")) "8.3 skips legacy service worker pref"
        Assert-SelfTest ($null -eq (Get-ObjectOrEmpty $prefs83 "performance_tuning")) "8.3 tuning not written to Preferences"
        Assert-SelfTest ((Get-Value (Get-ObjectOrEmpty $tuning83 "high_efficiency_mode") "state") -eq 2) "8.3 high efficiency state"
        Assert-SelfTest ((Get-Value (Get-ObjectOrEmpty $tuning83 "high_efficiency_mode") "aggressiveness") -eq 2) "8.3 high efficiency aggressive"
        Assert-SelfTest ((Get-Value (Get-ObjectOrEmpty $tuning83 "battery_saver_mode") "state") -eq 1) "8.3 battery saver state"
        Assert-SelfTest ((Get-Value (Get-ObjectOrEmpty $v83 "features") "mail") -eq $false) "8.3 mail debloat"
        $ext83 = Get-ObjectOrEmpty (Get-ObjectOrEmpty $prefs83 "extensions") "settings"
        Assert-SelfTest (Test-VpnDisabled (Get-ObjectOrEmpty $ext83 $script:PipExtensionId)) "8.3 PiP disabled"
        Assert-SelfTest (Test-VpnDisabled (Get-ObjectOrEmpty $ext83 $script:ThemeStoreExtensionId)) "8.3 Theme Store disabled"
        $status83 = Get-Status $ctx
        Assert-SelfTest ([bool]$status83["ok"]) "8.3 status healthy"
        Assert-SelfTest (([int]$status83["prefs"]["debloat"]["high_efficiency"]) -eq 2) "8.3 status reports high efficiency"
        Assert-SelfTest (([int]$status83["prefs"]["debloat"]["high_efficiency_aggressiveness"]) -eq 2) "8.3 status reports high efficiency aggressiveness"
        $debloatCheck83 = @($status83["checks"] | Where-Object { $_.name -eq "debloat" })[0]
        Assert-SelfTest ($debloatCheck83.detail.Contains("pip=disabled")) "8.3 status reports PiP disabled"
        Assert-SelfTest ($debloatCheck83.detail.Contains("themestore=disabled")) "8.3 status reports Theme Store disabled"

        # Vivaldi clears user-disable reasons for component extensions on each
        # launch; status must report best-effort instead of failing.
        $pip83 = Get-ObjectOrEmpty $ext83 $script:PipExtensionId
        $ts83 = Get-ObjectOrEmpty $ext83 $script:ThemeStoreExtensionId
        $pip83.PSObject.Properties.Remove("disable_reasons")
        $ts83.PSObject.Properties.Remove("disable_reasons")
        Write-Json $ctx.PrefsPath $prefs83
        $status83Best = Get-Status $ctx
        Assert-SelfTest ([bool]$status83Best["ok"]) "status passes when component extensions are re-enabled"
        Assert-SelfTest (-not [bool]$status83Best["prefs"]["debloat"]["pip_disabled"]) "status reports PiP enabled again"
        Assert-SelfTest (-not [bool]$status83Best["prefs"]["debloat"]["theme_store_disabled"]) "status reports Theme Store enabled again"
        $debloatBest = @($status83Best["checks"] | Where-Object { $_.name -eq "debloat" })[0]
        Assert-SelfTest ($debloatBest.detail.Contains("pip=best-effort (component; Vivaldi re-enables on launch)")) "PiP status is best-effort"
        Assert-SelfTest ($debloatBest.detail.Contains("themestore=best-effort (component; Vivaldi re-enables on launch)")) "Theme Store status is best-effort"

        # Status must read Local State, not a stale 1.0.5 Preferences copy.
        $staleTuning = New-Object psobject
        $staleMode = New-Object psobject
        Set-Value $staleMode "state" 1
        Set-Value $staleTuning "high_efficiency_mode" $staleMode
        Set-Value $prefs83 "performance_tuning" $staleTuning
        Write-Json $ctx.PrefsPath $prefs83
        $localWithoutTuning = Read-Json $ctx.LocalStatePath
        $localWithoutTuning.PSObject.Properties.Remove("performance_tuning")
        Write-Json $ctx.LocalStatePath $localWithoutTuning
        $statusStale = Get-Status $ctx
        Assert-SelfTest (-not [bool]$statusStale["ok"]) "status fails when tuning is only in Preferences"
        $null = Invoke-Apply $ctx
        $statusRepaired = Get-Status $ctx
        Assert-SelfTest ([bool]$statusRepaired["ok"]) "status healthy after Local State tuning repaired"
        $prefsRepaired = Read-Json $ctx.PrefsPath
        $staleAfter = Get-ObjectOrEmpty (Get-ObjectOrEmpty $prefsRepaired "performance_tuning") "high_efficiency_mode"
        Assert-SelfTest ((Get-Value $staleAfter "state") -eq 1) "stale Preferences tuning is left untouched"

        # Switching back to plain --high-efficiency resets Balanced aggressiveness.
        $ctx.HighEfficiencyAggressive = $false
        $null = Invoke-Apply $ctx
        $localBalanced = Read-Json $ctx.LocalStatePath
        $tuningBalanced = Get-ObjectOrEmpty $localBalanced "performance_tuning"
        Assert-SelfTest ((Get-Value (Get-ObjectOrEmpty $tuningBalanced "high_efficiency_mode") "state") -eq 2) "balanced high efficiency state"
        Assert-SelfTest ((Get-Value (Get-ObjectOrEmpty $tuningBalanced "high_efficiency_mode") "aggressiveness") -eq 1) "balanced high efficiency aggressiveness"
        $null = Invoke-Revert $ctx
        Assert-SelfTest ((Get-Sha256 $ctx.MainPath) -eq $mainHash) "8.3 main restored"
        Assert-SelfTest ((Get-Sha256 $ctx.PrefsPath) -eq $prefsHash) "8.3 prefs restored"
        Assert-SelfTest ((Get-Sha256 $ctx.LocalStatePath) -eq $localHash) "8.3 local state restored"

        Remove-Item -LiteralPath $ctx.StateDir -Recurse -Force
        $ctx.DryRun = $true
        $before = Get-Sha256 $ctx.MainPath
        $null = Invoke-Apply $ctx
        Assert-SelfTest ((Get-Sha256 $ctx.MainPath) -eq $before) "dry-run main unchanged"
        Assert-SelfTest (-not (Test-Path -LiteralPath $ctx.StateFile)) "dry-run writes no state"
        $ctx.DryRun = $false

        Write-Output "SELFTEST OK"
    } finally {
        if (Test-Path -LiteralPath $root) {
            Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

function Show-Help {
    $help = @'
vslim - portable Vivaldi slimmer and telemetry switch

Usage:
  .\vslim.cmd apply   [--profile NAME] [--dry-run] [--migrate-legacy]
                    [--keep-vpn | --purge-vpn]
                    [--keep-debloat]
                    [--keep-mail] [--keep-calendar] [--keep-feeds]
                    [--keep-translate] [--keep-background]
                    [--keep-promotions] [--keep-suggestions]
                    [--keep-prefetch] [--keep-sw-preload]
                    [--debloat] [--disable-pip] [--disable-theme-store]
                    [--drop-extra-panels]
                    [--high-efficiency] [--high-efficiency-aggressive]
                    [--battery-saver]
  .\vslim.cmd revert  [--profile NAME] [--main-only] [--purge]
  .\vslim.cmd status  [--profile NAME] [--json]
  .\vslim.cmd doctor  [--profile NAME] [--json]

Options:
  --profile NAME      Vivaldi profile directory name (default: Default)
  --install-dir PATH  resources\vivaldi folder (auto-detected by default)
  --profile-dir PATH  explicit profile directory (contains Preferences)
  --state-dir PATH    state/backup directory (default: %LOCALAPPDATA%\VivaldiSlim)
  --css-dir PATH      CSS mod directory (default: <state>\css)
  --vivaldi-version V override the detected version
  --dry-run           apply only: check and print the plan, write nothing
  --migrate-legacy    apply only: rewrite a legacy VPE marker
  --keep-vpn          apply only: leave the Proton VPN extension enabled
  --purge-vpn         apply only: delete the Proton VPN extension files
  --keep-debloat      keep all Tier 1 debloat prefs (mail, calendar, feeds,
                      translate, suggestions, background, promotions,
                      prefetch, sw-preload)
  --keep-mail         keep the Mail feature enabled
  --keep-calendar     keep the Calendar feature enabled
  --keep-feeds        keep the Feeds feature enabled
  --keep-translate    keep Translate enabled and its panel
  --keep-background   keep background mode (Vivaldi 8.2)
  --keep-promotions   keep browser promotions (Vivaldi 8.2)
  --keep-suggestions  keep search suggestions
  --keep-prefetch     keep service-worker prefetch (Vivaldi 8.2)
  --keep-sw-preload   keep service-worker preload (Vivaldi 8.2)
  --debloat           Tier 2: disable PiP and Theme Store (best-effort until
                      the next Vivaldi launch), and drop extra panels
  --disable-pip       disable the Picture-in-Picture component extension until
                      the next Vivaldi launch (Vivaldi re-enables component
                      extensions on launch)
  --disable-theme-store disable the Theme Store component extension until the
                      next Vivaldi launch (Vivaldi re-enables component
                      extensions on launch)
  --drop-extra-panels drop Reading List, Session, and Window panels
  --high-efficiency   enable Memory Saver Balanced Savings in Local State (8.3+)
  --high-efficiency-aggressive enable Memory Saver Maximum Savings (implies --high-efficiency; 8.3+)
  --battery-saver     enable Energy Saver at 20% battery or lower in Local State (8.3+)
  --main-only         revert only: restore main.html, leave preferences
  --purge             revert only: remove CSS, legacy rex-mods, and state
  --json              status/doctor: machine-readable output
  --self-test         run the built-in fixture test
  --help              show this help
  --version           print the tool version

Safe mode: UMA, UKM, and crash reporting are disabled; Proton VPN is
disabled (not deleted unless --purge-vpn). Tier 1 debloat prefs are on by
default (opt out with --keep-* or --keep-debloat). Vivaldi's own
user-counting ping is left enabled because it shares update.vivaldi.com
with the updater.

Close Vivaldi before apply or revert. An install under Program Files needs
an elevated prompt.
'@
    Write-Output $help
}

try {
    if ($ShowVersion) {
        Write-Output ("vslim " + $script:ToolVersion)
        exit 0
    }
    if ($SelfTest) {
        Invoke-SelfTest
        exit 0
    }
    if ($Help -or -not $Command) {
        Show-Help
        exit 0
    }

    if ($KeepVpn -and $PurgeVpn) {
        Fail "--keep-vpn and --purge-vpn cannot be combined"
    }
    if ($DryRun -and $Command -ne "apply") {
        Fail "--dry-run is only supported for apply"
    }
    if ($Command -ne "apply" -and ($PurgeVpn -or $KeepVpn -or $MigrateLegacy)) {
        Fail "--purge-vpn, --keep-vpn, and --migrate-legacy only apply to the apply command"
    }
    if ($Command -ne "apply" -and ($KeepDebloat -or $KeepMail -or $KeepCalendar -or $KeepFeeds -or $KeepTranslate -or $KeepBackground -or $KeepPromotions -or $KeepSuggestions -or $KeepPrefetch -or $KeepSwPreload -or $Debloat -or $DisablePip -or $DisableThemeStore -or $DropExtraPanels -or $HighEfficiency -or $HighEfficiencyAggressive -or $BatterySaver)) {
        Fail "debloat flags only apply to the apply command"
    }
    if ($Command -ne "revert" -and ($Purge -or $MainOnly)) {
        Fail "--purge and --main-only only apply to the revert command"
    }
    if (@("apply", "revert", "status", "doctor") -notcontains $Command) {
        Fail ("unknown command: " + $Command)
    }

    $install = Find-Install $InstallDir $VivaldiVersion
    $profileInfo = Find-Profile $install.Dir $ProfileName $ProfileDir
    $ctx = New-Context $install $profileInfo $StateDir $CssDir
    $ctx.MigrateLegacy = [bool]$MigrateLegacy
    $ctx.KeepVpn = [bool]$KeepVpn
    $ctx.KeepDebloat = [bool]$KeepDebloat
    $ctx.KeepMail = [bool]$KeepMail
    $ctx.KeepCalendar = [bool]$KeepCalendar
    $ctx.KeepFeeds = [bool]$KeepFeeds
    $ctx.KeepTranslate = [bool]$KeepTranslate
    $ctx.KeepBackground = [bool]$KeepBackground
    $ctx.KeepPromotions = [bool]$KeepPromotions
    $ctx.KeepSuggestions = [bool]$KeepSuggestions
    $ctx.KeepPrefetch = [bool]$KeepPrefetch
    $ctx.KeepSwPreload = [bool]$KeepSwPreload
    $ctx.Debloat = [bool]$Debloat
    $ctx.DisablePip = [bool]$DisablePip
    $ctx.DisableThemeStore = [bool]$DisableThemeStore
    $ctx.DropExtraPanels = [bool]$DropExtraPanels
    $ctx.HighEfficiency = [bool]$HighEfficiency
    $ctx.HighEfficiencyAggressive = [bool]$HighEfficiencyAggressive
    $ctx.BatterySaver = [bool]$BatterySaver
    $ctx.PurgeVpn = [bool]$PurgeVpn
    $ctx.Purge = [bool]$Purge
    $ctx.MainOnly = [bool]$MainOnly
    $ctx.DryRun = [bool]$DryRun
    $ctx.AssumeClosed = [bool]$AssumeClosed

    if ($Command -eq "apply") {
        Invoke-Apply $ctx
        $code = 0
    } elseif ($Command -eq "revert") {
        Invoke-Revert $ctx
        $code = 0
    } else {
        $result = Get-Status $ctx
        Write-Status $result ($Command -eq "doctor") ([bool]$Json)
        if ($result["ok"]) { $code = 0 } else { $code = 1 }
    }
    exit $code
} catch {
    [Console]::Error.WriteLine("vslim: error: " + $_.Exception.Message)
    exit 2
}
