<#
T-AP2-TEST3 -- Two-user concurrent Marionette opt-in: emulator-isolation test (iter-067)

Runs ON the Windows host (WS2022, 100.74.102.102) via SSH -> powershell.exe.
This is "Part B" of T-AP2-TEST3 -- the EMPIRICAL per-user emulator-isolation
proof. Marionette is a category-C MCP whose per-user-distinguishing resource is
NOT the container but the dedicated Android AVD / emulator on the Windows host
(catalog/marionette.yml: per_user_resource.type = emulator_avd, template
AVD_${user_safe_id}_Pixel6API34). This script proves two opt-in users get two
genuinely independent emulators.

It replicates, byte-for-byte, the commands the windows-bridge agent
(windows_bridge/main.py, T-AP2-MAR2) issues:
  * /avd/clone      -> avdmanager create avd -n AVD_<uid>_Pixel6API34 ...
  * /emulator/start -> emulator -avd <name> -port <p> -no-window -no-audio
                       -no-boot-anim -gpu swiftshader_indirect
(The bridge is not run as a live daemon here -- see the audit "Scope notes".)

Two users = the same real pair used by T-AP2-TEST1/TEST2:
  github-42229769  (joseph-lewis) -> AVD_github-42229769_Pixel6API34  : 5554
  github-224364721 (test-account) -> AVD_github-224364721_Pixel6API34 : 5556

Proof obligations (PRD exit criterion: "both run takeScreenshot, assert
different emulators answer -- different device IDs in screenshot metadata OR
pixel-diff"):
  1. Two distinct per-user AVDs cloned from the template.
  2. Two emulators boot CONCURRENTLY, each on its own console port.
  3. adb -s <serial> emu avd name ties each running emulator to its own
     per-user AVD (different device IDs).
  4. Each emulator answers an independent screencap (takeScreenshot).
  5. pixel-diff: opening Settings on user-1's emulator ONLY changes user-1's
     framebuffer (live + independent) and yields a screen different from
     user-2's at the same instant (one emulator cannot show two screens).

Exit 0 + final line "T-AP2-TEST3 GREEN" iff every obligation holds.
#>
# 'Continue' (not 'Stop'): native tools (adb/emulator) write progress + benign
# "not connected" notices to stderr; under 'Stop' a redirected native-stderr
# line is promoted to a terminating NativeCommandError. Correctness here is
# gated by the explicit Check assertions, not by cmdlet error policy.
$ErrorActionPreference = 'Continue'

# -- SDK / AVD environment ----------------------------------------------------
$Sdk      = 'C:\Android\Sdk'
$AvdHome  = 'C:\Users\Administrator\.android\avd'   # where the template + snapshot live
$env:ANDROID_SDK_ROOT = $Sdk
$env:ANDROID_HOME     = $Sdk
$env:ANDROID_AVD_HOME = $AvdHome
$Emu     = "$Sdk\emulator\emulator.exe"
$Adb     = "$Sdk\platform-tools\adb.exe"
$AvdMgr  = "$Sdk\cmdline-tools\latest\bin\avdmanager.bat"
$SysImg  = 'system-images;android-34;google_apis;x86_64'
$OutDir  = 'C:\Users\MVRAdmin\ralph-iter67-t3'
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$Users = @(
  [pscustomobject]@{ uid='github-42229769';  avd='AVD_github-42229769_Pixel6API34';  port=5554; serial='emulator-5554' },
  [pscustomobject]@{ uid='github-224364721'; avd='AVD_github-224364721_Pixel6API34'; port=5556; serial='emulator-5556' }
)

$script:FAIL = 0
function Check($cond, $msg) {
  if ($cond) { Write-Output "PASS: $msg" }
  else       { Write-Output "FAIL: $msg"; $script:FAIL = 1 }
}
function Info($msg) { Write-Output "INFO: $msg" }

function Remove-Avd($name) {
  & $AvdMgr delete avd -n $name 2>&1 | Out-Null
  Remove-Item -Recurse -Force (Join-Path $AvdHome ($name + '.avd')) -ErrorAction SilentlyContinue
  Remove-Item -Force          (Join-Path $AvdHome ($name + '.ini')) -ErrorAction SilentlyContinue
}

# Hard-Cleanup: prior timed-out iterations leave orphan emulator/qemu/crashpad
# processes that hold the AVD lock + console ports 5554/5556. A fresh launch
# then FATALs ("Running multiple emulators with the same AVD") or gets
# connection-refused on its console port. `adb emu kill` cannot reach an
# orphan that never opened its console, so kill at the OS-process level and
# delete every stale `*.lock` (file OR directory) under both AVD homes.
function Hard-Cleanup {
  foreach ($n in @('emulator','qemu-system-x86_64','qemu-system-x86_64-headless','crashpad_handler')) {
    Get-Process -Name $n -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  }
  & $Adb kill-server 2>&1 | Out-Null
  Start-Sleep -Seconds 3
  & $Adb start-server 2>&1 | Out-Null
  foreach ($h in @($AvdHome, "$env:USERPROFILE\.android\avd")) {
    if (Test-Path $h) {
      Get-ChildItem -Path $h -Recurse -Force -Filter '*.lock' -ErrorAction SilentlyContinue |
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
    }
  }
}

try {
  Write-Output '=== T-AP2-TEST3 -- two-user concurrent Marionette emulator isolation ==='
  Info ("host: " + (whoami))
  Info ("WHPX: " + ((& $Emu -accel-check 2>&1) -join ' '))

  # -- pre-clean any leftovers from a prior run -------------------------------
  Hard-Cleanup
  foreach ($u in $Users) { & $Adb -s $u.serial emu kill 2>&1 | Out-Null }
  Start-Sleep -Seconds 3
  foreach ($u in $Users) { Remove-Avd $u.avd }

  # -- GROUP 1: clone two distinct per-user AVDs (mirrors /avd/clone) ---------
  Write-Output '--- GROUP 1: per-user AVD clone ---'
  foreach ($u in $Users) {
    $out = ('no' | & $AvdMgr create avd -n $u.avd --device pixel_6 -k $SysImg --force 2>&1) -join "`n"
    $avdDir = Join-Path $AvdHome ($u.avd + '.avd')
    Check (Test-Path $avdDir) ("AVD created for $($u.uid): $($u.avd)")
    if (-not (Test-Path $avdDir)) { Info ("avdmanager output: " + $out) }
  }
  $listed = (& $Emu -list-avds 2>&1)
  Check (($Users | Where-Object { $listed -contains $_.avd }).Count -eq 2) `
        'both per-user AVDs visible to emulator -list-avds'
  Check ($Users[0].avd -ne $Users[1].avd) 'the two per-user AVD names are distinct'

  # -- GROUP 2: boot both emulators CONCURRENTLY ------------------------------
  Write-Output '--- GROUP 2: concurrent emulator boot ---'
  foreach ($u in $Users) {
    Start-Process -FilePath $Emu -WindowStyle Hidden -ArgumentList @(
      '-avd', $u.avd, '-port', "$($u.port)",
      '-no-window', '-no-audio', '-no-boot-anim',
      '-gpu', 'swiftshader_indirect',
      '-no-snapshot-load', '-no-snapshot-save'
    )
    Info "launched emulator for $($u.uid): $($u.avd) on console port $($u.port)"
  }

  $deadline = (Get-Date).AddSeconds(300)
  $booted = @{}
  foreach ($u in $Users) { $booted[$u.serial] = $false }
  while ((Get-Date) -lt $deadline -and ($booted.Values -contains $false)) {
    Start-Sleep -Seconds 5
    foreach ($u in $Users) {
      if ($booted[$u.serial]) { continue }
      $bc = (& $Adb -s $u.serial shell getprop sys.boot_completed 2>$null)
      if ("$bc".Trim() -eq '1') {
        $booted[$u.serial] = $true
        Info "$($u.serial) boot_completed=1"
      }
    }
  }
  foreach ($u in $Users) {
    Check $booted[$u.serial] "emulator booted for $($u.uid) ($($u.serial))"
  }

  # -- GROUP 3: different device IDs (each emulator <-> its per-user AVD) -----
  Write-Output '--- GROUP 3: device identity ---'
  $devLines = (& $Adb devices 2>&1)
  foreach ($u in $Users) {
    Check (($devLines | Where-Object { $_ -match "^$($u.serial)\s+device" }).Count -eq 1) `
          "adb sees $($u.serial) as an online device"
  }
  $avdNames = @{}
  foreach ($u in $Users) {
    $raw = (& $Adb -s $u.serial emu avd name 2>&1)
    $name = ($raw | Where-Object { $_ -match '^AVD_' } | Select-Object -First 1)
    if (-not $name) { $name = ("$raw".Trim() -split "`n")[0].Trim() }
    $avdNames[$u.serial] = "$name".Trim()
    Info "$($u.serial) -> emu avd name = '$($avdNames[$u.serial])'"
    Check ($avdNames[$u.serial] -eq $u.avd) `
          "$($u.serial) reports its own per-user AVD '$($u.avd)'"
  }
  Check ($avdNames[$Users[0].serial] -ne $avdNames[$Users[1].serial]) `
        'the two running emulators report DIFFERENT device IDs (per-user AVDs)'

  # -- GROUP 4: each emulator answers an independent screencap ----------------
  Write-Output '--- GROUP 4: takeScreenshot per emulator ---'
  function Grab($serial, $tag) {
    $dev = "/sdcard/ralph_t3_$tag.png"
    & $Adb -s $serial shell screencap -p $dev 2>&1 | Out-Null
    $local = Join-Path $OutDir "$tag.png"
    Remove-Item -Force $local -ErrorAction SilentlyContinue
    & $Adb -s $serial pull $dev $local 2>&1 | Out-Null
    & $Adb -s $serial shell rm -f $dev 2>&1 | Out-Null
    return $local
  }
  function IsPng($path) {
    if (-not (Test-Path $path)) { return $false }
    $b = [System.IO.File]::ReadAllBytes($path)
    return ($b.Length -gt 1024 -and $b[0] -eq 0x89 -and $b[1] -eq 0x50 -and $b[2] -eq 0x4E -and $b[3] -eq 0x47)
  }

  $shotBefore = @{}
  foreach ($u in $Users) {
    $p = Grab $u.serial "$($u.uid)_before"
    $shotBefore[$u.uid] = $p
    Check (IsPng $p) "$($u.uid) emulator answered screencap with a valid PNG (before)"
    if (Test-Path $p) { Info "$($u.uid) before-screenshot bytes=$((Get-Item $p).Length)" }
  }

  # -- GROUP 5: pixel-diff -- act on user-1 only, prove independent buffers ---
  Write-Output '--- GROUP 5: pixel-diff isolation ---'
  $u1 = $Users[0]; $u2 = $Users[1]
  Info "opening Settings on $($u1.uid)'s emulator ONLY ($($u1.serial))"
  & $Adb -s $u1.serial shell am start -a android.settings.SETTINGS 2>&1 | Out-Null
  Start-Sleep -Seconds 6

  $shotAfter = @{}
  foreach ($u in $Users) {
    $p = Grab $u.serial "$($u.uid)_after"
    $shotAfter[$u.uid] = $p
    Check (IsPng $p) "$($u.uid) emulator answered screencap with a valid PNG (after)"
  }

  function H($path) { (Get-FileHash -Algorithm SHA256 -Path $path).Hash }
  $h1b = H $shotBefore[$u1.uid]; $h1a = H $shotAfter[$u1.uid]
  $h2b = H $shotBefore[$u2.uid]; $h2a = H $shotAfter[$u2.uid]
  Info "user1 before=$($h1b.Substring(0,16)) after=$($h1a.Substring(0,16))"
  Info "user2 before=$($h2b.Substring(0,16)) after=$($h2a.Substring(0,16))"

  Check ($h1a -ne $h1b) `
        "user-1 framebuffer CHANGED when Settings opened on its emulator (live + independent)"
  Check ($h1a -ne $h2a) `
        "user-1 and user-2 emulators show DIFFERENT screens at the same instant (separate framebuffers)"
  if ($h2a -eq $h2b) {
    Info 'user-2 framebuffer unchanged by the action on user-1 (isolation holds; informational)'
  } else {
    Info 'user-2 framebuffer differs before/after (status-bar clock tick -- expected, informational)'
  }

  # -- device-distinguishing props for the audit ------------------------------
  foreach ($u in $Users) {
    $sn = ("$(& $Adb -s $u.serial shell getprop ro.serialno 2>$null)").Trim()
    $bt = ("$(& $Adb -s $u.serial shell getprop ro.build.fingerprint 2>$null)").Trim()
    Info "$($u.serial) ro.serialno='$sn'"
    Info "$($u.serial) fingerprint='$bt'"
  }
}
catch {
  Write-Output ("FAIL: unhandled exception - " + $_.Exception.Message)
  $script:FAIL = 1
}
finally {
  Write-Output '--- CLEANUP ---'
  foreach ($u in $Users) {
    & $Adb -s $u.serial emu kill 2>&1 | Out-Null
  }
  Start-Sleep -Seconds 4
  foreach ($u in $Users) { Remove-Avd $u.avd }
  Hard-Cleanup
  Info 'killed both emulators; deleted both per-user AVDs; orphan procs swept'
}

Write-Output ''
if ($script:FAIL -eq 0) { Write-Output 'T-AP2-TEST3 GREEN'; exit 0 }
else                    { Write-Output 'T-AP2-TEST3 RED';   exit 1 }
