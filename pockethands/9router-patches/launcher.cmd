@echo off
REM ============================================================================
REM 9Router start-time patch hook + launcher (Windows host, NSSM service 9Router)
REM ----------------------------------------------------------------------------
REM Purpose: make the Claude effort-variant patch SELF-HEAL on every start.
REM   `npm i -g 9router` (update) and any service restart/reboot wipe direct
REM   chunk edits in the package. Running the idempotent patch BEFORE the server
REM   on every start re-applies it for free when already applied, and re-applies
REM   it automatically after an update — covering update + restart + reboot in
REM   one hook.
REM
REM Wiring (non-destructive, preferred): leave the NSSM service Application +
REM   AppParameters pointing at node.exe + cli.js, and register THIS file as the
REM   `AppEvents Start/Pre` action so it runs the patch before the service start:
REM     nssm set 9Router AppEvents Start/Pre "C:\9router-patches\launcher.cmd"
REM   In that mode this file ONLY needs the patch step; NSSM still launches the
REM   real server itself. The server launch lines below are a FALLBACK for the
REM   alternative wiring (Application -> launcher.cmd) and are guarded so they do
REM   not double-launch when invoked as a Start/Pre hook.
REM
REM Keep this file at C:\9router-patches\ (OUTSIDE the npm package) so it itself
REM survives `npm i -g 9router`.
REM
REM Live launch command captured 2026-06-22 (verbatim from `nssm get 9Router`):
REM   C:\Program Files\nodejs\node.exe
REM   <pkg>\cli.js --port 20128 --host 0.0.0.0 --no-browser --skip-update --tray
REM ============================================================================

setlocal
set "PATCH_SCRIPT=C:\9router-patches\apply-claude-effort.js"
set "NODE_EXE=C:\Program Files\nodejs\node.exe"
set "PKG_CLI=C:\Users\Administrator\AppData\Roaming\npm\node_modules\9router\cli.js"

REM --- Step 1: re-apply the idempotent patch (self-heal). Never fail the start
REM     if the patch aborts (anchor missing / new version): the stock server must
REM     still come up un-patched rather than the service failing to start.
"%NODE_EXE%" "%PATCH_SCRIPT%"
if errorlevel 1 (
  echo [launcher] WARNING: apply-claude-effort.js exited non-zero; continuing with stock bundle.
)

REM --- Step 2: launch the server ONLY when this file is used as the service
REM     Application entrypoint (fallback wiring). When wired as AppEvents
REM     Start/Pre (preferred), NSSM launches cli.js itself, so set
REM     LAUNCHER_NO_SERVE=1 in that registration to skip this block.
if /I "%LAUNCHER_NO_SERVE%"=="1" goto :done
"%NODE_EXE%" "%PKG_CLI%" --port 20128 --host 0.0.0.0 --no-browser --skip-update --tray

:done
endlocal
