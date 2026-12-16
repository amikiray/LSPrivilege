<#
.SYNOPSIS
    Retry the LSPrivilege A201SO 5.10.198 exploit until the native handoff succeeds.

.DESCRIPTION
    Waits for Android to boot, keeps the radios off, installs the .dev APK, starts
    Shizuku, drives the LSPrivilege UI, and watches for the native W2/handoff
    success.  A landing-miss panic reboots the phone and the next attempt starts
    automatically.  The script stops at native success so the live root is not
    overwritten; adb root and su are exposed separately by the KernelSU manager
    setting "以 Root 权限运行 adbd 守护进程".

    Only for the Sony Xperia 1 IV A201SO with the matching 5.10.198 profile.  This
    script does not unlock the bootloader, wipe data, or write partitions.

.PARAMETER Serial
    ADB serial.  If omitted, exactly one authorized device must be online.

.PARAMETER Adb
    Path to adb.exe.  If omitted, adb from PATH or the Android SDK is used.

.PARAMETER Apk
    Path to the .dev debug APK.  If omitted, the newest APK under
    build/app/outputs/apk/debug or app/build/outputs/apk/debug is used.

.PARAMETER MaxAttempts
    Number of exploit attempts before giving up.  Default: 8.

.PARAMETER LogPath
    Script log.  Default: %TEMP%\lsprivilege-retry-loop.log.

.EXAMPLE
    pwsh -NoProfile -ExecutionPolicy Bypass -File .\tools\sony-a201so\retry-root.ps1 -Serial <serial>
#>
[CmdletBinding()]
param(
    [string]$Serial,
    [string]$Adb,
    [string]$Apk,
    [int]$MaxAttempts = 8,
    [string]$LogPath = (Join-Path $env:TEMP 'lsprivilege-retry-loop.log')
)

$ErrorActionPreference = 'Continue'

if ($MaxAttempts -lt 1) { throw 'MaxAttempts must be at least 1.' }

if (-not $Adb) {
    $adbCommand = Get-Command adb -ErrorAction SilentlyContinue
    if ($adbCommand) {
        $Adb = $adbCommand.Source
    } else {
        $candidate = Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\adb.exe'
        if (Test-Path -LiteralPath $candidate) { $Adb = $candidate }
    }
}
if (-not $Adb -or -not (Test-Path -LiteralPath $Adb)) {
    throw 'adb not found. Install Android platform-tools or pass -Adb.'
}

if (-not $Serial) {
    $online = @(& $Adb devices 2>$null | ForEach-Object {
        if ($_ -match '^(\S+)\s+device$') { $Matches[1] }
    })
    if ($online.Count -eq 1) {
        $Serial = $online[0]
    } elseif ($online.Count -eq 0) {
        throw 'No authorized adb device. Connect the phone, authorize USB debugging, or pass -Serial.'
    } else {
        throw 'Multiple adb devices are online; pass -Serial.'
    }
}

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
if (-not $Apk) {
    $candidateDirs = @(
        (Join-Path $repoRoot 'build\app\outputs\apk\debug'),
        (Join-Path $repoRoot 'app\build\outputs\apk\debug')
    )
    $candidateApks = foreach ($dir in $candidateDirs) {
        if (Test-Path -LiteralPath $dir) {
            Get-ChildItem -LiteralPath $dir -Filter '*.apk' -File -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending
        }
    }
    $newestApk = $candidateApks | Select-Object -First 1
    if (-not $newestApk) {
        throw 'No debug APK found. Build with -PdevPackageSuffix=true or pass -Apk.'
    }
    $Apk = $newestApk.FullName
}
if (-not (Test-Path -LiteralPath $Apk)) { throw "APK not found: $Apk" }

$logDir = Split-Path -Parent $LogPath
if ($logDir -and -not (Test-Path -LiteralPath $logDir)) {
    New-Item -ItemType Directory -Force -Path $logDir | Out-Null
}
Remove-Item -LiteralPath $LogPath -ErrorAction SilentlyContinue

function Write-Log {
    param([string]$Msg)
    $line = '[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $Msg
    Write-Output $line
    Add-Content -Path $LogPath -Value $line -Encoding UTF8
}

function AdbShell {
    param([string]$Cmd)
    & $Adb -s $Serial shell $Cmd 2>&1
}

function Get-State {
    (& $Adb -s $Serial get-state 2>&1 | Out-String).Trim()
}

function Get-BootId {
    (AdbShell 'cat /proc/sys/kernel/random/boot_id' | Out-String).Trim()
}

function Wait-DeviceAndBoot {
    param([int]$TimeoutSec = 180)
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        $state = Get-State
        if ($state -eq 'device') {
            $boot = (AdbShell 'getprop sys.boot_completed' | Out-String).Trim()
            if ($boot -eq '1') { return $true }
        }
        Start-Sleep -Seconds 3
    }
    return $false
}

function Get-UiXml {
    (& $Adb -s $Serial shell 'uiautomator dump /sdcard/lsp_auto_ui.xml >/dev/null 2>&1; cat /sdcard/lsp_auto_ui.xml' 2>&1 | Out-String)
}

function Find-TextCenter {
    param([string]$Xml, [string]$Text)
    $pattern = 'text="' + [regex]::Escape($Text) + '"'
    foreach ($m in [regex]::Matches($Xml, '<node\b[^>]*>')) {
        $tag = $m.Value
        if ($tag -match $pattern) {
            if ($tag -match 'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"') {
                $x = [int]((([int]$matches[1]) + ([int]$matches[3])) / 2)
                $y = [int]((([int]$matches[2]) + ([int]$matches[4])) / 2)
                return @{ x = $x; y = $y }
            }
        }
    }
    return $null
}

function Tap-Text {
    param([string]$Text)
    $xml = Get-UiXml
    $pt = Find-TextCenter -Xml $xml -Text $Text
    if ($null -ne $pt) {
        AdbShell ('input tap {0} {1}' -f $pt.x, $pt.y) | Out-Null
        return $true
    }
    return $false
}

function Ensure-Ready {
    for ($i = 0; $i -lt 30; $i++) {
        $xml = Get-UiXml
        if ($xml -match 'text="始终允许"') {
            Tap-Text '始终允许' | Out-Null
            Start-Sleep -Seconds 1
            continue
        }
        if ($xml -match 'text="执行"' -and $xml -match 'Shizuku 已就绪') {
            return $true
        }
        Start-Sleep -Seconds 2
    }
    return $false
}

function Launch-App {
    & $Adb -s $Serial shell 'input keyevent 224' 2>&1 | Out-Null
    & $Adb -s $Serial shell 'wm dismiss-keyguard' 2>&1 | Out-Null
    $out = & $Adb -s $Serial shell 'monkey -p org.lsposed.lsprivilege.dev 1' 2>&1 | Out-String
    if ($out -notmatch 'Events injected') {
        & $Adb -s $Serial shell 'am start -W -n org.lsposed.lsprivilege.dev/org.lsposed.lsprivilege.ui.MainActivity' 2>&1 | Out-Null
    }
    Start-Sleep -Seconds 2
}

$stop = $false
$aborted = $false
$attempt = 0
for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
    Write-Log "===== attempt $attempt/$MaxAttempts ====="
    if (-not (Wait-DeviceAndBoot -TimeoutSec 180)) {
        Write-Log 'device not online/booted within timeout'
        continue
    }
    $model = (AdbShell 'getprop ro.product.model' | Out-String).Trim()
    if ($model -ne 'A201SO') {
        Write-Log "unsupported device model '$model' (expected A201SO); aborting"
        $aborted = $true
        $stop = $true
        break
    }
    Start-Sleep -Seconds 40

    $shizukuPackage = (AdbShell 'pm path moe.shizuku.privileged.api' | Out-String).Trim()
    if ($shizukuPackage -match 'package:(.+)/base\.apk') {
        $Shizuku = $Matches[1] + '/lib/arm64/libshizuku.so'
    } else {
        Write-Log 'Shizuku is not installed (moe.shizuku.privileged.api); aborting'
        $aborted = $true
        $stop = $true
        break
    }

    AdbShell 'cmd connectivity airplane-mode enable' | Out-Null
    AdbShell 'svc wifi disable' | Out-Null
    AdbShell 'svc bluetooth disable' | Out-Null
    $net = AdbShell 'echo airplane=$(settings get global airplane_mode_on); echo wifi=$(settings get global wifi_on); echo bt=$(settings get global bluetooth_on)'
    Write-Log ('net: ' + (($net | Out-String) -replace "`r?`n", ' '))

    $inst = & $Adb -s $Serial install -r $Apk 2>&1 | Out-String
    Write-Log ('install: ' + ($inst -replace "`r?`n", ' '))
    if ($inst -notmatch 'Success') {
        Start-Sleep -Seconds 5
        $inst = & $Adb -s $Serial install -r $Apk 2>&1 | Out-String
        Write-Log ('install-retry: ' + ($inst -replace "`r?`n", ' '))
        if ($inst -notmatch 'Success') { continue }
    }
    $devPackage = (AdbShell 'pm list packages org.lsposed.lsprivilege.dev' | Out-String)
    if ($devPackage -notmatch 'package:org\.lsposed\.lsprivilege\.dev') {
        Write-Log 'the .dev package is not installed after APK install; refusing to continue (pass the -PdevPackageSuffix=true APK)'
        $aborted = $true
        $stop = $true
        break
    }
    AdbShell 'sync' | Out-Null

    $sh = & $Adb -s $Serial shell $Shizuku 2>&1 | Out-String
    Write-Log ('shizuku: ' + ($sh -replace "`r?`n", ' | '))
    Start-Sleep -Seconds 2

    Launch-App
    if (-not (Ensure-Ready)) {
        Write-Log 'app not ready on first launch; relaunching'
        & $Adb -s $Serial shell 'am start -W -n org.lsposed.lsprivilege.dev/org.lsposed.lsprivilege.ui.MainActivity' 2>&1 | Out-Null
        Start-Sleep -Seconds 2
        if (-not (Ensure-Ready)) {
            Write-Log 'app still not ready; skipping attempt'
            continue
        }
    }

    $bootId = Get-BootId
    $xml = Get-UiXml
    $pt = Find-TextCenter -Xml $xml -Text '执行'
    if ($null -eq $pt) { $pt = @{ x = 548; y = 2303 } }
    AdbShell ('input tap {0} {1}' -f $pt.x, $pt.y) | Out-Null
    Write-Log "tapped execute at $($pt.x),$($pt.y); boot_id=$bootId"
    Start-Sleep -Seconds 2
    $xml = Get-UiXml
    if ($xml -match 'text="始终允许"') {
        Tap-Text '始终允许' | Out-Null
        Start-Sleep -Seconds 1
        Tap-Text '执行' | Out-Null
        Write-Log 'tapped Shizuku always-allow + execute'
    }

    $found = $false
    $rebooted = $false
    for ($t = 0; $t -lt 24; $t++) {
        Start-Sleep -Seconds 5
        $state = Get-State
        if ($state -ne 'device') {
            Write-Log "device offline during wait (state=$state)"
            $rebooted = $true
            break
        }
        $bid = Get-BootId
        if ($bid -and $bootId -and ($bid -ne $bootId)) {
            Write-Log 'boot_id changed (device rebooted)'
            $rebooted = $true
            break
        }
        $out = AdbShell 'timeout 5 su -c id'
        if (($out | Out-String) -match 'uid=0') { $found = $true; break }
        $out2 = AdbShell 'timeout 5 /system/bin/su -c id'
        if (($out2 | Out-String) -match 'uid=0') { $found = $true; break }
    }

    $nativeLog = Join-Path $env:TEMP ("lsprivilege-native-attempt-$attempt.log")
    & $Adb -s $Serial pull /data/local/tmp/lsprivilege/.lsprivilege_native.log $nativeLog 2>&1 | Out-Null
    $logText = ''
    if (Test-Path $nativeLog) {
        $logText = Get-Content $nativeLog -Raw -ErrorAction SilentlyContinue
    }

    if ($found) {
        Write-Log "ROOT ACQUIRED on attempt $attempt"
        $id = AdbShell 'su -c id'
        Write-Log ('su id: ' + (($id | Out-String) -replace "`r?`n", ' '))
        $stop = $true
        break
    }

    $maybe = ($logText -match 'child is root' -or $logText -match 'child uid = 0' -or $logText -match 'KernelSU' -or $logText -match 'ksud' -or $logText -match 'uid=0\(root\)' -or $logText -match 'W2 complete')
    if ($maybe) {
        Write-Log 'native log indicates W2/handoff success but su check failed; stopping for inspection'
        $tail = ($logText -split "`n" | Select-Object -Last 25) -join ' | '
        Write-Log ('log_tail: ' + $tail)
        Write-Log 'Next: open KernelSU manager -> Settings -> enable "以 Root 权限运行 adbd 守护进程"; then verify adb shell id and su -c id. Do not rerun the exploit.'
        $stop = $true
        break
    }

    if ($rebooted -or ((Get-State) -ne 'device')) {
        Write-Log 'reboot/panic observed; continuing retry loop'
        continue
    }

    Write-Log 'no root and device still online after wait; rebooting for clean attempt'
    & $Adb -s $Serial reboot 2>&1 | Out-Null
    Start-Sleep -Seconds 8
}

if ($aborted) {
    Write-Log "ABORTED after attempt $attempt"
} elseif ($stop) {
    Write-Log "LOOP COMPLETE after attempt $attempt"
} else {
    Write-Log "NO ROOT after $MaxAttempts attempts"
}
