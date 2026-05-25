<#
T-AP2-W1 / T-AP2-MAR3 — Windows-host Android emulator setup
PRD: POCKETHANDS_AGENT_PROVISIONING_PLAN_PART2 §9.2

Idempotent. Safe to re-run. Returns exit 1 on any DONE-criterion failure
(per Ralph guardrail "Infra scripts must `exit 1` on any DONE-criterion failure").

What it does (in order):
  1. Verify the script is running with admin rights.
  2. Verify Windows Hypervisor Platform (WHPX) is enabled — clear error if not.
  3. Ensure a JDK is reachable (PATH or JAVA_HOME). If missing, install
     Microsoft OpenJDK 17 MSI silently to C:\Program Files\Microsoft\jdk-17.
  4. Verify the Android SDK base tools are present at C:\Android\Sdk
     (sdkmanager.bat, avdmanager.bat, emulator.exe, adb.exe). If absent,
     bail with a clear error pointing at PRD §9.2 step 1 — manual install.
  5. Accept all SDK licenses idempotently.
  6. Install required SDK packages (no-op when already installed):
       - platform-tools
       - emulator
       - system-images;android-34;google_apis;x86_64
  7. Create template AVD AVD_TEMPLATE_Pixel6API34 cloned from pixel_6 device,
     using the API-34 google_apis x86_64 image. Idempotent.
  8. If WHPX is enabled, pre-boot the template once with a save-snapshot to
     populate ~/.android/avd/AVD_TEMPLATE_Pixel6API34.avd/snapshots/default_boot
     (cuts per-user clone first-boot from ~90s to ~5s per PRD §9.3).
     If WHPX is disabled, skip pre-boot with a clear logged warning and
     mark a DONE-criterion failure (booting without WHPX is too slow to
     be useful for the per-user clones the reconciler will spawn).
  9. Final verification: `emulator -list-avds` must show the template.

Usage:
  powershell.exe -ExecutionPolicy Bypass -File setup_emulator_host.ps1

  Optional overrides:
    -SdkRoot       <path>   (default C:\Android\Sdk)
    -TemplateAvd   <name>   (default AVD_TEMPLATE_Pixel6API34)
    -SystemImage   <pkg>    (default system-images;android-34;google_apis;x86_64)
    -SkipJdkInstall         (don't try to install OpenJDK; fail if absent)
    -SkipPreBoot            (skip step 8 even if WHPX is enabled)
    -PreBootTimeoutSec <n>  (default 300)
#>
[CmdletBinding()]
param(
  [string]$SdkRoot          = 'C:\Android\Sdk',
  [string]$TemplateAvd      = 'AVD_TEMPLATE_Pixel6API34',
  [string]$SystemImage      = 'system-images;android-34;google_apis;x86_64',
  [string]$DeviceProfile    = 'pixel_6',
  [int]   $PreBootTimeoutSec = 300,
  [int]   $PreBootAdbPort   = 5582,
  [switch]$SkipJdkInstall,
  [switch]$SkipPreBoot,
  [string]$JdkInstallUrl    = 'https://aka.ms/download-jdk/microsoft-jdk-17-windows-x64.msi',
  [string]$JdkExpectedRoot  = 'C:\Program Files\Microsoft\jdk-17'
)

# We accumulate failures and exit 1 at the end — DON'T abort on first error.
$ErrorActionPreference = 'Continue'
$script:FAIL  = 0
$script:STEPS = @()

function Mark-Fail($Step, $Reason) {
  Write-Host ("[FAIL] {0}: {1}" -f $Step, $Reason) -ForegroundColor Red
  $script:FAIL = 1
  $script:STEPS += [pscustomobject]@{ step=$Step; status='FAIL'; reason=$Reason }
}
function Mark-Ok($Step, $Reason) {
  Write-Host ("[OK]   {0}: {1}" -f $Step, $Reason) -ForegroundColor Green
  $script:STEPS += [pscustomobject]@{ step=$Step; status='OK'; reason=$Reason }
}
function Mark-Skip($Step, $Reason) {
  Write-Host ("[SKIP] {0}: {1}" -f $Step, $Reason) -ForegroundColor Yellow
  $script:STEPS += [pscustomobject]@{ step=$Step; status='SKIP'; reason=$Reason }
}
function Info($Msg) { Write-Host ("[..]   {0}" -f $Msg) }

Write-Host "================================================================" -ForegroundColor Cyan
Write-Host "T-AP2-W1 — Android emulator host setup ($TemplateAvd)"            -ForegroundColor Cyan
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host ("SdkRoot       = {0}" -f $SdkRoot)
Write-Host ("SystemImage   = {0}" -f $SystemImage)
Write-Host ("UserProfile   = {0}" -f $env:USERPROFILE)
Write-Host ("HOSTNAME      = {0}" -f $env:COMPUTERNAME)
Write-Host ("StartedAtUtc  = {0}" -f (Get-Date).ToUniversalTime().ToString('o'))
Write-Host ''

# ----------------------------------------------------------------------------
# Step 1: admin check (per PRD GATE-3'b)
# ----------------------------------------------------------------------------
$isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
  Mark-Fail 'admin-check' 'Script not running with admin rights. Re-launch from elevated PowerShell.'
  Write-Host ''
  Write-Host '[OVERALL] FAIL (no admin)' -ForegroundColor Red
  exit 1
}
Mark-Ok 'admin-check' 'Running as Administrator'

# ----------------------------------------------------------------------------
# Step 2: WHPX (Windows Hypervisor Platform) — emulator HW accel
# Per PRD §9.2 step 4: "emulator uses Windows Hypervisor Platform (WHPX) on
# modern Windows 11 — works alongside WSL2 if 'Windows Hypervisor Platform'
# feature is enabled. T-AP2-W1 checks this and prints a clear error if not."
# ----------------------------------------------------------------------------
$whpxFeature = Get-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform -ErrorAction SilentlyContinue
if ($null -eq $whpxFeature) {
  Mark-Fail 'whpx-check' "Could not query 'HypervisorPlatform' feature state (Get-WindowsOptionalFeature returned null)."
  $whpxEnabled = $false
} elseif ($whpxFeature.State -eq 'Enabled') {
  Mark-Ok 'whpx-check' 'Windows Hypervisor Platform is Enabled'
  $whpxEnabled = $true
} else {
  Mark-Fail 'whpx-check' "Windows Hypervisor Platform state is '$($whpxFeature.State)'. Enable with: 'Enable-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform -All' (REQUIRES REBOOT). Without WHPX, emulator boots are too slow to be useful for per-user clones."
  $whpxEnabled = $false
}

# ----------------------------------------------------------------------------
# Step 3: JDK reachability — needed by avdmanager.bat and sdkmanager.bat
# ----------------------------------------------------------------------------
function Test-Jdk {
  if ($env:JAVA_HOME -and (Test-Path "$env:JAVA_HOME\bin\java.exe")) { return $env:JAVA_HOME }
  $cmd = Get-Command java.exe -ErrorAction SilentlyContinue
  if ($cmd) { return (Split-Path -Parent (Split-Path -Parent $cmd.Source)) }
  return $null
}
function Find-InstalledJdkRoot {
  $candidates = @(
    'C:\Program Files\Microsoft\jdk-21*\bin\java.exe',
    'C:\Program Files\Microsoft\jdk-17*\bin\java.exe',
    'C:\Program Files\Eclipse Adoptium\jdk-21*\bin\java.exe',
    'C:\Program Files\Eclipse Adoptium\jdk-17*\bin\java.exe',
    'C:\Program Files\Zulu\zulu-21*\bin\java.exe',
    'C:\Program Files\Zulu\zulu-17*\bin\java.exe',
    'C:\Program Files\Android\Android Studio\jbr\bin\java.exe',
    'C:\Program Files\Java\jdk*\bin\java.exe',
    'C:\Program Files (x86)\Java\jdk*\bin\java.exe'
  )
  foreach ($pat in $candidates) {
    $hits = Get-ChildItem $pat -ErrorAction SilentlyContinue
    foreach ($h in $hits) { return (Split-Path -Parent (Split-Path -Parent $h.FullName)) }
  }
  return $null
}

$javaHome = Test-Jdk
if (-not $javaHome) { $javaHome = Find-InstalledJdkRoot }
if (-not $javaHome) {
  if ($SkipJdkInstall) {
    Mark-Fail 'jdk' 'No JDK located; -SkipJdkInstall set so not installing.'
  } else {
    Info "No JDK found. Downloading Microsoft OpenJDK 17 MSI ..."
    $msi = Join-Path $env:TEMP 'msft-jdk-17.msi'
    try {
      $progressPreference = 'SilentlyContinue'
      Invoke-WebRequest -Uri $JdkInstallUrl -OutFile $msi -UseBasicParsing -ErrorAction Stop
      Info ("Installing JDK MSI silently: {0}" -f $msi)
      $proc = Start-Process -FilePath msiexec.exe -ArgumentList '/i', "`"$msi`"", '/qn', '/norestart', 'ADDLOCAL=FeatureMain,FeatureEnvironment,FeatureJavaHome' -Wait -PassThru
      if ($proc.ExitCode -ne 0) {
        Mark-Fail 'jdk-install' "msiexec exited $($proc.ExitCode)"
      } else {
        $javaHome = Find-InstalledJdkRoot
        if (-not $javaHome) {
          Mark-Fail 'jdk-install' 'msiexec returned 0 but no JDK found on disk afterward.'
        } else {
          [Environment]::SetEnvironmentVariable('JAVA_HOME', $javaHome, 'Machine')
          $env:JAVA_HOME = $javaHome
          $env:Path = "$javaHome\bin;" + $env:Path
          Mark-Ok 'jdk-install' "Installed Microsoft OpenJDK at $javaHome"
        }
      }
    } catch {
      Mark-Fail 'jdk-install' ("Download/install failed: " + $_.Exception.Message)
    } finally {
      if (Test-Path $msi) { Remove-Item $msi -Force -ErrorAction SilentlyContinue }
    }
  }
}
if ($javaHome) {
  if (-not $env:JAVA_HOME -or $env:JAVA_HOME -ne $javaHome) {
    [Environment]::SetEnvironmentVariable('JAVA_HOME', $javaHome, 'Machine')
    $env:JAVA_HOME = $javaHome
  }
  if (-not ($env:Path -split ';' | Where-Object { $_ -eq "$javaHome\bin" })) {
    $env:Path = "$javaHome\bin;" + $env:Path
  }
  Mark-Ok 'jdk' "JAVA_HOME = $javaHome"
}

# ----------------------------------------------------------------------------
# Step 4: SDK base tools must already be present (per PRD §9.2 step 1).
# We do NOT auto-install cmdline-tools here — that's a pre-req the user
# completes via Android Studio install or manual zip extract. We just verify.
# ----------------------------------------------------------------------------
$sdkmanager = Join-Path $SdkRoot 'cmdline-tools\latest\bin\sdkmanager.bat'
$avdmanager = Join-Path $SdkRoot 'cmdline-tools\latest\bin\avdmanager.bat'
$emulator   = Join-Path $SdkRoot 'emulator\emulator.exe'
$adb        = Join-Path $SdkRoot 'platform-tools\adb.exe'

$missingTools = @()
foreach ($t in @(@{n='sdkmanager.bat';p=$sdkmanager}, @{n='avdmanager.bat';p=$avdmanager})) {
  if (-not (Test-Path $t.p)) { $missingTools += $t.n }
}
if ($missingTools.Count -gt 0) {
  Mark-Fail 'sdk-tools' ("Missing under {0}: {1}. Install Android command-line tools to that path first (PRD §9.2 step 1). Suggested: download https://developer.android.com/studio#command-line-tools-only , extract zip so the 'latest' dir lands at {0}\cmdline-tools\latest\bin\." -f $SdkRoot, ($missingTools -join ', '))
} else {
  Mark-Ok 'sdk-tools' 'sdkmanager.bat + avdmanager.bat present'
}

$canUseSdk = ($null -ne $javaHome) -and (Test-Path $sdkmanager)

# ----------------------------------------------------------------------------
# Step 5: Accept licenses (idempotent — already-accepted is silent)
# ----------------------------------------------------------------------------
if ($canUseSdk) {
  Info 'Accepting Android SDK licenses (idempotent) ...'
  $yesIn = ('y' * 30) -split '' | Where-Object { $_ } | ForEach-Object { 'y' }
  $tmpYes = Join-Path $env:TEMP 'yes-prompts.txt'
  ('y' + "`r`n") * 30 | Out-File -FilePath $tmpYes -Encoding ASCII
  try {
    & cmd.exe /c "`"$sdkmanager`" --licenses --sdk_root=`"$SdkRoot`" < `"$tmpYes`"" 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) {
      Mark-Ok 'licenses' 'sdkmanager --licenses accepted (exit 0)'
    } else {
      Mark-Fail 'licenses' "sdkmanager --licenses exit $LASTEXITCODE"
    }
  } finally {
    Remove-Item $tmpYes -ErrorAction SilentlyContinue
  }

  # ----------------------------------------------------------------------------
  # Step 6: Install required SDK packages (no-op when already installed)
  # ----------------------------------------------------------------------------
  $required = @('platform-tools', 'emulator', $SystemImage)
  foreach ($pkg in $required) {
    Info ("sdkmanager --install '{0}' ..." -f $pkg)
    & cmd.exe /c "`"$sdkmanager`" --sdk_root=`"$SdkRoot`" --install `"$pkg`""
    $rc = $LASTEXITCODE
    if ($rc -ne 0) {
      Mark-Fail "pkg:$pkg" "sdkmanager install exit $rc"
    } else {
      Mark-Ok "pkg:$pkg" 'installed/present'
    }
  }
} else {
  Mark-Skip 'licenses'         'No JDK or SDK — cannot run sdkmanager.'
  Mark-Skip 'pkg:platform-tools' 'No JDK or SDK — cannot run sdkmanager.'
  Mark-Skip 'pkg:emulator'       'No JDK or SDK — cannot run sdkmanager.'
  Mark-Skip "pkg:$SystemImage"   'No JDK or SDK — cannot run sdkmanager.'
}

# ----------------------------------------------------------------------------
# Verify the emulator + adb binaries are now actually present after install.
# ----------------------------------------------------------------------------
if (Test-Path $emulator) { Mark-Ok 'emulator-binary' $emulator } else { Mark-Fail 'emulator-binary' "Missing $emulator" }
if (Test-Path $adb)      { Mark-Ok 'adb-binary'      $adb      } else { Mark-Fail 'adb-binary'      "Missing $adb" }

# ----------------------------------------------------------------------------
# Step 7: Create template AVD (idempotent)
# ----------------------------------------------------------------------------
$avdHome = Join-Path $env:USERPROFILE '.android\avd'
$avdDir  = Join-Path $avdHome "$TemplateAvd.avd"
$avdIni  = Join-Path $avdHome "$TemplateAvd.ini"
$snapshotDir = Join-Path $avdDir 'snapshots\default_boot'

if (-not $canUseSdk) {
  Mark-Skip 'avd-create' 'No JDK or SDK — cannot run avdmanager.'
} elseif ((Test-Path $avdDir) -and (Test-Path $avdIni)) {
  Mark-Ok 'avd-create' "Template AVD already exists at $avdDir"
} else {
  Info "Creating template AVD $TemplateAvd ..."
  # `echo no` → answers the "Do you wish to create a custom hardware profile?" prompt.
  # `--force` → if a stale .ini exists without a .avd dir, overwrite.
  & cmd.exe /c "echo no | `"$avdmanager`" create avd -n $TemplateAvd --device $DeviceProfile -k `"$SystemImage`" --force"
  $rc = $LASTEXITCODE
  if ($rc -ne 0) {
    Mark-Fail 'avd-create' "avdmanager create avd exit $rc"
  } elseif ((Test-Path $avdDir) -and (Test-Path $avdIni)) {
    Mark-Ok 'avd-create' "Created $avdDir"
  } else {
    Mark-Fail 'avd-create' "avdmanager exit 0 but AVD dir/ini not present afterward"
  }
}

# ----------------------------------------------------------------------------
# Step 8: Pre-boot the template once to populate the default_boot snapshot
# ----------------------------------------------------------------------------
$avdReady = (Test-Path $avdDir) -and (Test-Path $avdIni)
if ($SkipPreBoot) {
  Mark-Skip 'pre-boot' '-SkipPreBoot flag set'
} elseif (-not $avdReady) {
  Mark-Skip 'pre-boot' 'AVD not present (creation failed above)'
} elseif (Test-Path $snapshotDir) {
  Mark-Ok 'pre-boot' "default_boot snapshot already present at $snapshotDir"
} elseif (-not $whpxEnabled) {
  Mark-Fail 'pre-boot' 'WHPX is disabled — booting the emulator without HW accel is too slow to be useful for the per-user-clone pattern. Enable WHPX (with REBOOT) and re-run.'
} elseif (-not (Test-Path $emulator) -or -not (Test-Path $adb)) {
  Mark-Skip 'pre-boot' 'emulator.exe or adb.exe missing — skipping boot'
} else {
  Info ("Pre-booting {0} on port {1} (headless, save-snapshot) ..." -f $TemplateAvd, $PreBootAdbPort)
  $emuLog = Join-Path $env:TEMP "emu-$TemplateAvd.out"
  $emuErr = Join-Path $env:TEMP "emu-$TemplateAvd.err"
  $emuArgs = @(
    '-avd',              $TemplateAvd,
    '-port',             "$PreBootAdbPort",
    '-no-window',
    '-no-audio',
    '-no-boot-anim',
    '-gpu',              'swiftshader_indirect',
    '-no-snapshot-load'
  )
  $proc = Start-Process -FilePath $emulator -ArgumentList $emuArgs -PassThru -NoNewWindow `
            -RedirectStandardOutput $emuLog -RedirectStandardError $emuErr
  try {
    $start = Get-Date
    $booted = $false
    while ((New-TimeSpan -Start $start).TotalSeconds -lt $PreBootTimeoutSec) {
      Start-Sleep -Seconds 5
      $prop = & $adb -s "emulator-$PreBootAdbPort" shell getprop sys.boot_completed 2>$null
      if ($prop -and $prop.Trim() -eq '1') { $booted = $true; break }
      if ($proc.HasExited) { break }
    }
    if (-not $booted) {
      if ($proc.HasExited) {
        Mark-Fail 'pre-boot' "emulator process exited (code=$($proc.ExitCode)) before sys.boot_completed=1. See $emuLog / $emuErr."
      } else {
        Mark-Fail 'pre-boot' "Timed out after ${PreBootTimeoutSec}s waiting for sys.boot_completed=1."
      }
    } else {
      Info "Boot reached sys.boot_completed=1; saving 'default_boot' snapshot ..."
      & $adb -s "emulator-$PreBootAdbPort" emu avd snapshot save default_boot 2>&1 | Write-Host
      Start-Sleep -Seconds 3
      & $adb -s "emulator-$PreBootAdbPort" emu kill 2>&1 | Write-Host
      Start-Sleep -Seconds 5
      if (Test-Path $snapshotDir) {
        Mark-Ok 'pre-boot' "default_boot snapshot saved at $snapshotDir"
      } else {
        Mark-Fail 'pre-boot' "Snapshot dir $snapshotDir not present after save."
      }
    }
  } finally {
    if (-not $proc.HasExited) {
      Info "Force-killing emulator PID $($proc.Id) ..."
      Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
    }
  }
}

# ----------------------------------------------------------------------------
# Step 9: Final verification — emulator -list-avds shows the template
# ----------------------------------------------------------------------------
if (Test-Path $emulator) {
  Info 'Final check: emulator -list-avds'
  $listOut = & $emulator -list-avds 2>&1
  Write-Host ("---- emulator -list-avds output ----")
  Write-Host (($listOut | Out-String).TrimEnd())
  Write-Host ("------------------------------------")
  $matched = $false
  foreach ($line in $listOut) {
    if (($line | Out-String).Trim() -eq $TemplateAvd) { $matched = $true; break }
  }
  if ($matched) {
    Mark-Ok 'list-avds' "emulator -list-avds includes $TemplateAvd"
  } else {
    Mark-Fail 'list-avds' "emulator -list-avds did NOT include $TemplateAvd"
  }
} else {
  Mark-Skip 'list-avds' 'emulator.exe missing'
}

# ----------------------------------------------------------------------------
# Summary
# ----------------------------------------------------------------------------
Write-Host ''
Write-Host '================================================================' -ForegroundColor Cyan
Write-Host 'Summary'                                                          -ForegroundColor Cyan
Write-Host '================================================================' -ForegroundColor Cyan
$script:STEPS | Format-Table -AutoSize step, status, reason | Out-String | Write-Host

if ($script:FAIL -ne 0) {
  Write-Host '[OVERALL] FAIL' -ForegroundColor Red
  exit 1
}
Write-Host '[OVERALL] OK' -ForegroundColor Green
exit 0
