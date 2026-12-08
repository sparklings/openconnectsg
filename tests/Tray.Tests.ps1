#Requires -Version 5.1
# Tray GUI (src\openconnectsg-tray.ps1): pure helpers, static design rules, icon assets and a real-window smoke test.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'helpers\OcsTestHelper.ps1')
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

$script:root = Get-OcsRepoRoot
$script:tray = Join-Path $script:root 'src\openconnectsg-tray.ps1'
foreach ($fn in 'Get-StateText', 'Read-SharedText', 'Get-ListRowValues', 'Test-LightTheme', 'Get-ThemePalette', 'Get-StateColor', 'Get-OverallState', 'Get-ConnState', 'Get-TrayInstallIssues', 'Clear-LegacyLogs') {
  . ([scriptblock]::Create((Get-OcsFunctionText -Path $script:tray -Name $fn)))
}
$script:trayText = Get-Content -Raw $script:tray
. (Join-Path $script:root 'src\openconnectsg-bookmarks.ps1')
foreach ($fn in 'Get-BookmarkKindText', 'Get-BookmarkHealth', 'Get-BookmarkRowValues', 'Get-BookmarkGroups', 'New-BookmarkFromFields', 'Get-LayoutIssues') {
  . ([scriptblock]::Create((Get-OcsFunctionText -Path $script:tray -Name $fn)))
}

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

Describe 'Tray state recovery across network changes (Get-ConnState is stateless polling)' {
  # The tray derives its state from the service + tunnel adapter on every tick, so a gateway blip, Wi-Fi switch or
  # resume from sleep needs no event handling: the next tick shows the real state again.
  $script:adapterUp = $true
  function Get-TunnelAdapter($p) { if ($script:adapterUp) { return [pscustomobject]@{ Name = 'OpenConnect Tunnel' } } else { return $null } }
  $svc = { param($status) [pscustomobject]@{ Name = 'openconnect_t_vpn1'; SvcStatus = $status } }
  It 'running service + tunnel adapter = Connected' {
    $script:adapterUp = $true
    Get-ConnState (& $svc 'Running') | Should Be 'Connected'
  }
  It 'adapter disappears while the service keeps running (gateway blip / Wi-Fi switch) = Connecting, not Disconnected' {
    $script:adapterUp = $false
    Get-ConnState (& $svc 'Running') | Should Be 'Connecting'
  }
  It 'service restarting (StartPending / StopPending) = Connecting' {
    Get-ConnState (& $svc 'StartPending') | Should Be 'Connecting'
    Get-ConnState (& $svc 'StopPending') | Should Be 'Connecting'
  }
  It 'service stopped = Disconnected' {
    Get-ConnState (& $svc 'Stopped') | Should Be 'Disconnected'
  }
  It 'full blip sequence ends back at Connected without ever reporting Error' {
    $seen = @()
    foreach ($step in @(@('Running', $true), @('Running', $false), @('StartPending', $false), @('Running', $false), @('Running', $true))) {
      $script:adapterUp = $step[1]
      $st = Get-ConnState (& $svc $step[0])
      $seen += $st
      (Get-OverallState @([pscustomobject]@{ State = $st }) $false) | Should Not Be 'Error'
    }
    ($seen -join ',') | Should Be 'Connected,Connecting,Connecting,Connecting,Connected'
  }
}

Describe 'Tray self-check at start (#23 / #27)' {
  It 'Get-TrayInstallIssues lists the same files as the CLI check' {
    . ([scriptblock]::Create((Get-OcsFunctionText -Path (Join-Path $script:root 'src\openconnectsg.ps1') -Name 'Get-InstallIssues')))
    $d = Join-Path ([System.IO.Path]::GetTempPath()) ('ocs-ti-' + [guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $d | Out-Null
    try {
      (@(Get-TrayInstallIssues $d) -join '|') | Should Be (@(Get-InstallIssues $d) -join '|')
      @(Get-TrayInstallIssues $d).Count | Should BeGreaterThan 5
      @(Get-TrayInstallIssues (Join-Path $script:root 'src')).Count | Should Be 0
    } finally { Remove-Item -LiteralPath $d -Recurse -Force }
  }
  It 'Clear-LegacyLogs removes the legacy logs folder, is idempotent and leaves other files' {
    $d = Join-Path ([System.IO.Path]::GetTempPath()) ('ocs-ll-' + [guid]::NewGuid().ToString('N') + '_notaservice')
    New-Item -ItemType Directory -Path (Join-Path $d 'logs') -Force | Out-Null
    Set-Content (Join-Path $d 'logs\out.log') 'x'; Set-Content (Join-Path $d 'openconnect.conf') 'server=x'
    try {
      (@(Clear-LegacyLogs $d) -join ',') | Should Be 'logs'
      Test-Path (Join-Path $d 'logs') | Should Be $false
      Test-Path (Join-Path $d 'openconnect.conf') | Should Be $true
      @(Clear-LegacyLogs $d).Count | Should Be 0
    } finally { Remove-Item -LiteralPath $d -Recurse -Force }
  }
  It 'the tray runs the check and the cleanup at start and shows missing files in the status bar' {
    $script:trayText | Should Match 'Invoke-StartupSelfCheck'
    $script:trayText | Should Match 'Get-TrayInstallIssues \$PSScriptRoot'
    $script:trayText | Should Match '\$lblStatus\.Text = \$script:installIssue'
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

Describe 'Tray helpers: host bookmarks (FR-04)' {
  $profs = @(
    [pscustomobject]@{ Name = 'seoul-dc'; Alias = 'Seoul DC'; Display = 'Seoul DC'; State = 'Connected' },
    [pscustomobject]@{ Name = 'corp-vpn'; Alias = ''; Display = 'me@corp.example'; State = 'Disconnected' })
  $ssh = ConvertTo-BookmarkRecord @{ id = 'bm-a'; name = 'Prod Web 01'; host = '10.0.0.5'; protocol = 'ssh'; vpnProfile = 'seoul-dc'; port = 22 }
  $web = ConvertTo-BookmarkRecord @{ id = 'bm-b'; name = 'Confluence'; host = 'wiki.corp'; protocol = 'https'; vpnProfile = 'corp-vpn'; port = 443 }
  $orphan = ConvertTo-BookmarkRecord @{ id = 'bm-c'; name = 'Old'; host = 'h'; protocol = 'rdp'; vpnProfile = 'gone'; port = 3389 }

  It 'Get-BookmarkKindText maps protocols to SSH / Web / RDP' {
    Get-BookmarkKindText $ssh | Should Be 'SSH'
    Get-BookmarkKindText $web | Should Be 'Web'
    Get-BookmarkKindText $orphan | Should Be 'RDP'
  }

  It 'Get-BookmarkHealth: unregistered VPN, VPN down, checking, up and down' {
    (Get-BookmarkHealth $orphan $null $null).Key | Should Be 'Error'
    (Get-BookmarkHealth $web $profs[1] $null).Key | Should Be 'Disconnected'
    (Get-BookmarkHealth $web ([pscustomobject]@{ State = 'Connecting' }) $null).Key | Should Be 'Connecting'
    (Get-BookmarkHealth $ssh $profs[0] $null).Text | Should Be '확인 중…'
    (Get-BookmarkHealth $ssh $profs[0] @{ Up = $true }).Key | Should Be 'Connected'
    (Get-BookmarkHealth $ssh $profs[0] @{ Up = $false }).Key | Should Be 'Error'
  }

  It 'Get-BookmarkRowValues returns the five column texts' {
    $v = @(Get-BookmarkRowValues $ssh @{ Text = '응답' } 'Seoul DC')
    $v.Count | Should Be 5
    $v[1] | Should Be 'Prod Web 01'
    $v[2] | Should Be '10.0.0.5:22'
    $v[3] | Should Be 'SSH'
    $v[4] | Should Be 'Seoul DC'
  }

  It 'Get-BookmarkGroups groups by VPN profile, sorted by label, unregistered ones last-resort labelled' {
    $g = @(Get-BookmarkGroups @($ssh, $web, $orphan) $profs)
    $g.Count | Should Be 3
    ($g | ForEach-Object { $_.Label }) -join ',' | Should Be 'gone (미등록),me@corp.example,Seoul DC'
    @($g | Where-Object { $_.Label -eq 'Seoul DC' })[0].Items[0].name | Should Be 'Prod Web 01'
    @($g | Where-Object { $_.Label -like 'gone*' })[0].Profile | Should BeNullOrEmpty
  }

  It 'New-BookmarkFromFields builds a completed record (id, default port, resolved VPN alias)' {
    $r = New-BookmarkFromFields $null @{ name = 'New One'; host = 'h.example'; protocol = 'https'; port = ''; vpn = 'seoul-dc'; user = ''; path = '/x'; sshKey = ''; description = ''; tags = 'a, b'; connectTimeout = '20'; autoConnect = $false } $profs @($ssh)
    $r.id | Should Be 'bm-new-one'
    $r.port | Should Be 443
    $r.connectTimeout | Should Be 20
    $r.autoConnect | Should Be $false
    (@($r.tags) -join ',') | Should Be 'a,b'
    @(Test-BookmarkRecord $r @('seoul-dc', 'Seoul DC')).Count | Should Be 0
  }

  It 'New-BookmarkFromFields on edit keeps id/createdAt and allows clearing optional fields' {
    $base = ConvertTo-BookmarkRecord @{ id = 'bm-a'; name = 'Prod Web 01'; host = '10.0.0.5'; protocol = 'ssh'; vpnProfile = 'seoul-dc'; port = 22; user = 'ubuntu'; createdAt = '2026-01-01T00:00:00Z' }
    $r = New-BookmarkFromFields $base @{ name = 'Prod Web 01'; host = '10.0.0.6'; protocol = 'ssh'; port = '22'; vpn = 'seoul-dc'; user = ''; path = ''; sshKey = ''; description = ''; tags = ''; connectTimeout = '30'; autoConnect = $true } $profs @($base)
    $r.id | Should Be 'bm-a'
    $r.createdAt | Should Be '2026-01-01T00:00:00Z'
    $r.host | Should Be '10.0.0.6'
    $r.user | Should BeNullOrEmpty
  }

  It 'New-BookmarkFromFields rejects what the CLI rejects (validation is shared)' {
    $r = New-BookmarkFromFields $null @{ name = 'Bad'; host = 'a;calc'; protocol = 'ssh'; port = '22'; vpn = 'seoul-dc' } $profs @()
    @(Test-BookmarkRecord $r @('seoul-dc')).Count | Should BeGreaterThan 0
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
  It 'preserves the report scroll position (first visible line via EM_GETFIRSTVISIBLELINE, restored with EM_LINESCROLL)' {
    $script:trayText | Should Match '0xCE'
    $script:trayText | Should Match '0xB6'
  }
  It 'repaints the report box fully after a text change and never switches redraw off while scrolling it (#33)' {
    $script:trayText | Should Match 'RedrawWindow\(\$h'
    $script:trayText | Should Not Match '0x000B, \[IntPtr\]0'
  }
  It 'uses a plain TextBox (not a RichTextBox) for the report so its scroll bars can follow the dark theme' {
    $script:trayText | Should Match '\$txt = New-Object System\.Windows\.Forms\.TextBox'
    $script:trayText | Should Not Match 'New-Object System\.Windows\.Forms\.RichTextBox'
  }
  It 'reads the CLI output file with FileShare.ReadWrite' {
    $script:trayText | Should Match 'FileShare\]::ReadWrite'
    $script:trayText | Should Not Match 'Get-Content \$script:jobOut'
  }
  It 'follows the Windows light/dark theme setting' {
    $script:trayText | Should Match 'AppsUseLightTheme'
  }
  It 'binds F5, Enter, Delete, Ctrl+N and Ctrl+B (bookmark manager)' {
    $script:trayText | Should Match "'F5'"
    $script:trayText | Should Match "'Enter'"
    $script:trayText | Should Match "'Delete'"
    $script:trayText | Should Match "KeyCode -eq 'N'"
    $script:trayText | Should Match "KeyCode -eq 'B'"
    $script:trayText | Should Match 'Show-BookmarkManager'
  }
  It 'integrates bookmarks: module is dot-sourced, view toggle, tray submenu and Quick Connect through the CLI launcher' {
    $script:trayText | Should Match "openconnectsg-bookmarks\.ps1"
    $script:trayText | Should Match 'New-ViewToggle'
    $script:trayText | Should Match 'Add-BookmarkMenu'
    $script:trayText | Should Match "'--yes'"
    $script:trayText | Should Match "'open', .bm\.id"
  }
  It 'never writes secrets or passwords for bookmarks (no password fields in the editor)' {
    $m = [regex]::Match($script:trayText, 'function Show-BookmarkEditor.*?function Update-ManagerList', 'Singleline')
    $m.Success | Should Be $true
    $m.Value | Should Not Match '(?i)password|passphrase|secret|token'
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

Describe 'Tray layout audit (Get-LayoutIssues) detects what it claims to' {
  $mk = {
    $f = New-Object System.Windows.Forms.Form
    $f.StartPosition = 'Manual'; $f.Location = New-Object System.Drawing.Point(-3000, -3000); $f.ShowInTaskbar = $false
    $f.ClientSize = New-Object System.Drawing.Size(300, 200)
    return $f
  }
  It 'reports nothing for a well-formed layout' {
    $f = & $mk
    $b1 = New-Object System.Windows.Forms.Button; $b1.Text = 'OK'; $b1.SetBounds(10, 10, 80, 30)
    $b2 = New-Object System.Windows.Forms.Button; $b2.Text = 'Cancel'; $b2.SetBounds(100, 10, 80, 30)
    $f.Controls.AddRange(@($b1, $b2)); $f.Show(); [System.Windows.Forms.Application]::DoEvents()
    @(Get-LayoutIssues $f).Count | Should Be 0
    $f.Dispose()
  }
  It 'reports overlapping siblings' {
    $f = & $mk
    $b1 = New-Object System.Windows.Forms.Button; $b1.Text = 'A'; $b1.SetBounds(10, 10, 80, 30)
    $b2 = New-Object System.Windows.Forms.Button; $b2.Text = 'B'; $b2.SetBounds(60, 20, 80, 30)
    $f.Controls.AddRange(@($b1, $b2)); $f.Show(); [System.Windows.Forms.Application]::DoEvents()
    (@(Get-LayoutIssues $f) -join '|') | Should Match 'overlap:'
    $f.Dispose()
  }
  It 'reports a control extending outside its parent' {
    $f = & $mk
    $b = New-Object System.Windows.Forms.Button; $b.Text = 'Far'; $b.SetBounds(250, 10, 80, 30)
    $f.Controls.Add($b); $f.Show(); [System.Windows.Forms.Application]::DoEvents()
    (@(Get-LayoutIssues $f) -join '|') | Should Match 'outside:'
    $f.Dispose()
  }
  It 'reports fixed-size text that does not fit' {
    $f = & $mk
    $l = New-Object System.Windows.Forms.Label; $l.AutoSize = $false; $l.Text = 'A very long caption that cannot fit in this label'; $l.SetBounds(10, 10, 40, 20)
    $f.Controls.Add($l); $f.Show(); [System.Windows.Forms.Application]::DoEvents()
    (@(Get-LayoutIssues $f) -join '|') | Should Match 'clipped:'
    $f.Dispose()
  }
  It 'reports status-bar items that no longer fit' {
    $f = & $mk
    $ss = New-Object System.Windows.Forms.StatusStrip; $ss.LayoutStyle = 'HorizontalStackWithOverflow'
    foreach ($i in 1..6) { $it = New-Object System.Windows.Forms.ToolStripStatusLabel; $it.Text = ('very long status item number ' + $i); [void]$ss.Items.Add($it) }
    $f.Controls.Add($ss); $f.Show(); [System.Windows.Forms.Application]::DoEvents()
    $r = (@(Get-LayoutIssues $f) -join '|')
    $f.Dispose()
    $r | Should Match 'status item'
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
    $store = Join-Path $tmp 'bookmarks.json'
    $seed = '[{"id":"bm-web01","name":"Prod Web 01","host":"10.20.1.15","port":22,"protocol":"ssh","vpnProfile":"openconnect_t_vpn1","user":"ubuntu","autoConnect":true,"connectTimeout":30,"createdAt":"2026-12-08T00:00:00Z"},{"id":"bm-wiki","name":"Confluence","host":"wiki.internal.corp","port":443,"protocol":"https","path":"/dashboard.action","vpnProfile":"openconnect_t_vpn1","autoConnect":true,"connectTimeout":30,"createdAt":"2026-12-08T00:00:00Z"},{"id":"bm-orphan","name":"Orphan RDP","host":"10.9.9.9","port":3389,"protocol":"rdp","vpnProfile":"gone-vpn","autoConnect":false,"connectTimeout":30,"createdAt":"2026-12-08T00:00:00Z"}]'
    [System.IO.File]::WriteAllText($store, $seed, (New-Object System.Text.UTF8Encoding($false)))
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe')
    $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$script:tray`""
    $psi.UseShellExecute = $false
    foreach ($kv in @{ OCSG_TRAY_NOELEVATE = '1'; OCSG_TRAY_ROOT = (Join-Path $tmp 'profiles'); OCSG_TRAY_SNAPSHOT = $snap
                       OCSG_TRAY_THEME = $theme; OCSG_TRAY_INSTANCE = ('_t' + [guid]::NewGuid().ToString('N').Substring(0, 6))
                       OCSG_TRAY_SCALE = $scale; TEMP = $tmp; TMP = $tmp; OCSG_BOOKMARKS_FILE = $store }.GetEnumerator()) {
      if ($kv.Value) { $psi.EnvironmentVariables[$kv.Key] = [string]$kv.Value }
    }
    $p = [System.Diagnostics.Process]::Start($psi)
    $done = $p.WaitForExit(60000)
    if (-not $done) { $p.Kill() }
    $errLog = Join-Path $tmp 'openconnectsg-tray-error.log'
    $state = @{}
    foreach ($sf in @(Get-ChildItem $snap -Filter 'state-*.json' -ErrorAction SilentlyContinue)) { $state[$sf.BaseName -replace '^state-', ''] = (Get-Content -Raw -Encoding UTF8 $sf.FullName | ConvertFrom-Json) }
    return [pscustomobject]@{ Done = $done; Exit = $p.ExitCode; State = $state; Store = @(Get-Bookmarks -File $store); Shots = @(Get-ChildItem $snap -Filter *.png -ErrorAction SilentlyContinue); ErrLog = $(if (Test-Path $errLog) { Get-Content -Raw $errLog } else { '' }); Dir = $tmp }
  }

  foreach ($case in @(@('light', ''), @('dark', ''), @('light', '1.25'), @('dark', '1.5'), @('light', '2'))) {
    $th = $case[0]; $sc = $case[1]
    $label = "$th theme" + $(if ($sc) { ", simulated ${sc}x DPI" } else { '' })
    It "starts, renders and exits cleanly ($label)" {
      if (-not $interactive) { Set-TestInconclusive 'needs an interactive desktop session'; return }
      $r = & $run $th $sc
      # A screen capture taken while the display is off / locked / switching is near-empty; that is the desktop, not the app. Retry once.
      if (@($r.Shots | Where-Object { $_.Length -lt 5000 -and $_.Name -notlike '*menusub*' }).Count -gt 0) { Remove-Item $r.Dir -Recurse -Force -ErrorAction SilentlyContinue; $r = & $run $th $sc }
      try {
        $r.Done | Should Be $true
        $r.Exit | Should Be 0
        $r.ErrLog | Should BeNullOrEmpty
        @($r.Shots).Count | Should Be 7                      # normal, minimum size, bookmarks, tray menu, tray submenu, manager, editor
        (@($r.Shots | Where-Object { $_.Length -lt 5000 -and $_.Name -notlike '*menusub*' } | ForEach-Object { '{0}={1}' -f $_.Name, $_.Length }) -join ', ') | Should BeNullOrEmpty   # the submenu is only two small items; names the small shot on failure
        # Bookmark view (state dump works even when the desktop is locked and screenshots show the lock screen)
        $b = $r.State['bookmarks']
        $b.view | Should Be 'bookmarks'
        $b.installIssue | Should BeNullOrEmpty      # the repository src folder is a complete installation
        $b.bookmarkListVisible | Should Be $true
        $b.profileListVisible | Should Be $false
        $b.quickConnectVisible | Should Be $true
        @($b.bookmarkRows).Count | Should Be 3
        $b.bookmarkRows[0] | Should Match '^VPN 꺼짐\|Prod Web 01\|10\.20\.1\.15:22\|SSH\|'
        $b.bookmarkRows[2] | Should Match '^VPN 미등록\|Orphan RDP'
        ($b.bookmarkKeys -join ',') | Should Be 'Disconnected,Disconnected,Error'
        (@($b.menuTop) -join '|') | Should Match '북마크 \(Bookmarks\)'
        # Cascading tray menu: every profile has a submenu with its actions, drawn by the palette renderer
        (@($b.menuProfileGroups) -join '|') | Should Match 'vpn1\.example\.com\) => 연결 ; 연결 해제'
        $b.menuRenderer | Should Be 'MenuRenderer'
        (@($b.menuBookmarkGroups) -join '|') | Should Match 'Prod Web 01  \(SSH\) ; Confluence  \(Web\)'
        (@($b.menuBookmarkGroups) -join '|') | Should Match 'gone-vpn \(미등록\) =>'
        # Layout audit at this DPI scale: no overlap, no controls outside their parent, no clipped text (all stages and dialogs)
        foreach ($stage in 'normal', 'min', 'bookmarks', 'editor', 'managerwin') {
          $st = $r.State[$stage]
          $st | Should Not BeNullOrEmpty
          (@($st.layoutIssues) -join ' ; ') | Should BeNullOrEmpty
        }
        # Column headers are drawn in the palette colour (the native header stays white in the dark theme)
        $pnl = if ($th -eq 'dark') { '#272727' } else { '#F9F9F9' }
        $b.headerPixels.profiles.left | Should Be $pnl
        $b.headerPixels.profiles.right | Should Be $pnl
        $b.headerPixels.bookmarks.left | Should Be $pnl
        $b.headerPixels.bookmarks.right | Should Be $pnl
        # Disabled buttons stay readable (#33): their text keeps a usable contrast against the button face
        $db = $r.State['normal'].uiPixels.disabledButton
        $db.enabled | Should Be $false
        ([double]$db.contrast -ge $(if ($th -eq 'dark') { 4.0 } else { 2.5 })) | Should Be $true
        # Tray menu (#34): connection marker is a dot in the connected colour, the text is vertically centred in its item
        $mp = $r.State['menu'].uiPixels.menu
        $mp.dot | Should Be $mp.dotExpected
        ([Math]::Abs([int]$mp.textTopMargin - [int]$mp.textBottomMargin) -le [int]([Math]::Ceiling(4 * [double]$b.scale))) | Should Be $true
        # Report box (#33): the text is in the control and starts at the first line
        [int]$r.State['normal'].reportFirstVisibleLine | Should Be 0
        [int]$r.State['normal'].reportLength | Should BeGreaterThan 20
        # Editor: protocol change sets the default port and enables the matching fields
        $e = $r.State['editor']
        $e.editorProtocols | Should Be 'ssh,http,https,rdp'
        $e.editorPortAfterHttps | Should Be '443'
        $e.editorPathEnabled | Should Be $true
        $e.editorKeyEnabled | Should Be $false
        $e.editorVpnItems | Should Be 1
        # Native inputs follow the theme (combo boxes dark, no white spin button, flat dark check boxes)
        $inp = if ($th -eq 'dark') { '#1C1C1C' } else { '#FFFFFF' }
        $e.editorProtoBack | Should Be $inp
        $e.editorVpnBack | Should Be $inp
        $e.editorTimeoutType | Should Be 'TextBox'
        $e.editorAutoFlat | Should Be $(if ($th -eq 'dark') { 'Flat' } else { 'Standard' })
        $e.mainAutoFlat | Should Be $(if ($th -eq 'dark') { 'Flat' } else { 'Standard' })
        # Scripted add + edit through the real dialogs reached bookmarks.json
        $added = @($r.Store | Where-Object { $_.name -eq 'Selftest Renamed' })
        $added.Count | Should Be 1
        $added[0].id | Should Be 'bm-selftest-added'
        $added[0].protocol | Should Be 'https'
        $added[0].port | Should Be 443
        $added[0].path | Should Be '/portal'
        $added[0].description | Should Be 'edited by selftest'
        (@($added[0].tags) -join ',') | Should Be 'a,b'
        @($r.Store).Count | Should Be 4
      } finally { Remove-Item $r.Dir -Recurse -Force -ErrorAction SilentlyContinue }
    }
  }
}

Describe 'Tray residency (accelerated soak, tests\tools\Measure-TrayResidency.ps1)' {
  It 'shows no handle / GDI / USER / memory growth over repeated view switches, rebuilds, theme changes, hide/show and dialogs' {
    if (-not [Environment]::UserInteractive) { Set-TestInconclusive 'needs an interactive desktop session'; return }
    $r = & (Join-Path $script:root 'tests\tools\Measure-TrayResidency.ps1') -Cycles 100
    $r.ErrorLog | Should BeNullOrEmpty
    @($r.Samples).Count | Should BeGreaterThan 7
    $detail = "growth: $(($r.Growth.Keys | ForEach-Object { '{0}={1}' -f $_, $r.Growth[$_] }) -join ', ')"
    if (-not $r.Passed) { throw "resource growth above limits ($detail)" }
  }
}
