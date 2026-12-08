#Requires -Version 5.1
# Tray GUI (src\openconnectsg-tray.ps1): pure helpers, static design rules, icon assets and a real-window smoke test.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'helpers\OcsTestHelper.ps1')
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

$script:root = Get-OcsRepoRoot
$script:tray = Join-Path $script:root 'src\openconnectsg-tray.ps1'
foreach ($fn in 'Get-StateText', 'Read-SharedText', 'Get-ListRowValues', 'Test-LightTheme', 'Get-ThemePalette', 'Get-StateColor', 'Get-OverallState') {
  . ([scriptblock]::Create((Get-OcsFunctionText -Path $script:tray -Name $fn)))
}
$script:trayText = Get-Content -Raw $script:tray

Describe 'Tray helpers: Get-OverallState' {
  It 'Connected wins over everything' {
    Get-OverallState @([pscustomobject]@{ State = 'Disconnected' }, [pscustomobject]@{ State = 'Connected' }) $true | Should Be 'Connected'
  }
  It 'Connecting is next' {
    Get-OverallState @([pscustomobject]@{ State = 'Connecting' }) $false | Should Be 'Connecting'
  }
  It 'Error is shown only when nothing is connected and the last operation failed' {
    Get-OverallState @([pscustomobject]@{ State = 'Disconnected' }) $true | Should Be 'Error'
  }
  It 'Disconnected otherwise (also for an empty list)' {
    Get-OverallState @() $false | Should Be 'Disconnected'
  }
}

Describe 'Tray helpers: list rows and theme' {
  It 'Get-ListRowValues returns the five column texts' {
    $p = [pscustomobject]@{ State = 'Connected'; Display = 'Office'; Host = 'vpn.example.com'; Port = 443; Proto = 'Cisco'; IsDefault = $true }
    $v = @(Get-ListRowValues $p)
    $v.Count | Should Be 5
    $v[1] | Should Be 'Office'
    $v[2] | Should Be 'vpn.example.com:443'
    $v[4] | Should Be '예'
  }

  It 'Get-ListRowValues leaves the auto-start column empty for non-default profiles' {
    $p = [pscustomobject]@{ State = 'Disconnected'; Display = 'x'; Host = 'h'; Port = 1; Proto = 'Cisco'; IsDefault = $false }
    (Get-ListRowValues $p)[4] | Should Be ''
  }

  It 'light and dark palettes differ and both define every state colour' {
    $l = Get-ThemePalette $true; $d = Get-ThemePalette $false
    $l.Back.ToArgb() | Should Not Be $d.Back.ToArgb()
    foreach ($k in 'Connected', 'Connecting', 'Disconnected', 'Error') {
      $l.ContainsKey($k) | Should Be $true
      $d.ContainsKey($k) | Should Be $true
    }
  }

  It 'Get-StateColor falls back to Disconnected for unknown states' {
    $pal = Get-ThemePalette $true
    (Get-StateColor 'Nonsense' $pal).ToArgb() | Should Be $pal.Disconnected.ToArgb()
  }

  It 'Test-LightTheme honours the OCSG_TRAY_THEME override' {
    $old = $env:OCSG_TRAY_THEME
    try {
      $env:OCSG_TRAY_THEME = 'dark';  Test-LightTheme | Should Be $false
      $env:OCSG_TRAY_THEME = 'light'; Test-LightTheme | Should Be $true
    } finally { $env:OCSG_TRAY_THEME = $old }
  }
}

Describe 'Tray helpers: Read-SharedText (file lock tolerance)' {
  $f = Join-Path ([System.IO.Path]::GetTempPath()) ('ocs-shared-' + [guid]::NewGuid().ToString('N') + '.txt')

  It 'returns an empty string for a missing file' {
    Read-SharedText $f | Should Be ''
  }

  It 'reads a file that another process still has open for writing' {
    $w = New-Object System.IO.FileStream($f, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
    try {
      $b = [System.Text.Encoding]::UTF8.GetBytes("Status: Running`r`n")
      $w.Write($b, 0, $b.Length); $w.Flush()
      Read-SharedText $f | Should Match 'Status: Running'
    } finally { $w.Dispose(); Remove-Item $f -ErrorAction SilentlyContinue }
  }
}

Describe 'Tray design rules (FR-06 ~ FR-09)' {
  It 'uses a SplitContainer and a StatusStrip' {
    $script:trayText | Should Match 'System\.Windows\.Forms\.SplitContainer'
    $script:trayText | Should Match 'System\.Windows\.Forms\.StatusStrip'
  }
  It 'applies double buffering through reflection' {
    $script:trayText | Should Match "GetProperty\('DoubleBuffered'"
  }
  It 'never clears the profile list on refresh (diff update only)' {
    $script:trayText | Should Not Match '\$lv\.Items\.Clear\(\)'
  }
  It 'preserves report scroll position with EM_GETSCROLLPOS / EM_SETSCROLLPOS' {
    $script:trayText | Should Match '0x4DD'
    $script:trayText | Should Match '0x4DE'
  }
  It 'reads the CLI output file with FileShare.ReadWrite' {
    $script:trayText | Should Match 'FileShare\]::ReadWrite'
    $script:trayText | Should Not Match 'Get-Content \$script:jobOut'
  }
  It 'follows the Windows light/dark theme setting' {
    $script:trayText | Should Match 'AppsUseLightTheme'
  }
  It 'binds F5, Enter, Delete and Ctrl+N (Ctrl+B belongs to the bookmark issue)' {
    $script:trayText | Should Match "'F5'"
    $script:trayText | Should Match "'Enter'"
    $script:trayText | Should Match "'Delete'"
    $script:trayText | Should Match "KeyCode -eq 'N'"
    $script:trayText | Should Not Match "KeyCode -eq 'B'"
  }
  It 'no longer draws the state icons with a 32x32 GDI+ bitmap as the primary source' {
    $script:trayText | Should Match 'ocsg-\{0\}\.ico'
  }
}

Describe 'Tray icon assets (src\icons)' {
  $states = 'connected', 'connecting', 'disconnected', 'error'
  $need = 16, 24, 32, 48, 64, 256

  foreach ($st in $states) {
    $path = Join-Path (Join-Path $script:root 'src\icons') "ocsg-$st.ico"

    It "ocsg-$st.ico exists and has a valid ICO header" {
      Test-Path $path | Should Be $true
      $b = [System.IO.File]::ReadAllBytes($path)
      [BitConverter]::ToUInt16($b, 0) | Should Be 0     # reserved
      [BitConverter]::ToUInt16($b, 2) | Should Be 1     # type = icon
    }

    It "ocsg-$st.ico contains the sizes 16/24/32/48/64/256" {
      $b = [System.IO.File]::ReadAllBytes($path)
      $n = [BitConverter]::ToUInt16($b, 4)
      $sizes = @()
      for ($i = 0; $i -lt $n; $i++) { $w = $b[6 + 16 * $i]; $sizes += $(if ($w -eq 0) { 256 } else { [int]$w }) }
      foreach ($s in $need) { ($sizes -contains $s) | Should Be $true }
    }

    It "ocsg-$st.ico loads at the small-icon sizes used by the tray" {
      foreach ($px in 16, 24, 32, 48) {
        $ico = New-Object System.Drawing.Icon($path, (New-Object System.Drawing.Size($px, $px)))
        $ico.Width | Should Be $px
      }
    }
  }
}

Describe 'Tray window smoke test (real WinForms window, isolated instance)' {
  $interactive = [Environment]::UserInteractive
  $run = {
    param([string]$theme, [string]$scale)
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('ocs-tray-' + [guid]::NewGuid().ToString('N'))
    $fx = Join-Path $tmp 'profiles\openconnect_t_vpn1'; $snap = Join-Path $tmp 'snap'
    New-Item -ItemType Directory -Force $fx, $snap | Out-Null
    Set-Content (Join-Path $fx 'openconnect.conf') @('server=https://vpn1.example.com', 'protocol=anyconnect', 'user=t') -Encoding UTF8
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe')
    $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$script:tray`""
    $psi.UseShellExecute = $false
    foreach ($kv in @{ OCSG_TRAY_NOELEVATE = '1'; OCSG_TRAY_ROOT = (Join-Path $tmp 'profiles'); OCSG_TRAY_SNAPSHOT = $snap
                       OCSG_TRAY_THEME = $theme; OCSG_TRAY_INSTANCE = ('_t' + [guid]::NewGuid().ToString('N').Substring(0, 6))
                       OCSG_TRAY_SCALE = $scale; TEMP = $tmp; TMP = $tmp }.GetEnumerator()) {
      if ($kv.Value) { $psi.EnvironmentVariables[$kv.Key] = [string]$kv.Value }
    }
    $p = [System.Diagnostics.Process]::Start($psi)
    $done = $p.WaitForExit(60000)
    if (-not $done) { $p.Kill() }
    $errLog = Join-Path $tmp 'openconnectsg-tray-error.log'
    return [pscustomobject]@{ Done = $done; Exit = $p.ExitCode; Shots = @(Get-ChildItem $snap -Filter *.png -ErrorAction SilentlyContinue); ErrLog = $(if (Test-Path $errLog) { Get-Content -Raw $errLog } else { '' }); Dir = $tmp }
  }

  foreach ($case in @(@('light', ''), @('dark', ''), @('light', '2'))) {
    $th = $case[0]; $sc = $case[1]
    $label = "$th theme" + $(if ($sc) { ", simulated ${sc}x DPI" } else { '' })
    It "starts, renders and exits cleanly ($label)" {
      if (-not $interactive) { Set-TestInconclusive 'needs an interactive desktop session'; return }
      $r = & $run $th $sc
      try {
        $r.Done | Should Be $true
        $r.Exit | Should Be 0
        $r.ErrLog | Should BeNullOrEmpty
        @($r.Shots).Count | Should Be 2                      # normal + minimum-size screenshots
        ($r.Shots | Where-Object { $_.Length -lt 5000 }).Count | Should Be 0
      } finally { Remove-Item $r.Dir -Recurse -Force -ErrorAction SilentlyContinue }
    }
  }
}
