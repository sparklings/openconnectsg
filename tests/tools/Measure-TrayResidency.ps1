#Requires -Version 5.1
<#
.SYNOPSIS
  Tray GUI residency / leak check (issue #11): handle, GDI, USER and memory trends.

.DESCRIPTION
  Mode 1 (default, accelerated): starts an isolated tray instance with OCSG_TRAY_SOAK=<cycles>. Every cycle switches the
  view, rebuilds the lists / menu / report, now and then re-applies the theme, hides and shows the window and opens and
  closes the bookmark manager. The tray samples its own counters every 10 cycles (after a forced GC) and writes soak.json.
  The result is compared "early vs late": median of the first 3 samples after warm-up against the median of the last 3.

  Mode 2 (-ProcessId): samples an already running tray process (for example your real tray) every -IntervalSec for
  -DurationMin minutes, e.g. a real 24 h residency run:
      .\Measure-TrayResidency.ps1 -ProcessId <pid of the tray powershell.exe> -DurationMin 1440 -IntervalSec 300

  Returns an object (Passed, Growth, Samples, Limits). The tray run is isolated: it uses a temp profile root, a temp
  bookmark store (OCSG_BOOKMARKS_FILE) and its own single-instance name, and never touches real profiles or services.
#>
[CmdletBinding()]
param(
  [int]$Cycles = 150,
  [string]$Scale = '',
  [int]$ProcessId = 0,
  [int]$DurationMin = 60,
  [int]$IntervalSec = 300,
  [int]$MaxGdiGrowth = 10,
  [int]$MaxUserGrowth = 10,
  [int]$MaxHandleGrowth = 80,
  [double]$MaxPrivateMBGrowth = 40,
  [double]$MaxManagedMBGrowth = 10,
  [int]$TimeoutSec = 600
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

function Get-Median([double[]]$v) {
  $s = @($v | Sort-Object); if ($s.Count -eq 0) { return 0 }
  $m = [int][Math]::Floor($s.Count / 2)
  if ($s.Count % 2) { return $s[$m] } else { return ($s[$m - 1] + $s[$m]) / 2 }
}

function Get-Growth($samples, [int]$warmup) {
  $use = @($samples | Select-Object -Skip $warmup)
  if ($use.Count -lt 6) { $use = @($samples) }
  $n = [Math]::Min(3, [int][Math]::Floor($use.Count / 2))
  $early = @($use | Select-Object -First $n); $late = @($use | Select-Object -Last $n)
  $g = [ordered]@{}
  foreach ($k in 'handles', 'gdi', 'user', 'privateMB', 'managedMB', 'threads') {
    $g[$k] = [Math]::Round((Get-Median @($late | ForEach-Object { [double]$_.$k })) - (Get-Median @($early | ForEach-Object { [double]$_.$k })), 1)
  }
  return $g
}

$limits = [ordered]@{ gdi = $MaxGdiGrowth; user = $MaxUserGrowth; handles = $MaxHandleGrowth; privateMB = $MaxPrivateMBGrowth; managedMB = $MaxManagedMBGrowth }
$samples = @()
$log = ''

if ($ProcessId -gt 0) {
  if (-not ('OcsgResidency.Native' -as [type])) {
    Add-Type -Namespace OcsgResidency -Name Native -MemberDefinition '[DllImport("user32.dll")] public static extern uint GetGuiResources(IntPtr hProcess, uint uiFlags);'
  }
  $end = (Get-Date).AddMinutes($DurationMin)
  $i = 0
  while ($true) {
    $pr = Get-Process -Id $ProcessId -ErrorAction Stop
    $i++
    $samples += [pscustomobject]@{
      cycle = $i; time = (Get-Date).ToString('s'); handles = $pr.HandleCount
      gdi = [int][OcsgResidency.Native]::GetGuiResources($pr.Handle, 0); user = [int][OcsgResidency.Native]::GetGuiResources($pr.Handle, 1)
      privateMB = [math]::Round($pr.PrivateMemorySize64 / 1MB, 1); workingSetMB = [math]::Round($pr.WorkingSet64 / 1MB, 1)
      managedMB = 0; threads = $pr.Threads.Count
    }
    if ((Get-Date) -ge $end) { break }
    Start-Sleep -Seconds $IntervalSec
  }
  $growth = Get-Growth $samples 2
} else {
  $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('ocs-soak-' + [guid]::NewGuid().ToString('N'))
  $fx = Join-Path $tmp 'profiles\openconnect_t_vpn1'; $snap = Join-Path $tmp 'snap'
  New-Item -ItemType Directory -Force $fx, $snap | Out-Null
  try {
    Set-Content (Join-Path $fx 'openconnect.conf') @('server=https://vpn1.example.com', 'protocol=anyconnect', 'user=t') -Encoding UTF8
    $store = Join-Path $tmp 'bookmarks.json'
    $seed = '[{"id":"bm-web01","name":"Prod Web 01","host":"10.20.1.15","port":22,"protocol":"ssh","vpnProfile":"openconnect_t_vpn1","autoConnect":true,"connectTimeout":30,"createdAt":"2026-12-08T00:00:00Z"}]'
    [System.IO.File]::WriteAllText($store, $seed, (New-Object System.Text.UTF8Encoding($false)))
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe')
    $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $repo 'src\openconnectsg-tray.ps1')`""
    $psi.UseShellExecute = $false
    foreach ($kv in @{ OCSG_TRAY_NOELEVATE = '1'; OCSG_TRAY_ROOT = (Join-Path $tmp 'profiles'); OCSG_TRAY_SNAPSHOT = $snap; OCSG_BOOKMARKS_FILE = $store
                       OCSG_TRAY_SOAK = "$Cycles"; OCSG_TRAY_INSTANCE = ('_t' + [guid]::NewGuid().ToString('N').Substring(0, 6)); OCSG_TRAY_SCALE = $Scale
                       TEMP = $tmp; TMP = $tmp }.GetEnumerator()) {
      if ($kv.Value) { $psi.EnvironmentVariables[$kv.Key] = [string]$kv.Value }
    }
    $p = [System.Diagnostics.Process]::Start($psi)
    if (-not $p.WaitForExit($TimeoutSec * 1000)) { $p.Kill(); throw "tray soak run timed out after $TimeoutSec s" }
    if ($p.ExitCode -ne 0) { throw "tray exited with code $($p.ExitCode)" }
    $errLog = Join-Path $tmp 'openconnectsg-tray-error.log'
    if (Test-Path $errLog) { $log = Get-Content -Raw $errLog }
    $sj = Join-Path $snap 'soak.json'
    if (-not (Test-Path $sj)) { throw 'soak.json was not written (OCSG_TRAY_SOAK hook did not finish)' }
    $res = Get-Content -Raw -Encoding UTF8 $sj | ConvertFrom-Json
    $samples = @($res.samples)
  } finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
  $growth = Get-Growth $samples 2
}

$passed = ($growth.gdi -le $MaxGdiGrowth) -and ($growth.user -le $MaxUserGrowth) -and ($growth.handles -le $MaxHandleGrowth) -and
          ($growth.privateMB -le $MaxPrivateMBGrowth) -and (($ProcessId -gt 0) -or ($growth.managedMB -le $MaxManagedMBGrowth)) -and (-not $log)
[pscustomobject]@{ Passed = $passed; Growth = $growth; Limits = $limits; Samples = $samples; ErrorLog = $log }
