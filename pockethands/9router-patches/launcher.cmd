@echo off
REM ============================================================================
REM 9Router service WRAPPER + start-time patch self-heal (Windows host, NSSM)
REM ----------------------------------------------------------------------------
REM Purpose: make the Claude effort-variant patch SELF-HEAL on every start, and
REM   do it RELIABLY by being the service's Application entrypoint (a synchronous
REM   wrapper), NOT an AppEvents Start/Pre hook.
REM
REM WHY THE WRAPPER (and why AppEvents Start/Pre was abandoned):
REM   NSSM's `AppEvents Start/Pre` is an event NOTIFICATION, not a blocking
REM   pre-start gate — on this NSSM build it does NOT run synchronously before the
REM   app, so server.js raced/started before the patch applied (empirically: after
REM   a wipe+restart the live API returned STOCK models). The robust pattern is to
REM   make THIS script the service Application: it runs the patch to completion,
REM   then hands the process to node via `exec`-style foreground launch so NSSM
REM   tracks the node server as the service's main process (clean stop/restart).
REM
REM SERVICE WIRING (apply once on the box):
REM   nssm set 9Router Application      "C:\Windows\System32\cmd.exe"
REM   nssm set 9Router AppParameters    "/c C:\9router-patches\launcher.cmd"
REM   nssm set 9Router AppDirectory     "C:\Program Files\nodejs"
REM   nssm set 9Router AppEnvironmentExtra PORT=20128 HOSTNAME=0.0.0.0 NODE_ENV=production
REM   nssm reset 9Router AppEvents Start/Pre   REM remove the old (non-working) hook
REM   nssm set 9Router AppExit Default Restart
REM
REM Keep this file + apply-claude-effort.js at C:\9router-patches\ (OUTSIDE the
REM npm package) so they survive `npm i -g 9router`.
REM
REM Live launch (verbatim from `nssm get 9Router`, 2026-06-22):
REM   Application:   C:\Program Files\nodejs\node.exe
REM   AppParameters: <pkg>\app\server.js
REM   Env:           PORT=20128 HOSTNAME=0.0.0.0 NODE_ENV=production
REM ============================================================================

set "PATCH_SCRIPT=C:\9router-patches\apply-claude-effort.js"
set "NODE_EXE=C:\Program Files\nodejs\node.exe"
set "PKG_ROOT=C:\Users\Administrator\AppData\Roaming\npm\node_modules\9router"
set "PKG_SERVER=%PKG_ROOT%\app\server.js"
set "PATCH_BACKUP_DIR=C:\9router-patches\backups"

REM Match the stock service environment (in case NSSM env is not inherited).
if "%PORT%"==""     set "PORT=20128"
if "%HOSTNAME%"=="" set "HOSTNAME=0.0.0.0"
if "%NODE_ENV%"=="" set "NODE_ENV=production"

REM --- Step 1: re-apply the idempotent patch (self-heal), SYNCHRONOUSLY.
REM     CRITICAL: the NSSM service runs as LocalSystem, whose %APPDATA% resolves
REM     to C:\Windows\system32\config\systemprofile\AppData\Roaming — NOT the
REM     Administrator profile where the npm-global 9router package actually lives.
REM     So we MUST pass the package root + backup dir as ABSOLUTE paths via --dir /
REM     --backup-dir; relying on the script's %APPDATA% default would ABORT with
REM     "package root does not exist" (observed 2026-06-22) and the variants would
REM     silently not re-apply. The npm-global package path is account-independent.
REM     Never fail the start if the patch aborts (anchor missing / new version):
REM     the stock server must still come up un-patched rather than the service
REM     failing to start. The patch is a no-op when already applied.
echo [launcher] %DATE% %TIME% applying claude-effort patch...
"%NODE_EXE%" "%PATCH_SCRIPT%" --dir "%PKG_ROOT%" --backup-dir "%PATCH_BACKUP_DIR%"
if errorlevel 1 echo [launcher] WARNING: apply-claude-effort.js exited non-zero; continuing with stock bundle.

REM --- Step 2: hand the process to node in the FOREGROUND. No `start`, no detach.
REM     Because cmd.exe is the NSSM Application and this is its final command,
REM     NSSM's stop/restart cleanly signals the whole tree. server.js reads PORT/
REM     HOSTNAME/NODE_ENV from the environment (set by NSSM AppEnvironmentExtra
REM     and re-defaulted above).
echo [launcher] %DATE% %TIME% launching server.js on port %PORT%...
"%NODE_EXE%" "%PKG_SERVER%"
