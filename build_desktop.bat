@echo off
setlocal

rem ============================================================================
rem Release build for the Windows desktop app (apps/desktop).
rem
rem Design notes:
rem   * All paths derive from this script's own location (%~dp0), so the repo
rem     can be cloned or moved anywhere. No absolute, no machine-specific and
rem     no user-profile path is hardcoded here.
rem   * No Flutter/Dart SDK path is hardcoded either: "flutter" must resolve
rem     from the caller's PATH. Pinning the SDK directory (as the retired
rem     underscore-prefixed scripts did) silently builds with the wrong SDK
rem     when a second checkout exists.
rem   * Written without multi-line "if (" blocks on purpose. This repo stores
rem     text files with LF endings in the index (.gitattributes "* text=auto"),
rem     and cmd.exe mis-parses parenthesised blocks in an LF-only batch file.
rem     The goto-based flow below behaves identically under LF and CRLF.
rem   * All failures exit non-zero so CI or a wrapper can detect them. The
rem     previous version always returned the shell's last status.
rem ============================================================================

set "APP_DIR=%~dp0apps\desktop"

if not exist "%APP_DIR%\pubspec.yaml" goto :no_app
where flutter >nul 2>&1
if errorlevel 1 goto :no_flutter

pushd "%APP_DIR%"
if errorlevel 1 goto :no_dir

echo [INFO] Working directory: %CD%
echo [INFO] Building Windows release...

call flutter build windows --release
set "BUILD_STATUS=%ERRORLEVEL%"
popd

if not "%BUILD_STATUS%"=="0" goto :build_failed
echo [OK] Windows release build finished.
exit /b 0

:no_app
echo [ERROR] Desktop app not found at "%APP_DIR%".
echo         This script must stay at the repository root.
exit /b 1

:no_flutter
echo [ERROR] "flutter" was not found on PATH.
echo         Add your Flutter SDK bin directory to PATH and retry.
exit /b 1

:no_dir
echo [ERROR] Cannot enter "%APP_DIR%".
exit /b 1

:build_failed
echo [ERROR] "flutter build windows --release" failed with exit code %BUILD_STATUS%.
exit /b %BUILD_STATUS%
