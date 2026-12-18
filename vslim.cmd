@echo off
rem vslim - Windows entry point. Translates POSIX-style --flags to the exact
rem PowerShell parameter names, then runs vslim.ps1 with the same arguments.
rem Unknown flags are passed through unchanged (use PowerShell spelling).
setlocal EnableExtensions

set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%PS%" set "PS=powershell.exe"

set "ARGS="
:parse
if "%~1"=="" goto run
set "ARG=%~1"
set "MAPPED="

if /I "%ARG%"=="--profile"           set "MAPPED=-ProfileName"
if /I "%ARG%"=="--install-dir"       set "MAPPED=-InstallDir"
if /I "%ARG%"=="--profile-dir"       set "MAPPED=-ProfileDir"
if /I "%ARG%"=="--state-dir"         set "MAPPED=-StateDir"
if /I "%ARG%"=="--css-dir"           set "MAPPED=-CssDir"
if /I "%ARG%"=="--vivaldi-version"   set "MAPPED=-VivaldiVersion"
if /I "%ARG%"=="--migrate-legacy"    set "MAPPED=-MigrateLegacy"
if /I "%ARG%"=="--purge"             set "MAPPED=-Purge"
if /I "%ARG%"=="--purge-vpn"         set "MAPPED=-PurgeVpn"
if /I "%ARG%"=="--main-only"         set "MAPPED=-MainOnly"
if /I "%ARG%"=="--keep-vpn"          set "MAPPED=-KeepVpn"
if /I "%ARG%"=="--keep-debloat"      set "MAPPED=-KeepDebloat"
if /I "%ARG%"=="--keep-mail"         set "MAPPED=-KeepMail"
if /I "%ARG%"=="--keep-calendar"     set "MAPPED=-KeepCalendar"
if /I "%ARG%"=="--keep-feeds"        set "MAPPED=-KeepFeeds"
if /I "%ARG%"=="--keep-translate"    set "MAPPED=-KeepTranslate"
if /I "%ARG%"=="--keep-background"   set "MAPPED=-KeepBackground"
if /I "%ARG%"=="--keep-promotions"   set "MAPPED=-KeepPromotions"
if /I "%ARG%"=="--keep-suggestions"  set "MAPPED=-KeepSuggestions"
if /I "%ARG%"=="--keep-prefetch"     set "MAPPED=-KeepPrefetch"
if /I "%ARG%"=="--keep-sw-preload"   set "MAPPED=-KeepSwPreload"
if /I "%ARG%"=="--debloat"           set "MAPPED=-Debloat"
if /I "%ARG%"=="--disable-pip"       set "MAPPED=-DisablePip"
if /I "%ARG%"=="--disable-theme-store" set "MAPPED=-DisableThemeStore"
if /I "%ARG%"=="--drop-extra-panels" set "MAPPED=-DropExtraPanels"
if /I "%ARG%"=="--high-efficiency"  set "MAPPED=-HighEfficiency"
if /I "%ARG%"=="--high-efficiency-aggressive" set "MAPPED=-HighEfficiencyAggressive"
if /I "%ARG%"=="--battery-saver"    set "MAPPED=-BatterySaver"
if /I "%ARG%"=="--dry-run"           set "MAPPED=-DryRun"
if /I "%ARG%"=="--json"              set "MAPPED=-Json"
if /I "%ARG%"=="--self-test"         set "MAPPED=-SelfTest"
if /I "%ARG%"=="--assume-closed"     set "MAPPED=-AssumeClosed"
if /I "%ARG%"=="--version"           set "MAPPED=-ShowVersion"
if /I "%ARG%"=="--help"              set "MAPPED=-Help"

if defined MAPPED set "ARG=%MAPPED%"
set "ARGS=%ARGS% "%ARG%""
shift
goto parse

:run
"%PS%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0vslim.ps1" %ARGS%
set "RC=%ERRORLEVEL%"
endlocal & exit /b %RC%
