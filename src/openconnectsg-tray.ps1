#Requires -Version 5.1
<#
.SYNOPSIS
  openconnectsg-tray - System tray GUI for OpenConnectSg.
.DESCRIPTION
  Small WinForms window + notification-area icon on top of the openconnectsg CLI.
  - Connect / disconnect profiles (calls `openconnectsg.ps1 connect|disconnect`)
  - Close button hides the window to the tray
  - Shows which network each connection uses: the physical adapter that reaches
    the VPN gateway, the tunnel IP, the subnets routed into the tunnel, and where
    all other traffic goes. A route lookup box answers "which network does X use?"
  - Optional auto-start at Windows logon (scheduled task, highest privileges, no UAC prompt)
.NOTES
  Save encoding: UTF-8 with BOM, CRLF line endings.
  Usage: openconnectsg tray   (or run this file with powershell -File)
  -Hidden : start minimized to the tray (used by the logon task)
#>
param([switch]$Hidden)
$ErrorActionPreference = 'Stop'

$programFiles = if ([string]::IsNullOrWhiteSpace($env:ProgramFiles)) { 'C:\Program Files' } else { $env:ProgramFiles }
$ocRoot      = Join-Path $programFiles 'OpenConnect'
$root        = if ($env:OCSG_TRAY_ROOT) { $env:OCSG_TRAY_ROOT } else { Join-Path $ocRoot 'profiles' }   # OCSG_TRAY_ROOT: test fixtures only
$binDir      = Join-Path $ocRoot 'bin'
$defaultFile = Join-Path $root 'default.txt'
$cliPs1      = Join-Path $PSScriptRoot 'openconnectsg.ps1'
if (-not (Test-Path $cliPs1)) { $cliPs1 = Join-Path $binDir 'openconnectsg.ps1' }
$taskName    = 'OpenConnectSg Tray'
# Host bookmarks module (functions only); without it the bookmark UI is simply not offered.
$bmLib = Join-Path $PSScriptRoot 'openconnectsg-bookmarks.ps1'
if (-not (Test-Path $bmLib)) { $bmLib = Join-Path $binDir 'openconnectsg-bookmarks.ps1' }
if (Test-Path $bmLib) { . $bmLib }
$script:bmAvailable = [bool](Get-Command Get-Bookmarks -ErrorAction SilentlyContinue)

# --- Elevation: service start/stop needs admin. Re-launch elevated once. ---
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
  [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin -and -not $env:OCSG_TRAY_NOELEVATE) {
  $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"")
  if ($Hidden) { $argList += '-Hidden' }
  try { Start-Process powershell.exe -Verb RunAs -ArgumentList $argList } catch { }
  exit
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
if (-not ('OcsgTray.Native' -as [type])) {
  Add-Type -Namespace OcsgTray -Name Native -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
[DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr handle);
[DllImport("user32.dll")] public static extern uint GetGuiResources(IntPtr hProcess, uint uiFlags);
[DllImport("user32.dll")] public static extern int GetScrollPos(IntPtr hWnd, int nBar);
[DllImport("user32.dll")] public static extern bool RedrawWindow(IntPtr hWnd, IntPtr lprcUpdate, IntPtr hrgnUpdate, uint flags);
[DllImport("uxtheme.dll", EntryPoint = "#135")] public static extern int SetPreferredAppMode(int mode);
[DllImport("uxtheme.dll", EntryPoint = "#136")] public static extern void FlushMenuThemes();
[DllImport("uxtheme.dll", EntryPoint = "#133")] public static extern bool AllowDarkModeForWindow(IntPtr hWnd, bool allow);
[DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);
[DllImport("user32.dll", EntryPoint = "SendMessage")] public static extern IntPtr SendMessagePoint(IntPtr hWnd, int msg, IntPtr wParam, ref POINT lParam);
[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr hWnd, int attr, ref int value, int size);
[DllImport("uxtheme.dll", CharSet = CharSet.Unicode)] public static extern int SetWindowTheme(IntPtr hWnd, string appName, string idList);
[StructLayout(LayoutKind.Sequential)] public struct POINT { public int X; public int Y; }
'@
}
# Windows 11 style context menu renderer (no image gutter strip, rounded hover, thin separators, check mark, chevron arrows).
# ToolStrip renderers can only be customised by subclassing, hence a small C# type.
if (-not ('OcsgTray.MenuRenderer' -as [type])) {
  Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;
namespace OcsgTray {
  public class MenuColors : ProfessionalColorTable {
    public Color Back = Color.Black;
    public Color Edge = Color.Gray;
    public override Color ToolStripDropDownBackground { get { return Back; } }
    public override Color MenuBorder { get { return Edge; } }
    public override Color ImageMarginGradientBegin { get { return Back; } }
    public override Color ImageMarginGradientMiddle { get { return Back; } }
    public override Color ImageMarginGradientEnd { get { return Back; } }
    public override Color MenuItemBorder { get { return Back; } }
    public override Color MenuItemSelected { get { return Back; } }
    public override Color MenuItemSelectedGradientBegin { get { return Back; } }
    public override Color MenuItemSelectedGradientEnd { get { return Back; } }
  }
  public class MenuRenderer : ToolStripProfessionalRenderer {
    public Color Back, Hover, Edge, Fore, Muted, Dot;
    public float Scale = 1f;
    public MenuRenderer(Color back, Color hover, Color edge, Color fore, Color muted, Color dot, float scale) : base(new MenuColors { Back = back, Edge = edge }) {
      Back = back; Hover = hover; Edge = edge; Fore = fore; Muted = muted; Dot = dot; Scale = scale; RoundedEdges = false;
    }
    protected override void OnRenderToolStripBackground(ToolStripRenderEventArgs e) {
      using (SolidBrush b = new SolidBrush(Back)) e.Graphics.FillRectangle(b, e.AffectedBounds);
    }
    protected override void OnRenderToolStripBorder(ToolStripRenderEventArgs e) {
      if (!(e.ToolStrip is ToolStripDropDown)) return;
      using (Pen p = new Pen(Edge)) e.Graphics.DrawRectangle(p, 0, 0, e.ToolStrip.Width - 1, e.ToolStrip.Height - 1);
    }
    protected override void OnRenderImageMargin(ToolStripRenderEventArgs e) { }
    protected override void OnRenderMenuItemBackground(ToolStripItemRenderEventArgs e) {
      if (!e.Item.Selected || !e.Item.Enabled) return;
      Graphics g = e.Graphics;
      g.SmoothingMode = SmoothingMode.AntiAlias;
      int inset = (int)Math.Round(4 * Scale), r = (int)Math.Round(6 * Scale);
      Rectangle rc = new Rectangle(inset, 1, e.Item.Width - 2 * inset, e.Item.Height - 2);
      using (GraphicsPath path = Round(rc, r))
      using (SolidBrush b = new SolidBrush(Hover)) g.FillPath(b, path);
    }
    protected override void OnRenderItemText(ToolStripItemTextRenderEventArgs e) {
      e.TextColor = e.Item.Enabled ? Fore : Muted;
      // Vertically centre the text in the item (the default rectangle sits at the top once the item has extra padding).
      Size sz = TextRenderer.MeasureText(e.Graphics, e.Text, e.TextFont, new Size(int.MaxValue, int.MaxValue), TextFormatFlags.NoPadding);
      Rectangle r = e.TextRectangle;
      // CJK-capable fonts reserve a tall ascent, so Latin / Hangul ink sits below the middle of the line box: lift the box by that difference.
      float em = e.TextFont.SizeInPoints * e.Graphics.DpiY / 72f, lift = 0f;
      try {
        FontFamily ff = e.TextFont.FontFamily; FontStyle st = e.TextFont.Style;
        float asc = ff.GetCellAscent(st) * em / ff.GetEmHeight(st), desc = ff.GetCellDescent(st) * em / ff.GetEmHeight(st);
        lift = Math.Max(0f, (asc - desc) / 2f - 0.26f * em);
      } catch { }
      e.TextRectangle = new Rectangle(r.Left, (int)Math.Round((e.Item.Height - sz.Height) / 2f - lift), r.Width, sz.Height);
      e.TextFormat = (e.TextFormat & ~(TextFormatFlags.Top | TextFormatFlags.Bottom)) | TextFormatFlags.VerticalCenter;
      base.OnRenderItemText(e);
    }
    // Connection marker: a filled dot in the connected colour, centred in the left gutter and vertically in the item.
    protected override void OnRenderItemCheck(ToolStripItemImageRenderEventArgs e) {
      Graphics g = e.Graphics;
      g.SmoothingMode = SmoothingMode.AntiAlias;
      Rectangle c = e.ImageRectangle;
      float d = Math.Max(8f, 9f * Scale);
      float inset = (float)Math.Round(4 * Scale), cx = inset + 9f * Scale, cy = e.Item.Height / 2f;
      using (SolidBrush b = new SolidBrush(Dot)) g.FillEllipse(b, cx - d / 2f, cy - d / 2f, d, d);
    }
    protected override void OnRenderArrow(ToolStripArrowRenderEventArgs e) {
      Graphics g = e.Graphics;
      g.SmoothingMode = SmoothingMode.AntiAlias;
      Rectangle a = e.ArrowRectangle;
      float cx = a.Left + a.Width / 2f, cy = a.Top + a.Height / 2f, s = 3.2f * Scale;
      using (Pen p = new Pen(e.Item.Enabled ? Fore : Muted, Math.Max(1.4f, 1.4f * Scale)) { StartCap = LineCap.Round, EndCap = LineCap.Round, LineJoin = LineJoin.Round }) {
        g.DrawLines(p, new PointF[] { new PointF(cx - s * 0.6f, cy - s), new PointF(cx + s * 0.6f, cy), new PointF(cx - s * 0.6f, cy + s) });
      }
    }
    protected override void OnRenderSeparator(ToolStripSeparatorRenderEventArgs e) {
      int y = e.Item.Height / 2, pad = (int)Math.Round(10 * Scale);
      using (Pen p = new Pen(Edge)) e.Graphics.DrawLine(p, pad, y, e.Item.Width - pad, y);
    }
    static GraphicsPath Round(Rectangle r, int radius) {
      int d = Math.Max(2, radius * 2);
      GraphicsPath gp = new GraphicsPath();
      gp.AddArc(r.Left, r.Top, d, d, 180, 90);
      gp.AddArc(r.Right - d, r.Top, d, d, 270, 90);
      gp.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
      gp.AddArc(r.Left, r.Bottom - d, d, d, 90, 90);
      gp.CloseFigure();
      return gp;
    }
  }
}
'@
}
[void][OcsgTray.Native]::ShowWindow([OcsgTray.Native]::GetConsoleWindow(), 0)
[void][OcsgTray.Native]::SetProcessDPIAware()
[System.Windows.Forms.Application]::EnableVisualStyles()
# An exception escaping a WinForms event handler would end the process; log it and keep running.
$script:errLog = Join-Path $env:TEMP 'openconnectsg-tray-error.log'
[System.Windows.Forms.Application]::SetUnhandledExceptionMode([System.Windows.Forms.UnhandledExceptionMode]::CatchException)
[System.Windows.Forms.Application]::add_ThreadException({
    param($s, $e)
    try { [System.IO.File]::AppendAllText($script:errLog, "$(Get-Date -Format 's') $($e.Exception.ToString())`r`n$($e.Exception.ErrorRecord.ScriptStackTrace)`r`n", [System.Text.Encoding]::UTF8) } catch { }
  })

# --- Single instance: a second launch just brings the existing window to front (OCSG_TRAY_INSTANCE: isolates test runs) ---
$created = $false
$script:mutex = New-Object System.Threading.Mutex($true, "Local\OpenConnectSgTray$($env:OCSG_TRAY_INSTANCE)", [ref]$created)
$script:showEvt = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, "Local\OpenConnectSgTrayShow$($env:OCSG_TRAY_INSTANCE)")
if (-not $created) { [void]$script:showEvt.Set(); exit }

# ============================================================================
#  Data helpers
# ============================================================================
function Get-ConfValue($lines, $key) {
  $l = $lines | Where-Object { $_ -match "^$key=" } | Select-Object -First 1
  if ($l) { return ($l -replace "^$key=", '').Trim() }
  return ''
}

function Get-TrayProfiles {
  $list = New-Object System.Collections.ArrayList
  if (-not (Test-Path $root)) { return ,$list }
  $def = ''
  if (Test-Path $defaultFile) { $def = (Get-Content $defaultFile -Raw).Trim() }
  foreach ($d in (Get-ChildItem -Path $root -Directory | Sort-Object Name)) {
    $conf = Join-Path $d.FullName 'openconnect.conf'
    if (-not (Test-Path $conf)) { continue }
    $c = @(Get-Content $conf -ErrorAction SilentlyContinue)
    $server = Get-ConfValue $c 'server'
    $hostName = $server; $port = 443
    try { $u = [Uri]$server; $hostName = $u.Host; $port = $u.Port } catch { }
    $proto = Get-ConfValue $c 'protocol'; if (-not $proto) { $proto = 'anyconnect' }
    $alias = ''; $lf = Join-Path $d.FullName 'label.txt'
    if (Test-Path $lf) { $alias = (Get-Content $lf -Raw).Trim() }
    $user = Get-ConfValue $c 'user'
    $uf = Join-Path $d.FullName 'user.txt'
    if (-not $user -and (Test-Path $uf)) { $user = (Get-Content $uf -Raw).Trim() }
    $svc = Get-Service -Name $d.Name -ErrorAction SilentlyContinue
    [void]$list.Add([pscustomobject]@{
      Name      = $d.Name
      Dir       = $d.FullName
      Host      = $hostName
      Port      = $port
      Proto     = if ($proto -eq 'anyconnect') { 'Cisco' } elseif ($proto -eq 'fortinet') { 'Fortinet' } else { $proto }
      User      = $user
      Alias     = $alias
      Display   = if ($alias) { $alias } else { "$user@$hostName" }
      SvcStatus = if ($svc) { [string]$svc.Status } else { 'N/A' }
      IsDefault = ($d.Name -eq $def)
    })
  }
  return ,$list
}

# The tunnel adapter is "OpenConnect Tunnel", named after the gateway host.
# Uses the .NET API (a few ms) instead of Get-NetAdapter (~200 ms) since it runs on every poll.
function Get-TunnelAdapter($p) {
  $all = @([System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | Where-Object {
      $_.Description -like 'OpenConnect Tunnel*' -and $_.OperationalStatus -eq 'Up' })
  $m = $all | Where-Object { $_.Name -eq $p.Host -or $_.Name -like "$($p.Host) *" } | Select-Object -First 1
  if (-not $m -and $all.Count -eq 1) { $m = $all[0] }
  if (-not $m) { return $null }
  $idx = 0
  try { $idx = $m.GetIPProperties().GetIPv4Properties().Index } catch { }
  return [pscustomobject]@{ Name = $m.Name; ifIndex = $idx }
}

# Connected = service running AND tunnel adapter up with an address.
# ---- Self-check at start (issues #23, #27) ----
# Same list as Get-InstallIssues in openconnectsg.ps1 (a test keeps the two in sync): files an upgrade started by an older
# version may not have installed.
function Get-TrayInstallIssues([string]$BinDir) {
  $need = @('openconnectsg.ps1', 'openconnectsg.cmd', 'init-openconnectsg.ps1', 'openconnectsg-tray.ps1', 'openconnectsg-bookmarks.ps1',
            'icons\ocsg-connected.ico', 'icons\ocsg-connecting.ico', 'icons\ocsg-disconnected.ico', 'icons\ocsg-error.ico')
  return @($need | Where-Object { -not (Test-Path -LiteralPath (Join-Path $BinDir $_)) })
}

# Legacy (<= v1.0.4c) text-log leftovers of one profile: NSSM AppStdout/AppStderr/rotate values and the logs\ folder. Idempotent.
# Returns what was removed. Needs administrator rights for the registry part; a log file still held by a running service
# is removed on a later start.
function Clear-LegacyLogs([string]$ProfileDir) {
  $removed = New-Object System.Collections.ArrayList
  $name = Split-Path -Leaf $ProfileDir
  try {
    $key = "HKLM:\SYSTEM\CurrentControlSet\Services\$name\Parameters"
    if (Test-Path $key) {
      $props = Get-ItemProperty -Path $key -ErrorAction SilentlyContinue
      foreach ($n in 'AppStdout', 'AppStderr', 'AppRotateFiles', 'AppRotateBytes') {
        if ($props -and $null -ne $props.$n) { Remove-ItemProperty -Path $key -Name $n -ErrorAction SilentlyContinue; [void]$removed.Add($n) }
      }
    }
  } catch { }
  try {
    $ld = Join-Path $ProfileDir 'logs'
    if (Test-Path -LiteralPath $ld) { Remove-Item -LiteralPath $ld -Recurse -Force -ErrorAction SilentlyContinue; if (-not (Test-Path -LiteralPath $ld)) { [void]$removed.Add('logs') } }
  } catch { }
  return $removed.ToArray()
}

function Get-ConnState($p) {
  if ($p.SvcStatus -ne 'Running') {
    if ($p.SvcStatus -match 'Pending') { return 'Connecting' }
    return 'Disconnected'
  }
  $a = Get-TunnelAdapter $p
  if ($a) { return 'Connected' }
  return 'Connecting'
}

function Get-StateText($s) {
  switch ($s) { 'Connected' { '연결됨' } 'Connecting' { '연결 중…' } default { '끊김' } }
}

function Resolve-IPv4($h) {
  $ip = $null
  if ([System.Net.IPAddress]::TryParse($h, [ref]$ip)) { return $ip.ToString() }
  try {
    $a = [System.Net.Dns]::GetHostAddresses($h) | Where-Object { $_.AddressFamily -eq 'InterNetwork' } | Select-Object -First 1
    if ($a) { return $a.ToString() }
  } catch { }
  return $null
}

# Which local adapter / network a destination IP leaves through.
function Get-PathTo($ip) {
  try {
    $r = @(Find-NetRoute -RemoteIPAddress $ip -ErrorAction Stop)
    $route = $r | Where-Object { $_.PSObject.Properties['NextHop'] } | Select-Object -First 1
    $addr  = $r | Where-Object { $_.PSObject.Properties['IPAddress'] } | Select-Object -First 1
    if (-not $route) { return $null }
    $ad  = Get-NetAdapter -InterfaceIndex $route.InterfaceIndex -ErrorAction SilentlyContinue
    $net = Get-NetConnectionProfile -InterfaceIndex $route.InterfaceIndex -ErrorAction SilentlyContinue | Select-Object -First 1
    $isVpn = $ad -and $ad.InterfaceDescription -like 'OpenConnect Tunnel*'
    return [pscustomobject]@{
      Alias   = $route.InterfaceAlias
      Desc    = if ($ad) { $ad.InterfaceDescription } else { '' }
      NetName = if ($net) { $net.Name } else { '' }
      Source  = if ($addr) { $addr.IPAddress } else { '' }
      NextHop = $route.NextHop
      Prefix  = $route.DestinationPrefix
      IsVpn   = [bool]$isVpn
    }
  } catch { return $null }
}

function Format-Path($pt) {
  if (-not $pt) { return '경로를 찾을 수 없음' }
  $name = $pt.Alias
  if ($pt.NetName -and $pt.NetName -ne $pt.Alias) { $name += " [$($pt.NetName)]" }
  $hop = if ($pt.NextHop -and $pt.NextHop -ne '0.0.0.0') { " → 게이트웨이 $($pt.NextHop)" } else { ' (직접 연결)' }
  $tag = if ($pt.IsVpn) { 'VPN 터널' } else { '일반 네트워크' }
  return "$tag · $name · 출발 IP $($pt.Source)$hop"
}

function Get-TunnelRoutes($ad) {
  $ips = @(Get-NetIPAddress -InterfaceIndex $ad.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue)
  $own = @($ips | ForEach-Object { "$($_.IPAddress)/32" })
  $onlink = @($ips | ForEach-Object {
      $b = [System.Net.IPAddress]::Parse($_.IPAddress).GetAddressBytes(); [Array]::Reverse($b)
      $v = [BitConverter]::ToUInt32($b, 0)
      $mask = if ($_.PrefixLength -eq 0) { 0 } else { [uint32](([uint64]4294967295 -shl (32 - $_.PrefixLength)) -band 4294967295) }
      $nb = [BitConverter]::GetBytes([uint32]($v -band $mask)); [Array]::Reverse($nb)
      "$([System.Net.IPAddress]::new($nb))/$($_.PrefixLength)"
    })
  $routes = @(Get-NetRoute -InterfaceIndex $ad.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object {
      $d = $_.DestinationPrefix
      $d -ne '255.255.255.255/32' -and $d -ne '224.0.0.0/4' -and
      -not ($d -like '*.255/32') -and ($own -notcontains $d) -and ($onlink -notcontains $d)
    } | ForEach-Object { $_.DestinationPrefix } | Sort-Object -Unique)
  # sort numerically by network address
  $routes = @($routes | Sort-Object { $o = ($_ -split '/')[0] -split '\.'; '{0:D3}{1:D3}{2:D3}{3:D3}' -f [int]$o[0], [int]$o[1], [int]$o[2], [int]$o[3] })
  return [pscustomobject]@{ IPs = $ips; Routes = $routes }
}

#  Route hierarchy: groups the tunnel routes by containment under private ranges
#  (10/8, 172.16/12, 192.168/16) or their first octet, drawn as a text tree.
function ConvertTo-Net([string]$prefix) {
  $parts = $prefix -split '/'
  $b = [System.Net.IPAddress]::Parse($parts[0]).GetAddressBytes(); [Array]::Reverse($b)
  $len = [int]$parts[1]
  $mask = if ($len -eq 0) { [uint32]0 } else { [uint32](([uint64]4294967295 -shl (32 - $len)) -band 4294967295) }
  return [pscustomobject]@{ Prefix = $prefix; Net = [uint32]([BitConverter]::ToUInt32($b, 0) -band $mask); Len = $len; Mask = $mask }
}

function Test-NetContains($outer, $inner) {
  return $outer.Len -le $inner.Len -and (([uint32]($inner.Net -band $outer.Mask)) -eq $outer.Net)
}

function Get-RangeHint($n) {
  $o = $n.Prefix.Split('/')[0].Split('.')
  switch ($n.Len) {
    32 { return '단일 호스트' }
    24 { return "$($o[0]).$($o[1]).$($o[2]).x" }
    16 { return "$($o[0]).$($o[1]).x.x" }
    8  { return "$($o[0]).x.x.x" }
  }
  $last = [uint32]($n.Net -bor (-bnot $n.Mask -band 4294967295))
  $lb = [BitConverter]::GetBytes($last); [Array]::Reverse($lb)
  return "$($n.Prefix.Split('/')[0]) ~ $([System.Net.IPAddress]::new($lb))"
}

function Format-RouteTree([string[]]$routes) {
  $nodes = @($routes | ForEach-Object { ConvertTo-Net $_ } | Sort-Object Len, Net)
  # Virtual top-level groups
  $groups = New-Object System.Collections.ArrayList
  foreach ($g in @(@('10.0.0.0/8', '사설'), @('172.16.0.0/12', '사설'), @('192.168.0.0/16', '사설'))) {
    $gn = ConvertTo-Net $g[0]
    if ($nodes | Where-Object { Test-NetContains $gn $_ }) { [void]$groups.Add([pscustomobject]@{ N = $gn; Kind = $g[1] }) }
  }
  foreach ($n in $nodes) {
    if ($groups | Where-Object { Test-NetContains $_.N $n }) { continue }
    $first = "$($n.Prefix.Split('.')[0]).0.0.0/8"
    if (-not ($groups | Where-Object { $_.N.Prefix -eq $first })) {
      [void]$groups.Add([pscustomobject]@{ N = (ConvertTo-Net $first); Kind = '공인' })
    }
  }
  $groups = @($groups | Sort-Object { $_.N.Net })

  $tree = @{}   # prefix -> children list
  $all = @()
  foreach ($g in $groups) {
    $isRoute = [bool]($nodes | Where-Object { $_.Prefix -eq $g.N.Prefix })
    $all += [pscustomobject]@{ N = $g.N; Virtual = -not $isRoute; Kind = $g.Kind }
  }
  foreach ($n in $nodes) {
    if ($all | Where-Object { $_.N.Prefix -eq $n.Prefix }) { continue }
    $all += [pscustomobject]@{ N = $n; Virtual = $false; Kind = '' }
  }
  # Bundle 2+ subnets sharing the same /16 (when no /16 route exists) under a [x.y.0.0/16] node
  $by16 = $nodes | Where-Object { $_.Len -gt 16 } | Group-Object { $o = $_.Prefix.Split('.'); "$($o[0]).$($o[1]).0.0/16" }
  foreach ($g in $by16) {
    if ($g.Count -lt 2) { continue }
    $n16 = ConvertTo-Net $g.Name
    if ($all | Where-Object { $_.N.Len -le 16 -and $_.N.Len -gt 8 -and -not $_.Virtual -and (Test-NetContains $_.N $n16) }) { continue }
    $all += [pscustomobject]@{ N = $n16; Virtual = $true; Kind = '' }
  }
  # parent = deepest other node that contains it (a public /8 bundle never holds a private range)
  $roots = @()
  foreach ($x in $all) {
    $parent = $all | Where-Object { $_ -ne $x -and $_.N.Len -lt $x.N.Len -and (Test-NetContains $_.N $x.N) -and
        -not ($_.Kind -eq '공인' -and $x.Kind -eq '사설') -and
        -not ($_.Kind -eq '공인' -and ($all | Where-Object { $_.Kind -eq '사설' -and (Test-NetContains $_.N $x.N) })) } |
      Sort-Object { $_.N.Len } -Descending | Select-Object -First 1
    if ($parent) {
      if (-not $tree.ContainsKey($parent.N.Prefix)) { $tree[$parent.N.Prefix] = @() }
      $tree[$parent.N.Prefix] += $x
    } else { $roots += $x }
  }

  $out = New-Object System.Collections.ArrayList
  $label = {
    param($x)
    $hint = Get-RangeHint $x.N
    if ($x.Virtual) { "[$($x.N.Prefix)]  $("$($x.Kind) $hint".Trim())" }
    elseif ($x.Kind) { "$($x.N.Prefix)  ($($x.Kind) $hint 전체)" }
    else { "$($x.N.Prefix)  ($hint)" }
  }
  $walk = $null
  $walk = {
    param($x, [string]$indent, [bool]$isLast, [bool]$isRoot)
    if ($isRoot) { [void]$out.Add((& $label $x)); $childIndent = '' }
    else {
      $branch = if ($isLast) { '└─ ' } else { '├─ ' }
      [void]$out.Add("$indent$branch$(& $label $x)")
      $childIndent = $indent + $(if ($isLast) { '   ' } else { '│  ' })
    }
    $kids = @($tree[$x.N.Prefix] | Where-Object { $_ } | Sort-Object { $_.N.Net }, { $_.N.Len })
    for ($k = 0; $k -lt $kids.Count; $k++) { & $walk $kids[$k] $childIndent ($k -eq $kids.Count - 1) $false }
  }
  foreach ($r in ($roots | Sort-Object { $_.N.Net })) { & $walk $r '' $true $true }
  return $out
}

function Get-NetworkReport($p) {
  if (-not $p) { return '프로필을 선택하세요.' }
  $sb = New-Object System.Text.StringBuilder
  $state = Get-ConnState $p
  [void]$sb.AppendLine("■ $($p.Display)   ($($p.Proto) · $($p.Host):$($p.Port))")
  [void]$sb.AppendLine("  상태: $(Get-StateText $state)")
  [void]$sb.AppendLine('')

  $gw = Resolve-IPv4 $p.Host
  [void]$sb.AppendLine('▶ VPN 서버까지 사용하는 네트워크')
  if ($gw) { [void]$sb.AppendLine("  $(Format-Path (Get-PathTo $gw))") }
  else { [void]$sb.AppendLine("  $($p.Host) 주소를 확인할 수 없음 (DNS)") }
  [void]$sb.AppendLine('')

  $ad = if ($state -ne 'Disconnected') { Get-TunnelAdapter $p } else { $null }
  if ($ad) {
    $t = Get-TunnelRoutes $ad
    $ipStr = ($t.IPs | ForEach-Object { "$($_.IPAddress)/$($_.PrefixLength)" }) -join ', '
    [void]$sb.AppendLine("▶ VPN 터널 어댑터: $($ad.Name)  (내 VPN IP: $ipStr)")
    $dns = @((Get-DnsClientServerAddress -InterfaceIndex $ad.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses)
    if ($dns.Count -gt 0) { [void]$sb.AppendLine("  VPN DNS: $($dns -join ', ')") }
    $full = $t.Routes | Where-Object { $_ -eq '0.0.0.0/0' -or $_ -eq '0.0.0.0/1' -or $_ -eq '128.0.0.0/1' }
    [void]$sb.AppendLine('')
    if ($full) {
      [void]$sb.AppendLine('▶ 모든 트래픽이 VPN으로 갑니다 (Full tunnel)')
    } else {
      [void]$sb.AppendLine("▶ VPN으로 가는 대역 (Split tunnel, $($t.Routes.Count)개)")
      for ($i = 0; $i -lt $t.Routes.Count; $i += 4) {
        $row = @($t.Routes[$i..([Math]::Min($i + 3, $t.Routes.Count - 1))] | ForEach-Object { $_.PadRight(20) })
        [void]$sb.AppendLine(('  ' + ($row -join '')).TrimEnd())
      }
      [void]$sb.AppendLine('')
      $inet = Get-PathTo '8.8.8.8'
      $other = if ($inet) { Format-Path $inet } else { '경로 없음' }
      [void]$sb.AppendLine('▶ 그 외 트래픽 (인터넷 등)')
      [void]$sb.AppendLine("  $other")
      [void]$sb.AppendLine('')
      [void]$sb.AppendLine('▶ VPN 대역 계층도  ([ ] = 묶음 표시용, 나머지는 실제 VPN 경로)')
      foreach ($l in (Format-RouteTree $t.Routes)) { [void]$sb.AppendLine("  $l") }
    }
  } elseif ($state -eq 'Connecting') {
    [void]$sb.AppendLine('▶ 터널 어댑터가 아직 올라오지 않았습니다 (인증/재연결 중).')
  } else {
    [void]$sb.AppendLine('▶ 연결되어 있지 않아 모든 트래픽이 일반 네트워크를 사용합니다.')
  }
  return $sb.ToString()
}

# ============================================================================
#  Auto-start (scheduled task at logon, highest privileges → no UAC prompt)
# ============================================================================
function Test-AutoStart { [bool](Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue) }

function Set-AutoStart([bool]$on) {
  if (-not $on) {
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
    return
  }
  $target = Join-Path $binDir 'openconnectsg-tray.ps1'
  if (-not (Test-Path $target)) { $target = $PSCommandPath }
  $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
  $act  = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$target`" -Hidden"
  $trg  = New-ScheduledTaskTrigger -AtLogOn -User $user
  $prin = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
  $set  = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
  Register-ScheduledTask -TaskName $taskName -Action $act -Trigger $trg -Principal $prin -Settings $set -Force | Out-Null
}

# ============================================================================
#  UI helpers (pure / testable: no dependency on the form)
# ============================================================================
# Read a file that another process may still be writing (FileShare.ReadWrite avoids IOException).
function Read-SharedText([string]$path) {
  if (-not (Test-Path -LiteralPath $path)) { return '' }
  $fs = $null
  try {
    $fs = New-Object System.IO.FileStream($path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    $sr = New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8, $true)
    return $sr.ReadToEnd()
  } catch { return '' }
  finally { if ($fs) { $fs.Dispose() } }
}

# Texts of one profile row (state, profile, server, kind, auto-start). Used for diff updates.
function Get-ListRowValues($p) {
  return @((Get-StateText $p.State), [string]$p.Display, "$($p.Host):$($p.Port)", [string]$p.Proto, $(if ($p.IsDefault) { '예' } else { '' }))
}

# True when Windows apps use the light theme (default light when the value is unavailable).
function Test-LightTheme {
  if ($env:OCSG_TRAY_THEME -eq 'dark') { return $false }
  if ($env:OCSG_TRAY_THEME -eq 'light') { return $true }
  try {
    $v = Get-ItemPropertyValue -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name 'AppsUseLightTheme' -ErrorAction Stop
    return ([int]$v -ne 0)
  } catch { return $true }
}

function Get-ThemePalette([bool]$light) {
  $c = { param($r, $g, $b) [System.Drawing.Color]::FromArgb($r, $g, $b) }
  if ($light) {
    return @{ Light = $true; Back = (& $c 243 243 243); Panel = (& $c 249 249 249); Input = (& $c 255 255 255); Fore = (& $c 28 28 28)
              Muted = (& $c 96 96 96); Button = (& $c 253 253 253); Border = (& $c 200 200 200); Select = (& $c 204 228 255); Hover = (& $c 232 232 232)
              Connected = (& $c 22 128 66); Connecting = (& $c 176 110 0); Disconnected = (& $c 100 116 139); Error = (& $c 200 30 30) }
  }
  return @{ Light = $false; Back = (& $c 32 32 32); Panel = (& $c 39 39 39); Input = (& $c 28 28 28); Fore = (& $c 235 235 235)
            Muted = (& $c 160 160 160); Button = (& $c 55 55 55); Border = (& $c 85 85 85); Select = (& $c 44 72 108); Hover = (& $c 62 62 62)
            Connected = (& $c 76 206 130); Connecting = (& $c 245 176 65); Disconnected = (& $c 150 163 184); Error = (& $c 248 113 113) }
}

function Get-StateColor([string]$state, $pal) {
  if ($pal.ContainsKey($state)) { return $pal[$state] }
  return $pal.Disconnected
}

# Overall icon state: Connected > Connecting > Error (last operation failed) > Disconnected.
function Get-OverallState($profiles, [bool]$lastFailed) {
  if (@($profiles | Where-Object { $_.State -eq 'Connected' }).Count -gt 0) { return 'Connected' }
  if (@($profiles | Where-Object { $_.State -eq 'Connecting' }).Count -gt 0) { return 'Connecting' }
  if ($lastFailed) { return 'Error' }
  return 'Disconnected'
}

# ---- Host bookmarks (FR-04): pure helpers (no UI state) ----
function Get-BookmarkKindText($bm) {
  switch ([string]$bm.protocol) { 'ssh' { 'SSH' } 'http' { 'Web' } 'https' { 'Web' } 'rdp' { 'RDP' } default { ([string]$bm.protocol).ToUpper() } }
}

# Health of one bookmark row. $profile: the mapped tray profile (or $null), $hc: @{ Up = bool } from the last port check (or $null).
function Get-BookmarkHealth($bm, $profile, $hc) {
  if (-not $profile) { return @{ Key = 'Error'; Text = 'VPN 미등록' } }
  if ($profile.State -eq 'Connecting') { return @{ Key = 'Connecting'; Text = 'VPN 연결 중…' } }
  if ($profile.State -ne 'Connected') { return @{ Key = 'Disconnected'; Text = 'VPN 꺼짐' } }
  if ($null -eq $hc) { return @{ Key = 'Connecting'; Text = '확인 중…' } }
  if ($hc.Up) { return @{ Key = 'Connected'; Text = '응답' } }
  return @{ Key = 'Error'; Text = '응답 없음' }
}

# Texts of one bookmark row (status, name, target, kind, VPN). Used for diff updates.
function Get-BookmarkRowValues($bm, $health, [string]$vpnDisplay) {
  return @([string]$health.Text, [string]$bm.name, "$($bm.host):$($bm.port)", (Get-BookmarkKindText $bm), $vpnDisplay)
}

# Bookmarks grouped by the VPN profile they use (menu: Bookmarks -> [profile] -> bookmark). Groups are ordered by label.
function Get-BookmarkGroups($bookmarks, $profiles) {
  $groups = @{}
  foreach ($b in @($bookmarks)) {
    $p = Resolve-BookmarkProfile $profiles $b.vpnProfile
    $key = if ($p) { $p.Name } else { "?$($b.vpnProfile)" }
    $label = if ($p) { [string]$p.Display } else { "$($b.vpnProfile) (미등록)" }
    if (-not $groups.ContainsKey($key)) { $groups[$key] = [pscustomobject]@{ Key = $key; Label = $label; Profile = $p; Items = (New-Object System.Collections.ArrayList) } }
    [void]$groups[$key].Items.Add($b)
  }
  return @($groups.Values | Sort-Object Label)
}

# Builds a normalised, completed bookmark record from the editor's field values (see Merge-BookmarkOptions).
function New-BookmarkFromFields($Base, [hashtable]$Fields, $Profiles, $Existing) {
  $opt = @{}
  foreach ($k in 'name', 'host', 'protocol', 'port', 'user', 'path', 'sshKey', 'description', 'tags', 'connectTimeout', 'vpn') {
    if ($Fields.ContainsKey($k)) { $opt[$k] = [string]$Fields[$k] }
  }
  $sw = @{}
  if ($Fields.ContainsKey('autoConnect')) { if ($Fields['autoConnect']) { $sw['autoConnect'] = $true } else { $sw['noAutoConnect'] = $true } }
  $rec = Merge-BookmarkOptions $Base $opt $sw $Profiles
  $ids = @(@($Existing) | Where-Object { -not $Base -or $_.id -ine $Base.id } | ForEach-Object { $_.id })
  return (Complete-BookmarkRecord $rec $ids)
}

function Get-UiScale {
  if ($env:OCSG_TRAY_SCALE) { try { return [Math]::Max(0.75, [double]$env:OCSG_TRAY_SCALE) } catch { } }
  $g = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
  try { return [Math]::Max(1.0, $g.DpiX / 96.0) } finally { $g.Dispose() }
}

function Set-DoubleBuffered($ctrl) {
  $prop = [System.Windows.Forms.Control].GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'Instance,NonPublic')
  if ($prop) { $prop.SetValue($ctrl, $true, $null) }
}

# Column headers: the native header ignores the dark list-view theme (stays white), so it is drawn here in the palette colours.
# Rows / sub-items keep their default drawing (colours, bold font and state icons come from the items themselves).
function Set-LastColumnFill($v) {
  if ($script:fittingCols -or $v.Columns.Count -lt 1 -or $v.ClientSize.Width -le 0) { return }
  $script:fittingCols = $true
  try {
    $used = 0
    for ($i = 0; $i -lt $v.Columns.Count - 1; $i++) { $used += $v.Columns[$i].Width }
    $w = [Math]::Max((S 60), $v.ClientSize.Width - $used)
    $last = $v.Columns[$v.Columns.Count - 1]
    if ($last.Width -ne $w) { $last.Width = $w }
  } finally { $script:fittingCols = $false }
}

function Initialize-ListViewHeader($v) {
  $v.OwnerDraw = $true
  $v.Add_DrawColumnHeader({
      param($s, $e)
      $p = $script:pal
      $g = $e.Graphics
      $bg = New-Object System.Drawing.SolidBrush($p.Panel); $g.FillRectangle($bg, $e.Bounds); $bg.Dispose()
      $pen = New-Object System.Drawing.Pen($p.Border)
      $g.DrawLine($pen, $e.Bounds.Left, $e.Bounds.Bottom - 1, $e.Bounds.Right, $e.Bounds.Bottom - 1)
      $g.DrawLine($pen, $e.Bounds.Right - 1, $e.Bounds.Top + 3, $e.Bounds.Right - 1, $e.Bounds.Bottom - 4)
      $pen.Dispose()
      $r = New-Object System.Drawing.Rectangle(($e.Bounds.Left + (S 6)), $e.Bounds.Top, [Math]::Max(1, $e.Bounds.Width - (S 10)), $e.Bounds.Height)
      $flags = [System.Windows.Forms.TextFormatFlags]::Left -bor [System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::EndEllipsis -bor [System.Windows.Forms.TextFormatFlags]::NoPrefix -bor [System.Windows.Forms.TextFormatFlags]::SingleLine
      [System.Windows.Forms.TextRenderer]::DrawText($g, $e.Header.Text, $e.Font, $r, $p.Fore, $flags)
    })
  $v.Add_DrawItem({ param($s, $e) })    # cells are drawn in DrawSubItem
  $v.Add_DrawSubItem({
      param($s, $e)
      $p = $script:pal
      $g = $e.Graphics
      $sel = $e.Item.Selected
      $bgc = if ($sel) { $p.Select } else { $s.BackColor }
      $bg = New-Object System.Drawing.SolidBrush($bgc); $g.FillRectangle($bg, $e.Bounds); $bg.Dispose()
      $x = $e.Bounds.Left + (S 6)
      if ($e.ColumnIndex -eq 0 -and $s.SmallImageList -and $e.Item.ImageKey -and $s.SmallImageList.Images.ContainsKey($e.Item.ImageKey)) {
        $img = $s.SmallImageList.Images[$e.Item.ImageKey]
        $g.DrawImage($img, $e.Bounds.Left + (S 4), $e.Bounds.Top + [int](($e.Bounds.Height - $img.Height) / 2), $img.Width, $img.Height)
        $x = $e.Bounds.Left + (S 4) + $img.Width + (S 6)
      }
      $fc = if ($sel) { $p.Fore } else { $e.SubItem.ForeColor }
      $r = New-Object System.Drawing.Rectangle($x, $e.Bounds.Top, [Math]::Max(1, $e.Bounds.Right - $x - (S 4)), $e.Bounds.Height)
      $flags = [System.Windows.Forms.TextFormatFlags]::Left -bor [System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::EndEllipsis -bor [System.Windows.Forms.TextFormatFlags]::NoPrefix -bor [System.Windows.Forms.TextFormatFlags]::SingleLine
      [System.Windows.Forms.TextRenderer]::DrawText($g, $e.SubItem.Text, $e.SubItem.Font, $r, $fc, $flags)
    })
  $v.Add_Resize({ param($s, $e) Set-LastColumnFill $s })
  $v.Add_ColumnWidthChanged({ param($s, $e) Set-LastColumnFill $s })
}

# ============================================================================
#  UI
# ============================================================================
$script:uiScale = Get-UiScale
function S([double]$n) { return [int][Math]::Round($n * $script:uiScale) }   # design pixels (96 DPI) -> device pixels
$script:isLight = Test-LightTheme
$script:pal = Get-ThemePalette $script:isLight
$script:lastFailed = $false
try { [void][OcsgTray.Native]::SetPreferredAppMode($(if ($script:isLight) { 3 } else { 2 })); [OcsgTray.Native]::FlushMenuThemes() } catch { }   # see Set-AppThemeMode

# Under the real system DPI the font scales by itself; OCSG_TRAY_SCALE only simulates it in tests.
$baseFontSize = if ($env:OCSG_TRAY_SCALE) { 9.0 * $script:uiScale } else { 9.0 }
$font     = New-Object System.Drawing.Font('Malgun Gothic', $baseFontSize)
$fontBold = New-Object System.Drawing.Font($font, [System.Drawing.FontStyle]::Bold)
$monoFont = New-Object System.Drawing.Font('Consolas', $baseFontSize)

# ---- Icons: multi-resolution .ico per state (src\icons), GDI+ drawing only as a fallback ----
$script:iconDir = Join-Path $PSScriptRoot 'icons'
if (-not (Test-Path $script:iconDir)) { $script:iconDir = Join-Path $binDir 'icons' }
$script:iconCache = @{}

function New-LegacyStateIcon([string]$state, [int]$px) {
  $colors = @{ Connected = '46,160,67'; Connecting = '210,153,34'; Disconnected = '130,130,130'; Error = '200,30,30' }
  $rgb = $colors[$state] -split ','
  $color = [System.Drawing.Color]::FromArgb([int]$rgb[0], [int]$rgb[1], [int]$rgb[2])
  $bmp = New-Object System.Drawing.Bitmap($px, $px)
  $g = [System.Drawing.Graphics]::FromImage($bmp); $g.SmoothingMode = 'AntiAlias'
  $g.FillEllipse((New-Object System.Drawing.SolidBrush($color)), 1, 1, $px - 2, $px - 2)
  $g.Dispose()
  $h = $bmp.GetHicon(); $ico = [System.Drawing.Icon]::FromHandle($h).Clone()
  [void][OcsgTray.Native]::DestroyIcon($h); $bmp.Dispose()
  return $ico
}

function Get-StateIcon([string]$state, [int]$px) {
  $key = "$state|$px"
  if ($script:iconCache.ContainsKey($key)) { return $script:iconCache[$key] }
  $file = Join-Path $script:iconDir ("ocsg-{0}.ico" -f $state.ToLower())
  $ico = $null
  if (Test-Path $file) {
    try { $ico = New-Object System.Drawing.Icon($file, (New-Object System.Drawing.Size($px, $px))) } catch { $ico = $null }
  }
  if (-not $ico) { $ico = New-LegacyStateIcon $state $px }
  $script:iconCache[$key] = $ico
  return $ico
}

# Title bar (small) and taskbar / Alt-Tab (big) icons are set separately so neither is a rescaled copy.
function Set-WindowIcons([string]$state) {
  $small = Get-StateIcon $state ([System.Windows.Forms.SystemInformation]::SmallIconSize.Width)
  $big   = Get-StateIcon $state ([System.Windows.Forms.SystemInformation]::IconSize.Width)
  $form.Icon = $small
  if ($form.IsHandleCreated) {
    [void][OcsgTray.Native]::SendMessage($form.Handle, 0x80, [IntPtr]0, $small.Handle)   # WM_SETICON, ICON_SMALL
    [void][OcsgTray.Native]::SendMessage($form.Handle, 0x80, [IntPtr]1, $big.Handle)     # WM_SETICON, ICON_BIG
  }
  $tray.Icon = $small
}

function New-BadgeImageList {
  $px = S 14
  $il = New-Object System.Windows.Forms.ImageList
  $il.ColorDepth = 'Depth32Bit'; $il.ImageSize = New-Object System.Drawing.Size($px, $px)
  foreach ($st in 'Connected', 'Connecting', 'Disconnected', 'Error') {
    $bmp = New-Object System.Drawing.Bitmap($px, $px, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp); $g.SmoothingMode = 'AntiAlias'
    $m = [Math]::Max(2, [int]($px * 0.2))
    $g.FillEllipse((New-Object System.Drawing.SolidBrush((Get-StateColor $st $script:pal))), $m, $m, $px - 2 * $m, $px - 2 * $m)
    $g.Dispose(); $il.Images.Add($st, $bmp)
  }
  return $il
}

$form = New-Object System.Windows.Forms.Form
$form.Text = 'OpenConnectSg'
$form.Font = $font
$form.StartPosition = 'CenterScreen'
$form.AutoScaleMode = 'None'                  # sizes below are scaled explicitly with S()
$form.Size = New-Object System.Drawing.Size((S 780), (S 640))
$form.MinimumSize = New-Object System.Drawing.Size((S 600), (S 500))
$form.KeyPreview = $true
Set-DoubleBuffered $form

# Status bar: left = live status, right = auto-start checkbox and DPI information
$statusStrip = New-Object System.Windows.Forms.StatusStrip
$statusStrip.SizingGrip = $true
$lblStatus = New-Object System.Windows.Forms.ToolStripStatusLabel
$lblStatus.Spring = $true; $lblStatus.TextAlign = 'MiddleLeft'
$chkAuto = New-Object System.Windows.Forms.CheckBox
$chkAuto.Text = 'Windows 로그인 시 트레이 자동 실행'; $chkAuto.AutoSize = $true
$hostAuto = New-Object System.Windows.Forms.ToolStripControlHost($chkAuto)
$lblDpi = New-Object System.Windows.Forms.ToolStripStatusLabel
$lblDpi.Text = ("DPI {0} ({1}%)" -f [int](96 * $script:uiScale), [int](100 * $script:uiScale))
[void]$statusStrip.Items.AddRange(@($lblStatus, $hostAuto, $lblDpi))

$layout = New-Object System.Windows.Forms.TableLayoutPanel
$layout.Dock = 'Fill'; $layout.Padding = New-Object System.Windows.Forms.Padding((S 10), (S 10), (S 10), (S 6))
$layout.ColumnCount = 1; $layout.RowCount = 2
[void]$layout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent', 100)))
[void]$layout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
Set-DoubleBuffered $layout
# Fill control first, edge-docked status bar last (WinForms docks the later-added control first)
$form.Controls.Add($layout)
$form.Controls.Add($statusStrip)

# Resizable split: profile list + buttons (top) / network report (bottom)
$split = New-Object System.Windows.Forms.SplitContainer
$split.Dock = 'Fill'; $split.Orientation = 'Horizontal'; $split.SplitterWidth = (S 6)
Set-DoubleBuffered $split
$layout.Controls.Add($split, 0, 0)

$top = New-Object System.Windows.Forms.TableLayoutPanel
$top.Dock = 'Fill'; $top.ColumnCount = 1; $top.RowCount = 3
[void]$top.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
[void]$top.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent', 100)))
[void]$top.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
Set-DoubleBuffered $top
$split.Panel1.Controls.Add($top)

# View toggle: VPN profiles | host bookmarks (two lists share the same area)
$viewBar = New-Object System.Windows.Forms.FlowLayoutPanel
$viewBar.Dock = 'Fill'; $viewBar.AutoSize = $true; $viewBar.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, (S 6))
function New-ViewToggle([string]$text) {
  $r = New-Object System.Windows.Forms.RadioButton
  $r.Appearance = 'Button'; $r.Text = $text; $r.AutoSize = $true; $r.TextAlign = 'MiddleCenter'
  $r.Padding = New-Object System.Windows.Forms.Padding((S 8), (S 2), (S 8), (S 2)); $r.Margin = New-Object System.Windows.Forms.Padding(0, 0, (S 4), 0)
  $viewBar.Controls.Add($r); return $r
}
$rbProfiles = New-ViewToggle 'VPN 프로필'
$rbBookmarks = New-ViewToggle '호스트 북마크'
$rbProfiles.Checked = $true
if (-not $script:bmAvailable) { $viewBar.Visible = $false }
$top.Controls.Add($viewBar, 0, 0)
$listHost = New-Object System.Windows.Forms.Panel
$listHost.Dock = 'Fill'; $listHost.Margin = New-Object System.Windows.Forms.Padding(0)
Set-DoubleBuffered $listHost
$top.Controls.Add($listHost, 0, 1)

$lv = New-Object System.Windows.Forms.ListView
$lv.Dock = 'Fill'; $lv.View = 'Details'; $lv.FullRowSelect = $true; $lv.MultiSelect = $false; $lv.HideSelection = $false
$lv.SmallImageList = New-BadgeImageList
[void]$lv.Columns.Add('상태', (S 100))
[void]$lv.Columns.Add('프로필', (S 210))
[void]$lv.Columns.Add('서버', (S 210))
[void]$lv.Columns.Add('종류', (S 80))
[void]$lv.Columns.Add('부팅 시 자동', (S 100))
Set-DoubleBuffered $lv; Initialize-ListViewHeader $lv
$listHost.Controls.Add($lv)

$lvBm = New-Object System.Windows.Forms.ListView
$lvBm.Dock = 'Fill'; $lvBm.View = 'Details'; $lvBm.FullRowSelect = $true; $lvBm.MultiSelect = $false; $lvBm.HideSelection = $false
$lvBm.ShowItemToolTips = $true; $lvBm.Visible = $false
[void]$lvBm.Columns.Add('상태', (S 130))
[void]$lvBm.Columns.Add('이름', (S 170))
[void]$lvBm.Columns.Add('대상', (S 190))
[void]$lvBm.Columns.Add('종류', (S 60))
[void]$lvBm.Columns.Add('VPN 프로필', (S 150))
Set-DoubleBuffered $lvBm; Initialize-ListViewHeader $lvBm
$listHost.Controls.Add($lvBm)

$btnBar = New-Object System.Windows.Forms.FlowLayoutPanel
$btnBar.Dock = 'Fill'; $btnBar.AutoSize = $true; $btnBar.Margin = New-Object System.Windows.Forms.Padding(0, (S 6), 0, 0)
function New-Btn($text) {
  $b = New-Object System.Windows.Forms.Button
  $b.Text = $text; $b.AutoSize = $true; $b.Padding = New-Object System.Windows.Forms.Padding((S 8), (S 2), (S 8), (S 2))
  # Dark theme: the system draws disabled flat-button text in a grey that is nearly the button colour; redraw it in the palette's muted colour.
  $b.Add_Paint({
      param($s, $e)
      if ($s.Enabled -or $script:pal.Light) { return }
      $r = $s.ClientRectangle; $r.Inflate(-1, -1)
      $br = New-Object System.Drawing.SolidBrush($s.BackColor); $e.Graphics.FillRectangle($br, $r); $br.Dispose()
      [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, $s.Text, $s.Font, $s.ClientRectangle, $script:pal.Muted,
        ([System.Windows.Forms.TextFormatFlags]::HorizontalCenter -bor [System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::SingleLine -bor [System.Windows.Forms.TextFormatFlags]::NoPadding))
    })
  $btnBar.Controls.Add($b); return $b
}
$btnConnect    = New-Btn '연결'
$btnDisconnect = New-Btn '연결 해제'
$btnAdd        = New-Btn '새 프로필…'
$btnLog        = New-Btn '이벤트 뷰어'
$btnRefresh    = New-Btn '새로고침'
$btnBmOpen     = New-Btn 'Quick Connect'
$btnBmManage   = New-Btn '북마크 관리…'
$btnBmOpen.Visible = $false; $btnBmManage.Visible = $false
$top.Controls.Add($btnBar, 0, 2)

$tips = New-Object System.Windows.Forms.ToolTip
$tips.SetToolTip($btnConnect, '선택한 프로필 연결 (Enter)')
$tips.SetToolTip($btnDisconnect, '선택한 프로필 연결 해제 (Delete)')
$tips.SetToolTip($btnAdd, '새 프로필 마법사 (Ctrl+N)')
$tips.SetToolTip($btnRefresh, '즉시 새로고침 (F5)')
$tips.SetToolTip($btnBmOpen, '선택한 북마크 열기: 필요하면 VPN을 연결한 뒤 SSH / 웹 / 원격 데스크톱 실행 (Enter, 더블클릭)')
$tips.SetToolTip($btnBmManage, '북마크 추가 / 수정 / 삭제 (Ctrl+B)')

# Network report: a read-only multiline TextBox (its scroll bars follow the dark theme; a RichTextBox keeps white ones)
$grp = New-Object System.Windows.Forms.GroupBox
$grp.Text = '이 연결이 사용하는 네트워크'; $grp.Dock = 'Fill'
$grp.Padding = New-Object System.Windows.Forms.Padding((S 6), (S 4), (S 6), (S 6))
$txt = New-Object System.Windows.Forms.TextBox
$txt.Multiline = $true; $txt.ReadOnly = $true; $txt.Dock = 'Fill'; $txt.Font = $monoFont; $txt.WordWrap = $true
$txt.ScrollBars = 'Vertical';   # no horizontal bar: its corner box cannot be themed dark
$txt.BorderStyle = 'FixedSingle'
$grp.Controls.Add($txt)
$split.Panel2.Controls.Add($grp)

# Route lookup: input row + wrapping read-only result (a long result can no longer push other controls away)
$lookPanel = New-Object System.Windows.Forms.TableLayoutPanel
$lookPanel.Dock = 'Fill'; $lookPanel.AutoSize = $true; $lookPanel.ColumnCount = 1; $lookPanel.RowCount = 2
$lookPanel.Margin = New-Object System.Windows.Forms.Padding(0, (S 6), 0, 0)
[void]$lookPanel.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
[void]$lookPanel.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Absolute', ([int]($font.Height * 2.6)))))
$lookBar = New-Object System.Windows.Forms.FlowLayoutPanel
$lookBar.Dock = 'Fill'; $lookBar.AutoSize = $true; $lookBar.WrapContents = $true; $lookBar.Margin = New-Object System.Windows.Forms.Padding(0)
$lblLook = New-Object System.Windows.Forms.Label
$lblLook.Text = '주소 경로 확인:'; $lblLook.AutoSize = $true; $lblLook.Margin = New-Object System.Windows.Forms.Padding(0, (S 7), (S 4), 0)
$tbLook = New-Object System.Windows.Forms.TextBox
$tbLook.Width = (S 220)
$btnLook = New-Object System.Windows.Forms.Button
$btnLook.Text = '확인'; $btnLook.AutoSize = $true
$lookBar.Controls.AddRange(@($lblLook, $tbLook, $btnLook))
$txtLookRes = New-Object System.Windows.Forms.TextBox
$txtLookRes.Multiline = $true; $txtLookRes.ReadOnly = $true; $txtLookRes.WordWrap = $true; $txtLookRes.ScrollBars = 'None'
$txtLookRes.BorderStyle = 'None'; $txtLookRes.Dock = 'Fill'; $txtLookRes.TabStop = $false
$lookPanel.Controls.Add($lookBar, 0, 0)
$lookPanel.Controls.Add($txtLookRes, 0, 1)
$layout.Controls.Add($lookPanel, 0, 1)

# Tray icon + menu
$tray = New-Object System.Windows.Forms.NotifyIcon
$tray.Icon = Get-StateIcon 'Disconnected' ([System.Windows.Forms.SystemInformation]::SmallIconSize.Width)
$tray.Text = 'OpenConnectSg'
$tray.Visible = $true
$menu = New-Object System.Windows.Forms.ContextMenuStrip
$menu.Font = $font
$tray.ContextMenuStrip = $menu
$menu.Add_Closed({ if ($script:menuDirty) { $script:menuDirty = $false; try { Rebuild-Menu } catch { } } })

# ============================================================================
#  State + actions
# ============================================================================
$script:profiles = @()
$script:stateSig = ''
$script:job = $null          # running CLI process
$script:jobLabel = ''
$script:jobOut = Join-Path $env:TEMP 'openconnectsg-tray.out'
$script:hintShown = $false
$script:quitting = $false
$script:rebuilding = $false
$script:refreshAt = @()       # pending report refreshes (routes arrive a few seconds after the tunnel comes up)
$script:lastReport = [DateTime]::MinValue
$script:bookmarks = @()       # host bookmarks (bookmarks.json), reloaded when the file changes
$script:bmFileSig = ''
$script:bmError = ''
$script:viewMode = 'profiles'
$script:hc = @{}              # running TCP reachability checks (bookmark id -> client)
$script:hcState = @{}         # last results (bookmark id -> @{ Up; At })
$script:hcNextAt = [DateTime]::MinValue
$script:dlgHook = $null       # test hook, see Register-DialogHook
$script:dlgTimer = $null
$script:mg = $null            # bookmark manager dialog state
$script:ed = $null            # bookmark editor dialog state

function Get-Selected {
  if ($lv.SelectedItems.Count -eq 0) { return $null }
  $n = $lv.SelectedItems[0].Tag
  return $script:profiles | Where-Object { $_.Name -eq $n } | Select-Object -First 1
}

function Exit-Tray {
  $script:quitting = $true
  $tray.Visible = $false
  $tray.Dispose()
  [System.Windows.Forms.Application]::Exit()
}

function Show-Main {
  $form.Show(); $form.WindowState = 'Normal'; $form.Activate(); $form.BringToFront()
}

# ---- Theme (light / dark follows the Windows personalisation setting) ----
# Process-wide dark mode opt-in (uxtheme ordinals 135/136, Windows 10 1903+): without it the "DarkMode_*" window themes of
# scroll bars, combo boxes and menus are ignored. 2 = force dark, 3 = force light. Missing on older Windows -> ignored.
function Set-AppThemeMode([bool]$light) {
  try { [void][OcsgTray.Native]::SetPreferredAppMode($(if ($light) { 3 } else { 2 })); [OcsgTray.Native]::FlushMenuThemes() } catch { }
}

function Set-NativeTheme($ctrl, [string]$name) {
  if (-not $ctrl.IsHandleCreated) { return }
  try { [void][OcsgTray.Native]::AllowDarkModeForWindow($ctrl.Handle, ($name -like 'DarkMode*')) } catch { }
  # Edit controls only get the modern dark scroll bars with the "ScrollBar" class; list views take the plain theme name
  $cls = if ($ctrl -is [System.Windows.Forms.TextBoxBase] -and $name -like 'DarkMode*') { 'ScrollBar' } else { $null }
  [void][OcsgTray.Native]::SetWindowTheme($ctrl.Handle, $name, $cls)
  [void][OcsgTray.Native]::SendMessage($ctrl.Handle, 0x031A, [IntPtr]::Zero, [IntPtr]::Zero)   # WM_THEMECHANGED: scroll bars pick up the new theme
  if ($ctrl -is [System.Windows.Forms.ListView]) {   # the column header is a separate window
    $hdr = [OcsgTray.Native]::SendMessage($ctrl.Handle, 0x101F, [IntPtr]::Zero, [IntPtr]::Zero)   # LVM_GETHEADER
    if ($hdr -ne [IntPtr]::Zero) { [void][OcsgTray.Native]::SetWindowTheme($hdr, $(if ($name -eq 'Explorer') { 'Explorer' } else { 'DarkMode_ItemsView' }), $null) }
  }
}

function Apply-Theme {
  $p = $script:pal
  Set-AppThemeMode $p.Light
  $form.BackColor = $p.Back; $form.ForeColor = $p.Fore
  foreach ($c in @($layout, $top, $btnBar, $viewBar, $listHost, $lookPanel, $lookBar, $split, $split.Panel1, $split.Panel2, $grp)) { $c.BackColor = $p.Back; $c.ForeColor = $p.Fore }
  foreach ($c in @($lv, $lvBm, $txt, $tbLook)) { $c.BackColor = $p.Input; $c.ForeColor = $p.Fore }
  $txtLookRes.BackColor = $p.Back; $txtLookRes.ForeColor = $p.Fore
  $lblLook.ForeColor = $p.Fore
  foreach ($b in @($btnConnect, $btnDisconnect, $btnAdd, $btnLog, $btnRefresh, $btnLook, $btnBmOpen, $btnBmManage)) {
    if ($p.Light) { $b.FlatStyle = 'Standard'; $b.UseVisualStyleBackColor = $true; $b.ForeColor = $p.Fore }
    else { $b.FlatStyle = 'Flat'; $b.FlatAppearance.BorderColor = $p.Border; $b.BackColor = $p.Button; $b.ForeColor = $p.Fore }
  }
  foreach ($r in @($rbProfiles, $rbBookmarks)) {
    $r.ForeColor = $p.Fore
    if ($p.Light) { $r.FlatStyle = 'Standard'; $r.UseVisualStyleBackColor = $true }
    else { $r.FlatStyle = 'Flat'; $r.FlatAppearance.BorderColor = $p.Border; $r.FlatAppearance.CheckedBackColor = $p.Border; $r.BackColor = $p.Button }
  }
  $statusStrip.BackColor = $p.Panel; $statusStrip.ForeColor = $p.Fore
  $chkAuto.BackColor = $p.Panel; Set-InputTheme $chkAuto
  $lblStatus.ForeColor = $p.Muted; $lblDpi.ForeColor = $p.Muted
  $menu.BackColor = $p.Panel; $menu.ForeColor = $p.Fore
  Update-MenuStyle
  $oldIl = $lv.SmallImageList
  $il = New-BadgeImageList
  $lv.SmallImageList = $il; $lvBm.SmallImageList = $il
  if ($oldIl) { $oldIl.Dispose() }
  $script:stateSig = ''     # force the list to repaint with the new palette on the next refresh
  foreach ($c in @($lv, $lvBm)) { $c.Invalidate() }
  if ($form.IsHandleCreated) {
    $dark = if ($p.Light) { 0 } else { 1 }
    [void][OcsgTray.Native]::DwmSetWindowAttribute($form.Handle, 20, [ref]$dark, 4)   # DWMWA_USE_IMMERSIVE_DARK_MODE
    $nt = if ($p.Light) { 'Explorer' } else { 'DarkMode_Explorer' }
    foreach ($c in @($lv, $lvBm, $txt, $tbLook, $txtLookRes)) { Set-NativeTheme $c $nt }
  }
  if (-not $script:themeHooked) {   # a native control whose handle is recreated later (property changes) loses its theme
    $script:themeHooked = $true
    foreach ($c in @($lv, $lvBm, $txt, $tbLook, $txtLookRes)) {
      $c.Add_HandleCreated({ param($s, $e) Set-NativeTheme $s $(if ($script:pal.Light) { 'Explorer' } else { 'DarkMode_Explorer' }) })
    }
  }
}

# ---- Flicker-free updates ----
# Update the existing rows in place; never Clear() the list (keeps selection, focus and scroll position).
function Sync-ProfileList($list) {
  $lv.BeginUpdate()
  try {
    $names = @($list | ForEach-Object { $_.Name })
    foreach ($it in @($lv.Items | ForEach-Object { $_ })) { if ($names -notcontains [string]$it.Tag) { $lv.Items.Remove($it) } }
    $map = @{}
    foreach ($it in $lv.Items) { $map[[string]$it.Tag] = $it }
    $idx = 0
    foreach ($p in $list) {
      $vals = Get-ListRowValues $p
      $it = $map[$p.Name]
      if (-not $it) {
        $it = New-Object System.Windows.Forms.ListViewItem($vals[0])
        for ($i = 1; $i -lt $vals.Count; $i++) { [void]$it.SubItems.Add($vals[$i]) }
        $it.Tag = $p.Name
        [void]$lv.Items.Insert([Math]::Min($idx, $lv.Items.Count), $it)
      } else {
        for ($i = 0; $i -lt $vals.Count; $i++) { if ($it.SubItems[$i].Text -ne $vals[$i]) { $it.SubItems[$i].Text = $vals[$i] } }
      }
      $col = Get-StateColor $p.State $script:pal
      if ($it.ForeColor.ToArgb() -ne $col.ToArgb()) { $it.ForeColor = $col }
      $wantBold = ($p.State -eq 'Connected')
      if ($it.Font.Bold -ne $wantBold) { $it.Font = if ($wantBold) { $fontBold } else { $font } }
      if ($it.ImageKey -ne $p.State) { $it.ImageKey = $p.State }
      $idx++
    }
    if ($lv.SelectedItems.Count -eq 0 -and $lv.Items.Count -gt 0) {
      $first = $list | Where-Object { $_.State -ne 'Disconnected' } | Select-Object -First 1
      if (-not $first) { $first = $list | Where-Object { $_.IsDefault } | Select-Object -First 1 }
      $at = if ($first) { [array]::IndexOf(@($list.Name), $first.Name) } else { 0 }
      $lv.Items[[Math]::Max(0, $at)].Selected = $true
    }
  } finally { $lv.EndUpdate() }
}

# Replace the report text without moving what the user is looking at (first visible line + horizontal offset).
function Set-ReportText([string]$new, [bool]$keepScroll = $true) {
  $norm = $new -replace "`r`n", "`n"
  $cur = $txt.Text -replace "`r`n", "`n"
  if ($norm -eq $cur) { return }
  $h = $txt.Handle
  # A different profile (or the first real report) starts at the top; a refresh of the same report keeps the user's position.
  $line = if ($keepScroll) { [int][OcsgTray.Native]::SendMessage($h, 0xCE, [IntPtr]::Zero, [IntPtr]::Zero) } else { 0 }   # EM_GETFIRSTVISIBLELINE
  $hpx = if ($keepScroll) { [OcsgTray.Native]::GetScrollPos($h, 0) } else { 0 }              # SB_HORZ (pixels)
  $selStart = if ($keepScroll) { $txt.SelectionStart } else { 0 }; $selLen = if ($keepScroll) { $txt.SelectionLength } else { 0 }
  try {   # no WM_SETREDRAW toggling: scrolling while redraw is off left the control half painted (#33)
    $txt.Text = $new
    $txt.SelectionStart = [Math]::Min($selStart, $txt.TextLength)
    $txt.SelectionLength = [Math]::Min($selLen, $txt.TextLength - $txt.SelectionStart)
    $cw = [Math]::Max(1, [System.Windows.Forms.TextRenderer]::MeasureText('MMMMMMMMMM', $txt.Font, (New-Object System.Drawing.Size(2000, 200)), [System.Windows.Forms.TextFormatFlags]::NoPadding).Width / 10.0)
    $dLine = $line - [int][OcsgTray.Native]::SendMessage($h, 0xCE, [IntPtr]::Zero, [IntPtr]::Zero)
    $dCol = [int][Math]::Round(($hpx - [OcsgTray.Native]::GetScrollPos($h, 0)) / $cw)
    if ($dLine -ne 0 -or $dCol -ne 0) { [void][OcsgTray.Native]::SendMessage($h, 0xB6, [IntPtr]$dCol, [IntPtr]$dLine) }   # EM_LINESCROLL
  } finally {
    # Repaint everything including the frame / scroll bar, synchronously (RDW_INVALIDATE | RDW_ERASE | RDW_FRAME | RDW_ALLCHILDREN | RDW_UPDATENOW)
    [void][OcsgTray.Native]::RedrawWindow($h, [IntPtr]::Zero, [IntPtr]::Zero, 0x0001 -bor 0x0004 -bor 0x0400 -bor 0x0080 -bor 0x0100)
  }
}

function Update-Buttons {
  $p = Get-Selected
  $busy = [bool]$script:job
  $st = if ($p) { Get-ConnState $p } else { 'Disconnected' }
  $btnConnect.Enabled    = $isAdmin -and -not $busy -and $p -and $st -eq 'Disconnected'
  $btnDisconnect.Enabled = $isAdmin -and -not $busy -and $p -and $st -ne 'Disconnected'
  $btnAdd.Enabled        = $isAdmin -and -not $busy
  $btnLog.Enabled        = $true
  $chkAuto.Enabled       = $isAdmin
  $btnBmOpen.Enabled     = [bool](Get-SelectedBookmark) -and -not $busy
  $btnBmManage.Enabled   = $script:bmAvailable
}

# The report queries routing/adapters (seconds on a cold start), so it runs in a
# background runspace; Complete-Report (500 ms timer) puts the result on screen.
$script:reportFns = @('Get-TunnelAdapter', 'Get-ConnState', 'Get-StateText', 'Resolve-IPv4', 'Get-PathTo', 'Format-Path',
  'Get-TunnelRoutes', 'ConvertTo-Net', 'Test-NetContains', 'Get-RangeHint', 'Format-RouteTree', 'Get-NetworkReport')
$iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault2()
foreach ($fn in $script:reportFns) {
  $iss.Commands.Add((New-Object System.Management.Automation.Runspaces.SessionStateFunctionEntry($fn, (Get-Command $fn -CommandType Function).Definition)))
}
$script:reportRs = [runspacefactory]::CreateRunspace($iss)
$script:reportRs.Open()
$script:reportPending = $false
# Warm up the networking modules (cold load takes seconds) while the window is being built.
$script:reportPs = [powershell]::Create()
$script:reportPs.Runspace = $script:reportRs
[void]$script:reportPs.AddScript('Import-Module NetTCPIP, NetAdapter, NetConnection, DnsClient -ErrorAction SilentlyContinue; $null = Find-NetRoute -RemoteIPAddress 127.0.0.1 -ErrorAction SilentlyContinue')
$script:reportFor = '<warmup>'
$script:reportAr = $script:reportPs.BeginInvoke()

function Update-Report {
  if ($script:reportAr) { $script:reportPending = $true; return }
  $p = Get-Selected
  $script:reportFor = if ($p) { $p.Name } else { '' }
  if (-not $txt.Text) { $txt.Text = '네트워크 정보를 확인하는 중…' }
  $ps = [powershell]::Create()
  $ps.Runspace = $script:reportRs
  [void]$ps.AddCommand('Get-NetworkReport').AddArgument($p)
  $script:reportPs = $ps
  $script:reportAr = $ps.BeginInvoke()
}

function Complete-Report {
  if (-not $script:reportAr -or -not $script:reportAr.IsCompleted) { return }
  try {
    $res = $script:reportPs.EndInvoke($script:reportAr)
    $new = ([string]($res | Select-Object -First 1)) -replace "`r?`n", "`r`n"
    if ($script:reportPs.Streams.Error.Count -gt 0 -and -not $new) { $new = "네트워크 정보 오류: $($script:reportPs.Streams.Error[0])" }
  } catch { $new = "네트워크 정보 오류: $($_.Exception.Message)" }
  $script:reportPs.Dispose(); $script:reportPs = $null; $script:reportAr = $null
  $sel = Get-Selected
  $selName = if ($sel) { $sel.Name } else { '' }
  if ($selName -eq $script:reportFor) {
    Set-ReportText $new ($script:reportShownFor -eq $script:reportFor)
    $script:reportShownFor = $script:reportFor
    $script:lastReport = Get-Date
    # Connected but routes not installed yet → look again shortly
    if ($new -match 'Split tunnel, 0개' -or $new -match '터널 어댑터가 아직') { $script:refreshAt += (Get-Date).AddSeconds(5) }
  } else { $script:reportPending = $true }
  if ($script:reportPending) { $script:reportPending = $false; Update-Report }
}

# Called every tick: catch up on routes/DNS that appear after the state change.
function Update-ReportIfDue {
  $now = Get-Date
  $due = @($script:refreshAt | Where-Object { $_ -le $now })
  $connected = [bool]($script:profiles | Where-Object { $_.State -ne 'Disconnected' })
  if ($due.Count -gt 0 -or ($connected -and ($now - $script:lastReport).TotalSeconds -ge 60)) {
    $script:refreshAt = @($script:refreshAt | Where-Object { $_ -gt $now })
    Update-Report
  }
}

function Invoke-Cli([string]$label, [string[]]$cliArgs) {
  if ($script:job) { return }
  $q = @($cliArgs | ForEach-Object { "`"$_`"" }) -join ' '
  $script:job = Start-Process powershell.exe -WindowStyle Hidden -PassThru `
    -RedirectStandardOutput $script:jobOut `
    -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$cliPs1`" $q"
  [void]$script:job.Handle   # PS 5.1: without touching Handle now, ExitCode is $null after exit
  $script:jobLabel = $label
  $lblStatus.Text = "$label 진행 중…"
  Update-Buttons
}

function Complete-Job {
  $code = $script:job.ExitCode
  $out = ''
  $out = Read-SharedText $script:jobOut
  $label = $script:jobLabel
  $script:job = $null
  if ($null -eq $code) { $code = if ($out -match 'Status: (Running|Disconnected)') { 0 } else { 1 } }
  $script:lastFailed = ($code -ne 0)
  Update-All -Force
  if ($code -eq 0) {
    $lblStatus.Text = "$label 완료 ($(Get-Date -Format 'HH:mm:ss'))"
    $tray.ShowBalloonTip(3000, 'OpenConnectSg', "$label 완료", 'Info')
  } else {
    $reason = ''
    if ($out) {
      $lines = @($out -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -notmatch '^=+$|^-+$' })
      $reason = ($lines | Select-Object -Last 8) -join "`n"
    }
    $lblStatus.Text = "$label 실패 (코드 $code)"
    $tray.ShowBalloonTip(5000, 'OpenConnectSg', "$label 실패", 'Error')
    $owner = if ($form.Visible) { $form } else { $null }
    [void][System.Windows.Forms.MessageBox]::Show($owner, "$label 실패 (코드 $code)`n`n$reason", 'OpenConnectSg', 'OK', 'Warning')
  }
}

function Do-ConnectProfile($p) {
  if (-not $p) { return }
  Invoke-Cli "'$($p.Display)' 연결" @('connect', $p.Name)
}
function Do-DisconnectProfile($p) {
  if ($p) { Invoke-Cli "'$($p.Display)' 연결 해제" @('disconnect', $p.Name) }
  else { Invoke-Cli '모든 연결 해제' @('disconnect', 'all') }
}

# ---- Tray context menu: Windows 11 look (palette renderer, roomy items, rounded popup corners) ----
function New-MenuRenderer {
  $p = $script:pal
  return New-Object OcsgTray.MenuRenderer($p.Back, $p.Hover, $p.Border, $p.Fore, $p.Muted, $p.Connected, [single]$script:uiScale)
}

function Register-MenuPopup($dd) {
  if ($dd.Tag -eq 'ocsg-popup') { return }
  $dd.Tag = 'ocsg-popup'
  $dd.Add_HandleCreated({
      param($s, $e)
      try {
        $round = 2; [void][OcsgTray.Native]::DwmSetWindowAttribute($s.Handle, 33, [ref]$round, 4)   # DWMWA_WINDOW_CORNER_PREFERENCE = round
        $dark = if ($script:pal.Light) { 0 } else { 1 }; [void][OcsgTray.Native]::DwmSetWindowAttribute($s.Handle, 20, [ref]$dark, 4)
      } catch { }
    })
}

function Set-MenuStyle($items, $renderer) {
  foreach ($it in $items) {
    if ($it -isnot [System.Windows.Forms.ToolStripMenuItem]) { continue }
    $it.Padding = New-Object System.Windows.Forms.Padding((S 4), (S 6), (S 4), (S 6))
    $it.BackColor = $script:pal.Back; $it.ForeColor = $script:pal.Fore
    if ($it.HasDropDownItems) {
      $it.DropDown.Renderer = $renderer; $it.DropDown.BackColor = $script:pal.Back; $it.DropDown.Font = $font
      $it.DropDown.MinimumSize = New-Object System.Drawing.Size((S 200), 0)
      Register-MenuPopup $it.DropDown
      Set-MenuStyle $it.DropDownItems $renderer
    }
  }
}

function Update-MenuStyle {
  $r = New-MenuRenderer
  $menu.Renderer = $r; $menu.BackColor = $script:pal.Back; $menu.MinimumSize = New-Object System.Drawing.Size((S 260), 0)
  Register-MenuPopup $menu
  Set-MenuStyle $menu.Items $r
}

function Rebuild-Menu {
  if ($menu.Visible) { $script:menuDirty = $true; return }   # never swap items under an open menu; rebuilt when it closes
  # Items.Clear() does not dispose: every discarded submenu keeps its popup window (USER object) alive -> dispose explicitly
  $old = @($menu.Items)
  $menu.Items.Clear()
  foreach ($o in $old) { try { $o.Dispose() } catch { } }
  $active = $script:profiles | Where-Object { $_.State -ne 'Disconnected' }
  $head = if ($active) { ($active | ForEach-Object { "$(Get-StateText $_.State): $($_.Display)" }) -join ', ' } else { 'VPN 연결 안 됨' }
  $hi = $menu.Items.Add($head); $hi.Enabled = $false
  [void]$menu.Items.Add('-')
  # Cascading menu: one entry per VPN profile, its actions in a submenu (checked = connected)
  foreach ($p in $script:profiles) {
    $it = New-Object System.Windows.Forms.ToolStripMenuItem("$($p.Display)  ($($p.Host))")
    $it.Tag = $p.Name
    $it.Checked = $p.State -eq 'Connected'
    $conn = New-Object System.Windows.Forms.ToolStripMenuItem('연결')
    $conn.Tag = $p.Name; $conn.Enabled = $isAdmin -and ($p.State -eq 'Disconnected') -and -not $script:job
    $conn.Add_Click({ $n = $this.Tag; $pp = $script:profiles | Where-Object { $_.Name -eq $n } | Select-Object -First 1; if ($pp) { Do-ConnectProfile $pp } })
    $disc = New-Object System.Windows.Forms.ToolStripMenuItem('연결 해제')
    $disc.Tag = $p.Name; $disc.Enabled = $isAdmin -and ($p.State -ne 'Disconnected') -and -not $script:job
    $disc.Add_Click({ $n = $this.Tag; $pp = $script:profiles | Where-Object { $_.Name -eq $n } | Select-Object -First 1; if ($pp) { Do-DisconnectProfile $pp } })
    [void]$it.DropDownItems.Add($conn); [void]$it.DropDownItems.Add($disc)
    [void]$menu.Items.Add($it)
  }
  if ($script:bmAvailable) { [void]$menu.Items.Add('-'); Add-BookmarkMenu }
  [void]$menu.Items.Add('-')
  $d = $menu.Items.Add('모두 연결 해제'); $d.Enabled = $isAdmin -and [bool]$active -and -not $script:job
  $d.Add_Click({ Do-DisconnectProfile $null })
  $ev = $menu.Items.Add('이벤트 뷰어 열기 (Event Viewer)')
  $ev.Add_Click({ Open-EventViewer })
  [void]$menu.Items.Add('-')
  $o = $menu.Items.Add('창 열기'); $o.Font = $fontBold
  $o.Add_Click({ Show-Main })
  $x = $menu.Items.Add('종료')
  $x.Add_Click({ Exit-Tray })
  Update-MenuStyle
}

# ============================================================================
#  Host bookmarks (FR-04): list, quick connect, health check, management dialogs
# ============================================================================
function Get-SelectedBookmark {
  if ($lvBm.SelectedItems.Count -eq 0) { return $null }
  $id = [string]$lvBm.SelectedItems[0].Tag
  return $script:bookmarks | Where-Object { $_.id -eq $id } | Select-Object -First 1
}

function Find-BookmarkById([string]$id) {
  return $script:bookmarks | Where-Object { $_.id -eq $id } | Select-Object -First 1
}

function Set-ViewMode([string]$mode) {
  $script:viewMode = $mode
  $isBm = ($mode -eq 'bookmarks')
  $lv.Visible = -not $isBm; $lvBm.Visible = $isBm
  foreach ($b in @($btnConnect, $btnDisconnect, $btnAdd)) { $b.Visible = -not $isBm }
  foreach ($b in @($btnBmOpen, $btnBmManage)) { $b.Visible = $isBm }
  $script:hcNextAt = [DateTime]::MinValue
  Update-Buttons
}

# Re-read bookmarks.json only when the file changed (checked on every tick, so edits made with the CLI show up).
function Update-BookmarkData {
  if (-not $script:bmAvailable) { return }
  $path = Resolve-BookmarkFile
  $sig = "$path|missing"
  if (Test-Path -LiteralPath $path) { $fi = Get-Item -LiteralPath $path; $sig = "$path|$($fi.LastWriteTimeUtc.Ticks)|$($fi.Length)" }
  if ($sig -eq $script:bmFileSig) { return }
  $script:bmFileSig = $sig
  try { $script:bookmarks = @(Get-Bookmarks); $script:bmError = '' }
  catch { $script:bookmarks = @(); $script:bmError = $_.Exception.Message }
}

# Diff update of the bookmark list (same approach as the profile list: no Clear(), selection and scroll survive).
function Sync-BookmarkList {
  $lvBm.BeginUpdate()
  try {
    $list = @($script:bookmarks)
    $ids = @($list | ForEach-Object { $_.id })
    foreach ($it in @($lvBm.Items | ForEach-Object { $_ })) { if ($ids -notcontains [string]$it.Tag) { $lvBm.Items.Remove($it) } }
    $map = @{}
    foreach ($it in $lvBm.Items) { $map[[string]$it.Tag] = $it }
    $idx = 0
    foreach ($b in $list) {
      $p = Resolve-BookmarkProfile $script:profiles $b.vpnProfile
      $health = Get-BookmarkHealth $b $p $script:hcState[$b.id]
      $vpnText = if ($p) { [string]$p.Display } else { "$($b.vpnProfile)" }
      $vals = Get-BookmarkRowValues $b $health $vpnText
      $it = $map[$b.id]
      if (-not $it) {
        $it = New-Object System.Windows.Forms.ListViewItem($vals[0])
        for ($i = 1; $i -lt $vals.Count; $i++) { [void]$it.SubItems.Add($vals[$i]) }
        $it.Tag = $b.id
        [void]$lvBm.Items.Insert([Math]::Min($idx, $lvBm.Items.Count), $it)
      } else {
        for ($i = 0; $i -lt $vals.Count; $i++) { if ($it.SubItems[$i].Text -ne $vals[$i]) { $it.SubItems[$i].Text = $vals[$i] } }
      }
      $col = Get-StateColor $health.Key $script:pal
      if ($it.ForeColor.ToArgb() -ne $col.ToArgb()) { $it.ForeColor = $col }
      if ($it.ImageKey -ne $health.Key) { $it.ImageKey = $health.Key }
      $it.ToolTipText = (Get-BookmarkLaunchPlan $b).Display
      $idx++
    }
    if ($lvBm.SelectedItems.Count -eq 0 -and $lvBm.Items.Count -gt 0) { $lvBm.Items[0].Selected = $true }
  } finally { $lvBm.EndUpdate() }
}

# ---- Reachability: non-blocking TCP connect per bookmark, only while the bookmark view is on screen ----
function Start-BookmarkHealthCheck($bm) {
  $port = if ($null -ne $bm.port) { [int]$bm.port } else { [int](Get-BookmarkDefaultPort $bm.protocol) }
  $c = New-Object System.Net.Sockets.TcpClient
  try { $script:hc[$bm.id] = @{ Client = $c; Iar = $c.BeginConnect([string]$bm.host, $port, $null, $null); Started = Get-Date } }
  catch { $c.Close(); $script:hcState[$bm.id] = @{ Up = $false; At = Get-Date } }
}

function Update-BookmarkHealth {
  if (-not $script:bmAvailable) { return }
  $changed = $false
  foreach ($id in @($script:hc.Keys)) {
    $h = $script:hc[$id]
    $done = $h.Iar.IsCompleted
    if (-not $done -and ((Get-Date) - $h.Started).TotalSeconds -le 3) { continue }
    $ok = $false
    if ($done) { try { $h.Client.EndConnect($h.Iar); $ok = $h.Client.Connected } catch { $ok = $false } }
    try { $h.Client.Close() } catch { }
    $script:hc.Remove($id)
    $script:hcState[$id] = @{ Up = $ok; At = Get-Date }
    $changed = $true
  }
  if ($script:viewMode -eq 'bookmarks' -and $form.Visible -and (Get-Date) -ge $script:hcNextAt) {
    $script:hcNextAt = (Get-Date).AddSeconds(2)
    foreach ($b in @($script:bookmarks)) {
      $p = Resolve-BookmarkProfile $script:profiles $b.vpnProfile
      if (-not $p -or $p.State -ne 'Connected') {
        if ($script:hcState.ContainsKey($b.id)) { $script:hcState.Remove($b.id); $changed = $true }
        continue
      }
      $st = $script:hcState[$b.id]
      if (-not $script:hc.ContainsKey($b.id) -and (-not $st -or ((Get-Date) - $st.At).TotalSeconds -ge 20)) { Start-BookmarkHealthCheck $b }
    }
  }
  if ($changed) { Sync-BookmarkList }
}

# ---- Quick Connect: runs the CLI launcher (`open`), which connects the VPN when needed and starts the client ----
function Open-Bookmark($bm) {
  if (-not $bm -or $script:job) { return }
  $p = Resolve-BookmarkProfile $script:profiles $bm.vpnProfile
  if (-not $p) {
    [void][System.Windows.Forms.MessageBox]::Show($(if ($form.Visible) { $form } else { $null }), "VPN 프로필 '$($bm.vpnProfile)' 이(가) 등록되어 있지 않습니다.", 'OpenConnectSg', 'OK', 'Warning')
    return
  }
  $others = @($script:profiles | Where-Object { $_.Name -ne $p.Name -and $_.State -ne 'Disconnected' })
  if ($p.State -eq 'Disconnected' -and $others.Count -gt 0) {
    $names = ($others | ForEach-Object { $_.Display }) -join ', '
    $ans = [System.Windows.Forms.MessageBox]::Show($(if ($form.Visible) { $form } else { $null }), "단일 터널 정책: '$names' 연결이 해제되고 '$($p.Display)' 에 연결됩니다. 계속할까요?", 'OpenConnectSg', 'YesNo', 'Question')
    if ($ans -ne 'Yes') { return }
  }
  Invoke-Cli "북마크 '$($bm.name)' 열기" @('open', $bm.id, '--yes')
}

function Update-AfterBookmarkChange {
  $script:bmFileSig = ''
  Update-BookmarkData
  Update-All -Force
}

# ---- Dialogs ----
# Combo boxes, spin buttons and check boxes are native controls that stay white in the dark theme unless they are told otherwise.
function Set-NativeThemeLater($ctrl, [string]$name, [string]$cls) {
  if ($ctrl.IsHandleCreated) { [void][OcsgTray.Native]::SetWindowTheme($ctrl.Handle, $name, $(if ($cls) { $cls } else { $null })); return }
  $ctrl.Tag = @{ Theme = $name; Class = $cls; Old = $ctrl.Tag }
  $ctrl.Add_HandleCreated({ param($s, $e) $t = $s.Tag; if ($t -is [hashtable] -and $t.ContainsKey('Theme')) { [void][OcsgTray.Native]::SetWindowTheme($s.Handle, $t.Theme, $(if ($t.Class) { $t.Class } else { $null })) } })
}

function Set-InputTheme($c) {
  $p = $script:pal
  if ($c -is [System.Windows.Forms.ComboBox]) {
    $c.BackColor = $p.Input; $c.ForeColor = $p.Fore
    if ($p.Light) { $c.FlatStyle = 'Standard' }
    else { $c.FlatStyle = 'Standard'; Set-NativeThemeLater $c 'DarkMode_CFD' 'ComboBox' }
  } elseif ($c -is [System.Windows.Forms.CheckBox]) {
    $c.ForeColor = $p.Fore
    if ($p.Light) { $c.FlatStyle = 'Standard' }
    else { $c.FlatStyle = 'Flat'; $c.FlatAppearance.BorderColor = $p.Muted; $c.FlatAppearance.CheckedBackColor = $p.Button }
  }
}

function Set-DialogTheme($dlg) {
  $p = $script:pal
  $dlg.BackColor = $p.Back; $dlg.ForeColor = $p.Fore
  $stack = New-Object System.Collections.Stack
  $stack.Push($dlg)
  while ($stack.Count -gt 0) {
    $c = $stack.Pop()
    foreach ($ch in $c.Controls) {
      $stack.Push($ch)
      if ($ch -is [System.Windows.Forms.Button]) {
        if ($p.Light) { $ch.FlatStyle = 'Standard'; $ch.UseVisualStyleBackColor = $true; $ch.ForeColor = $p.Fore }
        else { $ch.FlatStyle = 'Flat'; $ch.FlatAppearance.BorderColor = $p.Border; $ch.BackColor = $p.Button; $ch.ForeColor = $p.Fore }
      } elseif ($ch -is [System.Windows.Forms.ComboBox]) {
        Set-InputTheme $ch
      } elseif ($ch -is [System.Windows.Forms.CheckBox]) {
        $ch.BackColor = $p.Back; Set-InputTheme $ch
      } elseif ($ch -is [System.Windows.Forms.TextBoxBase] -or $ch -is [System.Windows.Forms.ListView]) {
        $ch.BackColor = $p.Input; $ch.ForeColor = $p.Fore
        $ch.Add_HandleCreated({ param($s, $e) Set-NativeTheme $s $(if ($script:pal.Light) { 'Explorer' } else { 'DarkMode_Explorer' }) })   # dark scroll bars
        if ($ch.IsHandleCreated) { Set-NativeTheme $ch $(if ($p.Light) { 'Explorer' } else { 'DarkMode_Explorer' }) }
      } else { $ch.BackColor = $p.Back; $ch.ForeColor = $p.Fore }
    }
  }
  $dlg.Add_HandleCreated({
      param($s, $e)
      $dark = if ($script:pal.Light) { 0 } else { 1 }
      [void][OcsgTray.Native]::DwmSetWindowAttribute($s.Handle, 20, [ref]$dark, 4)
    })
}

# Test hook: a script block in $script:dlgHook runs once ~0.7 s after the next dialog is shown (screenshots in tests/tools).
function Register-DialogHook($dlg) {
  $dlg.Add_Shown({
      param($s, $e)
      if (-not $script:dlgHook) { return }
      $t = New-Object System.Windows.Forms.Timer
      $t.Interval = 700
      $t.Tag = $s
      $script:dlgTimer = $t
      $t.Add_Tick({
          param($ts, $te)
          $ts.Stop()
          $h = $script:dlgHook; $script:dlgHook = $null
          try { & $h $ts.Tag } catch { [System.IO.File]::AppendAllText($script:errLog, "dialog hook: $($_ | Out-String)`r`n") }
          $ts.Dispose()
        })
      $t.Start()
    })
}

function New-DialogLabel([string]$text) {
  $l = New-Object System.Windows.Forms.Label
  $l.Text = $text; $l.AutoSize = $true; $l.Anchor = 'Left'
  $l.Margin = New-Object System.Windows.Forms.Padding(0, (S 6), (S 10), (S 6))
  return $l
}

function New-DialogText([int]$width = 300) {
  $t = New-Object System.Windows.Forms.TextBox
  $t.Width = (S $width); $t.Margin = New-Object System.Windows.Forms.Padding(0, (S 3), 0, (S 3))
  return $t
}

# Add / edit one bookmark. Returns $true when the file was written.
function Show-BookmarkEditor($Base, $All) {
  $profs = @($script:profiles)
  $dlg = New-Object System.Windows.Forms.Form
  $dlg.Text = $(if ($Base) { '북마크 수정' } else { '북마크 추가' })
  $dlg.Font = $font; $dlg.AutoScaleMode = 'None'; $dlg.FormBorderStyle = 'FixedDialog'
  $dlg.MaximizeBox = $false; $dlg.MinimizeBox = $false; $dlg.ShowInTaskbar = $false
  $dlg.AutoSize = $true; $dlg.AutoSizeMode = 'GrowAndShrink'
  $dlg.StartPosition = $(if ($form.Visible) { 'CenterParent' } else { 'CenterScreen' })

  $tl = New-Object System.Windows.Forms.TableLayoutPanel
  $tl.AutoSize = $true; $tl.AutoSizeMode = 'GrowAndShrink'; $tl.ColumnCount = 2
  $tl.Padding = New-Object System.Windows.Forms.Padding((S 14), (S 12), (S 14), (S 8))
  [void]$tl.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')))
  [void]$tl.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')))

  $ed = @{ All = @($All); Base = $Base; Profiles = $profs; Saved = $false; LastDefault = '' }
  $ed.Name = New-DialogText; $ed.Host = New-DialogText
  $ed.Proto = New-Object System.Windows.Forms.ComboBox
  $ed.Proto.DropDownStyle = 'DropDownList'; $ed.Proto.Width = (S 120); $ed.Proto.Margin = New-Object System.Windows.Forms.Padding(0, (S 3), 0, (S 3))
  [void]$ed.Proto.Items.AddRange(@('ssh', 'http', 'https', 'rdp'))
  $ed.Port = New-DialogText 90
  $ed.Vpn = New-Object System.Windows.Forms.ComboBox
  $ed.Vpn.DropDownStyle = 'DropDownList'; $ed.Vpn.Width = (S 300); $ed.Vpn.Margin = New-Object System.Windows.Forms.Padding(0, (S 3), 0, (S 3))
  $ed.VpnNames = @($profs | ForEach-Object { $_.Name })
  foreach ($p in $profs) { [void]$ed.Vpn.Items.Add("$($p.Display)  [$($p.Host)]") }
  $ed.User = New-DialogText; $ed.Path = New-DialogText; $ed.Key = New-DialogText; $ed.Desc = New-DialogText; $ed.Tags = New-DialogText
  # Digits-only text box (1-600, checked on save): a NumericUpDown spin button cannot be themed dark and stays white
  $ed.Timeout = New-DialogText 90
  $ed.Timeout.Text = '30'; $ed.Timeout.MaxLength = 3
  $ed.Timeout.Add_KeyPress({ param($s, $e) if (-not [char]::IsDigit($e.KeyChar) -and -not [char]::IsControl($e.KeyChar)) { $e.Handled = $true } })
  $ed.Auto = New-Object System.Windows.Forms.CheckBox
  $ed.Auto.Text = '필요하면 VPN을 자동으로 연결'; $ed.Auto.AutoSize = $true; $ed.Auto.Checked = $true
  $script:ed = $ed

  $ed.Proto.Add_SelectedIndexChanged({
      $e = $script:ed
      $proto = [string]$e.Proto.SelectedItem
      $e.Path.Enabled = ($proto -eq 'http' -or $proto -eq 'https')
      $e.Key.Enabled = ($proto -eq 'ssh')
      $new = "$(Get-BookmarkDefaultPort $proto)"
      if ($e.Port.Text.Trim() -eq '' -or $e.Port.Text.Trim() -eq $e.LastDefault) { $e.Port.Text = $new }
      $e.LastDefault = $new
    })

  if ($Base) {
    $ed.Name.Text = $Base.name; $ed.Host.Text = $Base.host
    $ed.Proto.SelectedItem = $Base.protocol
    $ed.Port.Text = "$($Base.port)"
    $bp = Resolve-BookmarkProfile $profs $Base.vpnProfile
    if ($bp) { $ed.Vpn.SelectedIndex = [array]::IndexOf($ed.VpnNames, $bp.Name) }
    $ed.User.Text = $Base.user; $ed.Path.Text = $Base.path; $ed.Key.Text = $Base.sshKey
    $ed.Desc.Text = $Base.description; $ed.Tags.Text = (@($Base.tags) -join ',')
    $ed.Timeout.Text = [string][Math]::Min(600, [Math]::Max(1, [int]$Base.connectTimeout))
    $ed.Auto.Checked = [bool]$Base.autoConnect
  } else {
    $ed.Proto.SelectedIndex = 0
    $pick = @($profs | Where-Object { $_.IsDefault }) + @($profs | Where-Object { $_.State -eq 'Connected' }) + @($profs) | Select-Object -First 1
    if ($pick) { $ed.Vpn.SelectedIndex = [array]::IndexOf($ed.VpnNames, $pick.Name) }
  }

  $rows = @(
    @('이름', $ed.Name), @('호스트 (IP/이름)', $ed.Host), @('프로토콜', $ed.Proto), @('포트', $ed.Port), @('VPN 프로필', $ed.Vpn),
    @('사용자 (선택)', $ed.User), @('경로 (웹)', $ed.Path), @('SSH 키 파일', $ed.Key), @('설명', $ed.Desc), @('태그 (쉼표)', $ed.Tags),
    @('연결 대기 (초)', $ed.Timeout), @('', $ed.Auto))
  $i = 0
  foreach ($r in $rows) {
    $tl.RowCount = $i + 1
    $tl.Controls.Add((New-DialogLabel $r[0]), 0, $i)
    $tl.Controls.Add($r[1], 1, $i)
    $i++
  }

  $btnOk = New-Object System.Windows.Forms.Button
  $btnOk.Text = '저장'; $btnOk.AutoSize = $true
  $btnCancel = New-Object System.Windows.Forms.Button
  $btnCancel.Text = '취소'; $btnCancel.AutoSize = $true; $btnCancel.DialogResult = 'Cancel'
  $bar = New-Object System.Windows.Forms.FlowLayoutPanel
  $bar.FlowDirection = 'RightToLeft'; $bar.AutoSize = $true; $bar.Dock = 'Fill'
  $bar.Margin = New-Object System.Windows.Forms.Padding(0, (S 8), 0, 0)
  $bar.Controls.AddRange(@($btnCancel, $btnOk))
  $tl.RowCount = $i + 1
  $tl.Controls.Add($bar, 0, $i); $tl.SetColumnSpan($bar, 2)
  $dlg.Controls.Add($tl)
  $dlg.AcceptButton = $btnOk; $dlg.CancelButton = $btnCancel

  $btnOk.Add_Click({
      $e = $script:ed
      try {
        $vi = $e.Vpn.SelectedIndex
        $f = @{
          name = $e.Name.Text; host = $e.Host.Text; protocol = [string]$e.Proto.SelectedItem; port = $e.Port.Text
          vpn = $(if ($vi -ge 0) { $e.VpnNames[$vi] } else { '' }); user = $e.User.Text
          path = $(if ($e.Path.Enabled) { $e.Path.Text } else { '' }); sshKey = $(if ($e.Key.Enabled) { $e.Key.Text } else { '' })
          description = $e.Desc.Text; tags = $e.Tags.Text; connectTimeout = [string]$e.Timeout.Text; autoConnect = $e.Auto.Checked
        }
        $rec = New-BookmarkFromFields $e.Base $f $e.Profiles $e.All
        $new = if ($e.Base) { @($e.All | ForEach-Object { if ($_.id -ieq $e.Base.id) { $rec } else { $_ } }) } else { @($e.All) + $rec }
        [void](Save-Bookmarks -Bookmarks $new)
        $e.Saved = $true
        $this.FindForm().DialogResult = 'OK'
      } catch {
        [void][System.Windows.Forms.MessageBox]::Show($this.FindForm(), $_.Exception.Message, 'OpenConnectSg', 'OK', 'Warning')
      }
    })

  Set-DialogTheme $dlg
  Register-DialogHook $dlg
  $owner = if ($form.Visible) { $form } else { $null }
  [void]$dlg.ShowDialog($owner)
  $saved = $ed.Saved
  $dlg.Dispose()
  return $saved
}

function Update-ManagerList {
  $m = $script:mg
  try { $m.Items = @(Get-Bookmarks) }
  catch {
    $m.Items = @()
    [void][System.Windows.Forms.MessageBox]::Show($m.Dlg, "북마크 파일을 읽을 수 없습니다: $($_.Exception.Message)", 'OpenConnectSg', 'OK', 'Warning')
  }
  $m.List.BeginUpdate()
  try {
    $m.List.Items.Clear()
    foreach ($b in $m.Items) {
      $p = Resolve-BookmarkProfile $script:profiles $b.vpnProfile
      $vpnText = if ($p) { [string]$p.Display } else { "$($b.vpnProfile) (미등록)" }
      $it = New-Object System.Windows.Forms.ListViewItem([string]$b.name)
      foreach ($t in @("$($b.host):$($b.port)", (Get-BookmarkKindText $b), $vpnText, $(if ($b.autoConnect) { '예' } else { '아니오' }))) { [void]$it.SubItems.Add($t) }
      $it.Tag = $b.id
      [void]$m.List.Items.Add($it)
    }
    if ($m.List.Items.Count -gt 0) { $m.List.Items[0].Selected = $true }
  } finally { $m.List.EndUpdate() }
  $has = ($m.List.Items.Count -gt 0)
  $m.Edit.Enabled = $has; $m.Remove.Enabled = $has
}

function Get-ManagerSelected {
  $m = $script:mg
  if ($m.List.SelectedItems.Count -eq 0) { return $null }
  $id = [string]$m.List.SelectedItems[0].Tag
  return $m.Items | Where-Object { $_.id -eq $id } | Select-Object -First 1
}

function Invoke-ManagerAdd {
  if (Show-BookmarkEditor $null $script:mg.Items) { Update-ManagerList; Update-AfterBookmarkChange }
}

function Invoke-ManagerEdit {
  $b = Get-ManagerSelected
  if ($b -and (Show-BookmarkEditor $b $script:mg.Items)) { Update-ManagerList; Update-AfterBookmarkChange }
}

function Invoke-ManagerRemove {
  $m = $script:mg
  $b = Get-ManagerSelected
  if (-not $b) { return }
  $ans = [System.Windows.Forms.MessageBox]::Show($m.Dlg, "북마크 '$($b.name)' 을(를) 삭제할까요?", 'OpenConnectSg', 'YesNo', 'Question')
  if ($ans -ne 'Yes') { return }
  try {
    [void](Save-Bookmarks -Bookmarks @($m.Items | Where-Object { $_.id -ne $b.id }))
  } catch {
    [void][System.Windows.Forms.MessageBox]::Show($m.Dlg, $_.Exception.Message, 'OpenConnectSg', 'OK', 'Warning')
    return
  }
  Update-ManagerList; Update-AfterBookmarkChange
}

# Ctrl+B: bookmark management dialog (add / edit / remove).
function Show-BookmarkManager {
  if (-not $script:bmAvailable) { return }
  $dlg = New-Object System.Windows.Forms.Form
  $dlg.Text = '호스트 북마크 관리'; $dlg.Font = $font; $dlg.AutoScaleMode = 'None'
  $dlg.ShowInTaskbar = $false; $dlg.KeyPreview = $true
  $dlg.StartPosition = $(if ($form.Visible) { 'CenterParent' } else { 'CenterScreen' })
  $dlg.ClientSize = New-Object System.Drawing.Size((S 760), (S 400))
  $dlg.MinimumSize = New-Object System.Drawing.Size((S 560), (S 300))
  $tl = New-Object System.Windows.Forms.TableLayoutPanel
  $tl.Dock = 'Fill'; $tl.ColumnCount = 1; $tl.RowCount = 2
  $tl.Padding = New-Object System.Windows.Forms.Padding((S 10))
  [void]$tl.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent', 100)))
  [void]$tl.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
  $list = New-Object System.Windows.Forms.ListView
  $list.Dock = 'Fill'; $list.View = 'Details'; $list.FullRowSelect = $true; $list.MultiSelect = $false; $list.HideSelection = $false
  foreach ($c in @(@('이름', 180), @('대상', 200), @('종류', 70), @('VPN 프로필', 170), @('자동 연결', 80))) { [void]$list.Columns.Add($c[0], (S $c[1])) }
  Set-DoubleBuffered $list; Initialize-ListViewHeader $list
  $bar = New-Object System.Windows.Forms.FlowLayoutPanel
  $bar.Dock = 'Fill'; $bar.AutoSize = $true; $bar.Margin = New-Object System.Windows.Forms.Padding(0, (S 6), 0, 0)
  $mk = {
    param($text)
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $text; $b.AutoSize = $true; $b.Padding = New-Object System.Windows.Forms.Padding((S 8), (S 2), (S 8), (S 2))
    $bar.Controls.Add($b); return $b
  }
  $btnAddB = & $mk '추가…'; $btnEditB = & $mk '수정…'; $btnRemB = & $mk '삭제'; $btnCloseB = & $mk '닫기'
  $btnCloseB.DialogResult = 'Cancel'; $dlg.CancelButton = $btnCloseB
  $tl.Controls.Add($list, 0, 0); $tl.Controls.Add($bar, 0, 1)
  $dlg.Controls.Add($tl)
  $script:mg = @{ Dlg = $dlg; List = $list; Items = @(); Edit = $btnEditB; Remove = $btnRemB }
  $btnAddB.Add_Click({ Invoke-ManagerAdd })
  $btnEditB.Add_Click({ Invoke-ManagerEdit })
  $btnRemB.Add_Click({ Invoke-ManagerRemove })
  $list.Add_DoubleClick({ Invoke-ManagerEdit })
  $dlg.Add_KeyDown({
      param($s, $e)
      if ($e.KeyCode -eq 'Insert') { $e.Handled = $true; Invoke-ManagerAdd }
      elseif ($e.KeyCode -eq 'Delete' -and $script:mg.List.Focused) { $e.Handled = $true; Invoke-ManagerRemove }
      elseif ($e.KeyCode -eq 'Enter' -and $script:mg.List.Focused) { $e.Handled = $true; Invoke-ManagerEdit }
    })
  Set-DialogTheme $dlg
  Register-DialogHook $dlg
  Update-ManagerList
  $owner = if ($form.Visible) { $form } else { $null }
  [void]$dlg.ShowDialog($owner)
  $dlg.Dispose()
  $script:mg = $null
}

# Tray menu: Bookmarks -> [VPN profile] -> bookmark (SSH / Web / RDP)
function Add-BookmarkMenu {
  $rootItem = New-Object System.Windows.Forms.ToolStripMenuItem('북마크 (Bookmarks)')
  $rootItem.BackColor = $script:pal.Panel; $rootItem.ForeColor = $script:pal.Fore
  $groups = @(Get-BookmarkGroups $script:bookmarks $script:profiles)
  if ($groups.Count -eq 0) {
    $none = New-Object System.Windows.Forms.ToolStripMenuItem('(북마크 없음)')
    $none.Enabled = $false; $none.BackColor = $script:pal.Panel; $none.ForeColor = $script:pal.Fore
    [void]$rootItem.DropDownItems.Add($none)
  }
  foreach ($g in $groups) {
    $gi = New-Object System.Windows.Forms.ToolStripMenuItem([string]$g.Label)
    $gi.BackColor = $script:pal.Panel; $gi.ForeColor = $script:pal.Fore
    if ($g.Profile -and $g.Profile.State -eq 'Connected') { $gi.Checked = $true }
    foreach ($b in $g.Items) {
      $bi = New-Object System.Windows.Forms.ToolStripMenuItem("$($b.name)  ($(Get-BookmarkKindText $b))")
      $bi.Tag = $b.id
      $bi.ToolTipText = "$($b.host):$($b.port)"
      $bi.Enabled = [bool]$g.Profile -and -not $script:job
      $bi.BackColor = $script:pal.Panel; $bi.ForeColor = $script:pal.Fore
      $bi.Add_Click({ Open-Bookmark (Find-BookmarkById ([string]$this.Tag)) })
      [void]$gi.DropDownItems.Add($bi)
    }
    [void]$rootItem.DropDownItems.Add($gi)
  }
  [void]$rootItem.DropDownItems.Add('-')
  $manageItem = New-Object System.Windows.Forms.ToolStripMenuItem('북마크 관리…  (Ctrl+B)')
  $manageItem.BackColor = $script:pal.Panel; $manageItem.ForeColor = $script:pal.Fore
  $manageItem.Add_Click({ Show-BookmarkManager })
  [void]$rootItem.DropDownItems.Add($manageItem)
  [void]$menu.Items.Add($rootItem)
}

function Update-All([switch]$Force) {
  $list = Get-TrayProfiles
  foreach ($p in $list) { $p | Add-Member -NotePropertyName State -NotePropertyValue (Get-ConnState $p) -Force }
  Update-BookmarkData
  $sig = ($list | ForEach-Object { "$($_.Name)|$($_.State)|$($_.IsDefault)|$($_.Alias)" }) -join ';'
  $sig = "$sig#$script:bmFileSig"
  $script:profiles = $list
  if (-not $Force -and $sig -eq $script:stateSig) { Update-Buttons; return }
  $script:stateSig = $sig
  $now = Get-Date
  $script:refreshAt = @($now.AddSeconds(5), $now.AddSeconds(15), $now.AddSeconds(30))

  $script:rebuilding = $true   # suppress SelectedIndexChanged reports while rows are synchronised
  Sync-ProfileList $list
  if ($script:bmAvailable) { Sync-BookmarkList }
  $script:rebuilding = $false

  Set-WindowIcons (Get-OverallState $list $script:lastFailed)
  $act = $list | Where-Object { $_.State -ne 'Disconnected' } | Select-Object -First 1
  $tip = if ($act) { "OpenConnectSg - $(Get-StateText $act.State): $($act.Display)" } else { 'OpenConnectSg - 연결 안 됨' }
  $tray.Text = $tip.Substring(0, [Math]::Min(63, $tip.Length))
  if (-not $script:job) {
    if ($isAdmin) { $lblStatus.Text = "갱신 $(Get-Date -Format 'HH:mm:ss')" }
    else { $lblStatus.Text = '관리자 권한이 아니어서 보기 전용입니다.' }
  }
  if ($script:installIssue) { $lblStatus.Text = $script:installIssue }
  if ($script:bmError) { $msg = '북마크 파일 오류: ' + $script:bmError; $lblStatus.Text = $msg.Substring(0, [Math]::Min(150, $msg.Length)) }
  Rebuild-Menu
  Update-Buttons
  Update-Report
}

# ============================================================================
#  Events
# ============================================================================
$lv.Add_SelectedIndexChanged({ if (-not $script:rebuilding -and $lv.SelectedItems.Count -gt 0) { Update-Buttons; Update-Report } })
$lv.Add_DoubleClick({
    $p = Get-Selected
    if ($p -and $isAdmin -and -not $script:job) { if ($p.State -eq 'Disconnected') { Do-ConnectProfile $p } }
  })
$btnConnect.Add_Click({ Do-ConnectProfile (Get-Selected) })
$btnDisconnect.Add_Click({ Do-DisconnectProfile (Get-Selected) })
$btnRefresh.Add_Click({ Update-All -Force })
$rbBookmarks.Add_CheckedChanged({ Set-ViewMode $(if ($rbBookmarks.Checked) { 'bookmarks' } else { 'profiles' }) })
$lvBm.Add_SelectedIndexChanged({ if (-not $script:rebuilding) { Update-Buttons } })
$lvBm.Add_DoubleClick({ Open-Bookmark (Get-SelectedBookmark) })
$btnBmOpen.Add_Click({ Open-Bookmark (Get-SelectedBookmark) })
$btnBmManage.Add_Click({ Show-BookmarkManager })
function Open-EventViewer {
  # Text logs are deprecated: open Windows Event Viewer at the OpenConnectSg Custom View.
  try {
    $view = Join-Path $env:ProgramData 'Microsoft\Event Viewer\Views\OpenConnectSg.xml'
    if (Test-Path $view) { Start-Process eventvwr.msc -ArgumentList "/v:`"$view`"" } else { Start-Process eventvwr.msc }
  } catch {
    [void][System.Windows.Forms.MessageBox]::Show($form, "이벤트 뷰어를 열 수 없습니다: $($_.Exception.Message)", 'OpenConnectSg')
  }
}
$btnLog.Add_Click({ Open-EventViewer })
$btnAdd.Add_Click({
    # The setup wizard is interactive (password prompt), so it runs in a visible console.
    $cmd = "& '$cliPs1' setup; Write-Host ''; Read-Host '완료되었습니다. Enter 키를 누르면 창이 닫힙니다'"
    Start-Process powershell.exe -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', $cmd
  })
$doLookup = {
  $q = $tbLook.Text.Trim()
  if (-not $q) { return }
  $ip = Resolve-IPv4 $q
  if (-not $ip) { $txtLookRes.Text = '주소를 확인할 수 없음'; $txtLookRes.ForeColor = $script:pal.Error; return }
  $pt = Get-PathTo $ip
  $txtLookRes.Text = "$ip → $(Format-Path $pt)"
  $txtLookRes.ForeColor = if ($pt -and $pt.IsVpn) { $script:pal.Connected } else { $script:pal.Fore }
}
$btnLook.Add_Click($doLookup)
$tbLook.Add_KeyDown({ if ($_.KeyCode -eq 'Enter') { $_.SuppressKeyPress = $true; & $doLookup } })

$chkAuto.Add_Click({
    try { Set-AutoStart $chkAuto.Checked }
    catch {
      [void][System.Windows.Forms.MessageBox]::Show($form, "자동 실행 설정 실패: $($_.Exception.Message)", 'OpenConnectSg')
    }
    $chkAuto.Checked = Test-AutoStart
  })

# Keyboard shortcuts: F5 refresh, Enter connect / open bookmark, Delete disconnect, Ctrl+N new profile, Ctrl+B bookmark manager
$form.Add_KeyDown({
    param($sender, $e)
    $inText = $form.ActiveControl -is [System.Windows.Forms.TextBoxBase]
    if ($e.KeyCode -eq 'F5') { $e.Handled = $true; $e.SuppressKeyPress = $true; Update-All -Force }
    elseif ($e.Control -and $e.KeyCode -eq 'N') { $e.Handled = $true; $e.SuppressKeyPress = $true; if ($btnAdd.Enabled) { $btnAdd.PerformClick() } }
    elseif ($e.Control -and $e.KeyCode -eq 'B') { $e.Handled = $true; $e.SuppressKeyPress = $true; Show-BookmarkManager }
    elseif ($e.KeyCode -eq 'Enter' -and $form.ActiveControl -eq $lvBm) { $e.Handled = $true; $e.SuppressKeyPress = $true; Open-Bookmark (Get-SelectedBookmark) }
    elseif ($e.KeyCode -eq 'Enter' -and -not $inText -and $form.ActiveControl -eq $lv) { $e.Handled = $true; $e.SuppressKeyPress = $true; if ($btnConnect.Enabled) { $btnConnect.PerformClick() } }
    elseif ($e.KeyCode -eq 'Delete' -and -not $inText -and $form.ActiveControl -eq $lv) { $e.Handled = $true; $e.SuppressKeyPress = $true; if ($btnDisconnect.Enabled) { $btnDisconnect.PerformClick() } }
  })

# Test hook helper: bitmap of a window. Screen copy first (shows what the user sees); when the desktop is locked / on a secure
# desktop CopyFromScreen throws, then the control paints itself (DrawToBitmap).
function Get-WindowBitmap($ctrl) {
  $r = $ctrl.Bounds
  $bmp = New-Object System.Drawing.Bitmap($r.Width, $r.Height)
  try {
    $gr = [System.Drawing.Graphics]::FromImage($bmp)
    try { $gr.CopyFromScreen($r.Location, [System.Drawing.Point]::Empty, $r.Size) } finally { $gr.Dispose() }
  } catch { $ctrl.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle(0, 0, $r.Width, $r.Height))) }
  return $bmp
}

# Test hook helper: PNG of a window (OCSG_TRAY_SNAPSHOT only)
function Save-WindowShot($ctrl, [string]$tag) {
  $theme = if ($script:isLight) { 'light' } else { 'dark' }
  $bmp = Get-WindowBitmap $ctrl
  $bmp.Save((Join-Path $env:OCSG_TRAY_SNAPSHOT ('tray-{0}-{1}x-{2}.png' -f $theme, $script:uiScale, $tag)), [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
}

# Test hook: colour of the rendered column header (first column and the far right) of each list, as #RRGGBB
function Get-HeaderPixels {
  $o = [ordered]@{}
  foreach ($pair in @(@('profiles', $lv), @('bookmarks', $lvBm))) {
    $v = $pair[1]
    if ($v.Width -le 0 -or $v.Height -le 0) { continue }
    $bmp = New-Object System.Drawing.Bitmap($v.Width, $v.Height)
    try {
      $v.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle(0, 0, $v.Width, $v.Height)))
      $hx = { param($c) '#{0:X2}{1:X2}{2:X2}' -f $c.R, $c.G, $c.B }
      $y = [Math]::Max(3, [int]((S 4)))
      if ($env:OCSG_TRAY_SNAPSHOT) { $bmp.Save((Join-Path $env:OCSG_TRAY_SNAPSHOT ('header-{0}.bmp' -f $pair[0])), [System.Drawing.Imaging.ImageFormat]::Bmp) }
      $o[$pair[0]] = @{ left = (& $hx $bmp.GetPixel((S 40), $y)); right = (& $hx $bmp.GetPixel($v.ClientSize.Width - (S 6), $y)); lastColumnRight = ($v.Columns[$v.Columns.Count - 1].Width + 0); clientWidth = $v.ClientSize.Width }
    } catch { $o[$pair[0]] = @{ error = $_.Exception.Message } } finally { $bmp.Dispose() }
  }
  return $o
}

# Test hook: rendered pixels of the tray menu (connection dot colour / text centring) and of a disabled button (text contrast).
function Get-UiPixels([string]$part) {
  $o = [ordered]@{}
  $lum = { param($c) $f = { param($v) $v = $v / 255.0; if ($v -le 0.03928) { $v / 12.92 } else { [Math]::Pow(($v + 0.055) / 1.055, 2.4) } }; 0.2126 * (& $f $c.R) + 0.7152 * (& $f $c.G) + 0.0722 * (& $f $c.B) }
  $hex = { param($c) '#{0:X2}{1:X2}{2:X2}' -f $c.R, $c.G, $c.B }
  if ($part -eq 'menu') { try {
    $item = @($menu.Items | Where-Object { $_ -is [System.Windows.Forms.ToolStripMenuItem] -and $_.HasDropDownItems -and $_.Text -notlike '북마크*' } | Select-Object -First 1)
    if ($item.Count -gt 0 -and $menu.Visible) {
      $item[0].Checked = $true; $menu.Invalidate(); [System.Windows.Forms.Application]::DoEvents()
      $bmp = New-Object System.Drawing.Bitmap($menu.Width, $menu.Height)
      $menu.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle(0, 0, $menu.Width, $menu.Height)))
      $b = $item[0].Bounds
      $cy = $b.Top + [int]($b.Height / 2); $cx = [int]([Math]::Round(4 * $script:uiScale) + 9 * $script:uiScale)
      $bg = $bmp.GetPixel($b.Right - (S 40), $b.Top + 2)
      # ink rows of the text (columns right of the dot gutter) -> top / bottom margin inside the item
      $first = -1; $last = -1
      for ($y = $b.Top + 1; $y -lt $b.Bottom - 1; $y++) {
        for ($x = $b.Left + (S 40); $x -lt $b.Left + (S 160); $x += 1) {
          $c = $bmp.GetPixel($x, $y)
          if ([Math]::Abs($c.R - $bg.R) + [Math]::Abs($c.G - $bg.G) + [Math]::Abs($c.B - $bg.B) -gt 150) { if ($first -lt 0) { $first = $y }; $last = $y; break }
        }
      }
      $o['menu'] = [ordered]@{ dot = (& $hex $bmp.GetPixel($cx, $cy)); dotExpected = (& $hex $script:pal.Connected); itemHeight = $b.Height
                               textTopMargin = $(if ($first -ge 0) { $first - $b.Top } else { -1 }); textBottomMargin = $(if ($first -ge 0) { $b.Bottom - 1 - $last } else { -1 }) }
      $bmp.Dispose()
    }
  } catch { $o['menu'] = @{ error = $_.Exception.Message } } }
  if ($part -eq 'button') { try {
    $bb = New-Object System.Drawing.Bitmap($btnConnect.Width, $btnConnect.Height)
    $btnConnect.DrawToBitmap($bb, (New-Object System.Drawing.Rectangle(0, 0, $btnConnect.Width, $btnConnect.Height)))
    $back = $bb.GetPixel((S 6), $btnConnect.Height / 2)
    $best = 0.0; $bestC = $back
    for ($y = (S 4); $y -lt $btnConnect.Height - (S 4); $y++) { for ($x = (S 8); $x -lt $btnConnect.Width - (S 8); $x++) { $c = $bb.GetPixel($x, $y); $d = [Math]::Abs((& $lum $c) - (& $lum $back)); if ($d -gt $best) { $best = $d; $bestC = $c } } }
    $l1 = [Math]::Max((& $lum $bestC), (& $lum $back)); $l2 = [Math]::Min((& $lum $bestC), (& $lum $back))
    $o['disabledButton'] = [ordered]@{ enabled = $btnConnect.Enabled; back = (& $hex $back); text = (& $hex $bestC); contrast = [Math]::Round(($l1 + 0.05) / ($l2 + 0.05), 2) }
    $bb.Dispose()
  } catch { $o['disabledButton'] = @{ error = $_.Exception.Message } } }
  return $o
}

# Test hook: window state as JSON (works on a locked desktop where screenshots only show the lock screen)
function Save-TrayState([string]$tag, [hashtable]$extra = @{}) {
  $rows = { param($lvw) @($lvw.Items | ForEach-Object { ($_.SubItems | ForEach-Object { $_.Text }) -join '|' }) }
  $menuText = { param($items) @($items | Where-Object { $_ -is [System.Windows.Forms.ToolStripMenuItem] } | ForEach-Object { $_.Text }) }
  $bmMenu = @($menu.Items | Where-Object { $_ -is [System.Windows.Forms.ToolStripMenuItem] -and $_.Text -like '북마크*' } | Select-Object -First 1)
  $groups = @()
  if ($bmMenu.Count -gt 0) {
    foreach ($g in $bmMenu[0].DropDownItems) {
      if ($g -is [System.Windows.Forms.ToolStripMenuItem] -and $g.HasDropDownItems) { $groups += ("{0} => {1}" -f $g.Text, ((& $menuText $g.DropDownItems) -join ' ; ')) }
    }
  }
  $profMenu = @($menu.Items | Where-Object { $_ -is [System.Windows.Forms.ToolStripMenuItem] -and $_.HasDropDownItems -and $_.Text -notlike '북마크*' } | ForEach-Object { '{0} => {1}' -f $_.Text, ((& $menuText $_.DropDownItems) -join ' ; ') })
  $o = [ordered]@{
    tag = $tag; view = $script:viewMode; scale = $script:uiScale
    profileRows = (& $rows $lv); bookmarkRows = (& $rows $lvBm); bookmarkKeys = @($lvBm.Items | ForEach-Object { $_.ImageKey })
    bookmarkListVisible = $lvBm.Visible; profileListVisible = $lv.Visible
    quickConnectVisible = $btnBmOpen.Visible; quickConnectEnabled = $btnBmOpen.Enabled; manageVisible = $btnBmManage.Visible
    menuTop = (& $menuText $menu.Items); menuBookmarkGroups = $groups
    installIssue = [string]$script:installIssue; legacyCleaned = [int]$script:legacyCleaned
    reportLength = $txt.TextLength; reportFirstVisibleLine = [int][OcsgTray.Native]::SendMessage($txt.Handle, 0xCE, [IntPtr]::Zero, [IntPtr]::Zero); reportLineCount = $txt.Lines.Count; reportText = [string]$txt.Text
    headerPixels = (Get-HeaderPixels); menuProfileGroups = @($profMenu); menuRenderer = $menu.Renderer.GetType().Name
  }
  foreach ($k in $extra.Keys) { $o[$k] = $extra[$k] }
  [System.IO.File]::WriteAllText((Join-Path $env:OCSG_TRAY_SNAPSHOT "state-$tag.json"), ($o | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
}

# Test hook: layout audit of a window at the current (simulated) DPI scale.
# Reports controls that extend outside their parent, overlapping siblings, text wider/taller than its control,
# and status-bar items pushed out of the main strip. An empty result means no overlap / clipping was detected.
function Get-LayoutIssues($root) {
  $issues = New-Object System.Collections.ArrayList
  $name = { param($c) $t = [string]$c.Text; if ($t.Length -gt 16) { $t = $t.Substring(0, 16) }; ('{0}[{1}]' -f $c.GetType().Name, $t) }
  $walk = $null
  $walk = {
    param($parent)
    $kids = @($parent.Controls | Where-Object { $_.Visible })
    $client = $parent.ClientRectangle
    foreach ($c in $kids) {
      $b = $c.Bounds
      if ($c.Dock -eq 'None' -and ($b.Left -lt -1 -or $b.Top -lt -1 -or $b.Right -gt ($client.Width + 1) -or $b.Bottom -gt ($client.Height + 1))) {
        if (-not ($parent -is [System.Windows.Forms.ScrollableControl] -and $parent.AutoScroll)) { [void]$issues.Add(("outside: {0} {1} not inside {2} {3}x{4}" -f (& $name $c), $b, (& $name $parent), $client.Width, $client.Height)) }
      }
      # AutoSize controls were sized to their text by WinForms itself (a cut-off would show up as 'outside'); only fixed-size ones are measured
      if (($c -is [System.Windows.Forms.ButtonBase] -or $c -is [System.Windows.Forms.Label]) -and $c.Text -and -not $c.AutoSize) {
        $m = [System.Windows.Forms.TextRenderer]::MeasureText($c.Text, $c.Font, (New-Object System.Drawing.Size(65535, 65535)), [System.Windows.Forms.TextFormatFlags]::NoPadding)
        if ($m.Width -gt $c.ClientSize.Width -or $m.Height -gt $c.ClientSize.Height) {
          [void]$issues.Add(("clipped: {0} text {1}x{2} > client {3}x{4}" -f (& $name $c), $m.Width, $m.Height, $c.ClientSize.Width, $c.ClientSize.Height))
        }
      }
    }
    $free = @($kids | Where-Object { $_.Dock -eq 'None' })
    for ($i = 0; $i -lt $free.Count; $i++) {
      for ($j = $i + 1; $j -lt $free.Count; $j++) {
        if ($free[$i].Bounds.IntersectsWith($free[$j].Bounds)) { [void]$issues.Add(("overlap: {0} x {1} in {2}" -f (& $name $free[$i]), (& $name $free[$j]), (& $name $parent))) }
      }
    }
    foreach ($c in $kids) { if ($c -is [System.Windows.Forms.SplitContainer]) { & $walk $c.Panel1; & $walk $c.Panel2 } else { & $walk $c } }
  }
  & $walk $root
  foreach ($ss in @($root.Controls | Where-Object { $_ -is [System.Windows.Forms.StatusStrip] })) {
    $items = @($ss.Items | Where-Object { $_.Visible })
    foreach ($it in $items) {
      if ($it.Placement -ne 'Main') { [void]$issues.Add(("status item pushed out: {0} ({1})" -f $it.Text, $it.Placement)) }
      elseif ($it.Bounds.Right -gt ($ss.ClientRectangle.Width + 1)) { [void]$issues.Add(("status item outside: {0}" -f $it.Text)) }
    }
    for ($i = 0; $i -lt $items.Count; $i++) { for ($j = $i + 1; $j -lt $items.Count; $j++) { if ($items[$i].Placement -eq 'Main' -and $items[$j].Placement -eq 'Main' -and $items[$i].Bounds.IntersectsWith($items[$j].Bounds)) { [void]$issues.Add(("status items overlap: {0} x {1}" -f $items[$i].Text, $items[$j].Text)) } } }
  }
  return $issues.ToArray()   # callers wrap the call in @() so that 0 or 1 results are still arrays
}

$tray.Add_MouseClick({ if ($_.Button -eq 'Left') { Show-Main } })
$tray.Add_BalloonTipClicked({ Show-Main })

$form.Add_FormClosing({
    # Hide to tray on any close except the tray's own Exit, Windows shutdown or Task Manager
    $reason = [string]$_.CloseReason
    if (-not $script:quitting -and $reason -notin @('WindowsShutDown', 'TaskManagerClosing', 'ApplicationExitCall')) {
      $_.Cancel = $true
      $form.Hide()
      if (-not $script:hintShown) {
        $script:hintShown = $true
        $tray.ShowBalloonTip(2500, 'OpenConnectSg', '트레이에서 계속 실행 중입니다. 아이콘을 클릭하면 창이 열립니다.', 'Info')
      }
    }
  })

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 3000
$timer.Add_Tick({
    if ($script:showEvt.WaitOne(0)) { Show-Main }
    if ($script:job -and $script:job.HasExited) { Complete-Job; return }
    try {
      $light = Test-LightTheme
      if ($light -ne $script:isLight) { $script:isLight = $light; $script:pal = Get-ThemePalette $light; Apply-Theme }
    } catch { }
    try { Update-All; Update-ReportIfDue } catch { $lblStatus.Text = "갱신 오류: $($_.Exception.Message)" }
  })

# Faster tick just for the "bring to front" signal from a second launch
$showTimer = New-Object System.Windows.Forms.Timer
$showTimer.Interval = 500
$showTimer.Add_Tick({
    if ($script:showEvt.WaitOne(0)) { Show-Main }
    Complete-Report
    try { Update-BookmarkHealth } catch { }
  })

$form.Add_Shown({
    $split.Panel1MinSize = (S 140); $split.Panel2MinSize = (S 140)
    try { $split.SplitterDistance = [int]($split.Height * 0.42) } catch { }
    Apply-Theme
    $timer.Start(); $showTimer.Start()
    try { Update-All -Force } catch { $lblStatus.Text = "갱신 오류: $($_.Exception.Message)" }
    Set-WindowIcons (Get-OverallState $script:profiles $script:lastFailed)
    # Test hook: OCSG_TRAY_SOAK=<cycles> (with OCSG_TRAY_SNAPSHOT=<dir>) runs an accelerated residency test: every cycle switches the view,
    # rebuilds lists/menu/report, now and then re-applies the theme, hides/shows the window and opens the manager dialog.
    # Handle / GDI / USER / memory samples go to soak.json (tests	ools\Measure-TrayResidency.ps1, Tray.Tests.ps1)
    if ($env:OCSG_TRAY_SOAK -and $env:OCSG_TRAY_SNAPSHOT) {
      $script:soak = @{ n = 0; total = [int]$env:OCSG_TRAY_SOAK; samples = (New-Object System.Collections.ArrayList); dialogs = 0 }
      $soakT = New-Object System.Windows.Forms.Timer
      $soakT.Interval = 40
      $soakT.Add_Tick({
          param($sender, $ea)
          $sender.Stop()
          try {
            $script:soak.n++
            $n = $script:soak.n
            $toBm = ($n % 2 -eq 1)
            if ($toBm) { $rbBookmarks.Checked = $true } else { $rbProfiles.Checked = $true }
            Update-All -Force
            if ($n % 7 -eq 0) { $script:isLight = -not $script:isLight; $script:pal = Get-ThemePalette $script:isLight; Apply-Theme }
            if ($n % 5 -eq 0) { $form.Hide(); Show-Main }
            if ($n % 15 -eq 0) { $script:dlgHook = { param($d) $d.Close() }; Show-BookmarkManager; $script:soak.dialogs++ }
            [System.Windows.Forms.Application]::DoEvents()
            if ($n % 10 -eq 0) {
              [GC]::Collect(); [GC]::WaitForPendingFinalizers(); [GC]::Collect()
              $pr = [System.Diagnostics.Process]::GetCurrentProcess(); $pr.Refresh()
              [void]$script:soak.samples.Add([ordered]@{
                  cycle = $n; handles = $pr.HandleCount; gdi = [int][OcsgTray.Native]::GetGuiResources($pr.Handle, 0); user = [int][OcsgTray.Native]::GetGuiResources($pr.Handle, 1)
                  privateMB = [math]::Round($pr.PrivateMemorySize64 / 1MB, 1); workingSetMB = [math]::Round($pr.WorkingSet64 / 1MB, 1)
                  managedMB = [math]::Round([GC]::GetTotalMemory($false) / 1MB, 1); threads = $pr.Threads.Count })
            }
          } catch { [System.IO.File]::AppendAllText($script:errLog, "soak: $($_ | Out-String)`r`n") }
          if ($script:soak.n -ge $script:soak.total) {
            [System.IO.File]::WriteAllText((Join-Path $env:OCSG_TRAY_SNAPSHOT 'soak.json'), ([ordered]@{ cycles = $script:soak.n; dialogs = $script:soak.dialogs; samples = @($script:soak.samples) } | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
            Exit-Tray
          } else { $sender.Start() }
        })
      $soakT.Start()
    }
    # Test hook: OCSG_TRAY_SNAPSHOT=<dir> saves a screenshot of the window and exits (used by tests/tools only)
    elseif ($env:OCSG_TRAY_SNAPSHOT) {
      $snap = New-Object System.Windows.Forms.Timer
      $snap.Interval = 3000
      $snap.Add_Tick({
          param($sender, $ea)
          $sender.Stop()
          try {
            $form.TopMost = $true; $form.Activate(); [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 400
            $theme = if ($script:isLight) { 'light' } else { 'dark' }
            $shot = {
              param($tag)
              $bmp = Get-WindowBitmap $form
              $bmp.Save((Join-Path $env:OCSG_TRAY_SNAPSHOT ('tray-{0}-{1}x-{2}.png' -f $theme, $script:uiScale, $tag)), [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
            }
            & $shot 'normal'
            Save-TrayState 'normal' @{ layoutIssues = @(Get-LayoutIssues $form); uiPixels = (Get-UiPixels 'button') }
            # Smallest allowed window with a very long lookup result: nothing may overlap
            $txtLookRes.Text = '203.0.113.45 → 일반 네트워크 · 이더넷 [회사 내부망 Corporate-Network-Segment-A] · 출발 IP 192.168.100.123 → 게이트웨이 192.168.100.1 (매우 긴 결과 텍스트 줄바꿈 확인용)'
            $form.Size = $form.MinimumSize; [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 500
            & $shot 'min'
            Save-TrayState 'min' @{ layoutIssues = @(Get-LayoutIssues $form) }
            # Bookmark view, management dialog and editor dialog
            $form.Size = New-Object System.Drawing.Size((S 780), (S 640)); [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 300
            $rbBookmarks.Checked = $true; [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 800
            & $shot 'bookmarks'
            Save-TrayState 'bookmarks' @{ layoutIssues = @(Get-LayoutIssues $form) }
            # Tray context menu: top level (hover on the profile entry) and its cascading submenu
            $menu.Show($form, (New-Object System.Drawing.Point((S 60), (S 60)))); [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 400
            $profItem = @($menu.Items | Where-Object { $_ -is [System.Windows.Forms.ToolStripMenuItem] -and $_.HasDropDownItems } | Select-Object -First 1)
            if ($profItem.Count -gt 0) { $profItem[0].Select(); $profItem[0].ShowDropDown(); [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 400 }
            Save-TrayState 'menu' @{ uiPixels = (Get-UiPixels 'menu') }
            Save-WindowShot $menu 'menu'
            if ($profItem.Count -gt 0) { Save-WindowShot $profItem[0].DropDown 'menusub' }
            $menu.Close(); [System.Windows.Forms.Application]::DoEvents()
            # Scripted add + edit through the real dialogs and handlers (also proves the store is written)
            $script:dlgHook = {
              param($d)
              Save-WindowShot $d 'manager'
              Save-TrayState 'managerwin' @{ layoutIssues = @(Get-LayoutIssues $d) }
              $m = $script:mg
              $before = @($m.List.Items | ForEach-Object { ($_.SubItems | ForEach-Object { $_.Text }) -join '|' })
              $script:dlgHook = {
                param($e2)
                Save-WindowShot $e2 'editor'
                $e = $script:ed
                $e.Name.Text = 'Selftest Added'; $e.Host.Text = 'selftest.example'
                $e.Proto.SelectedItem = 'https'
                $e.Path.Text = '/portal'
                $e.Tags.Text = 'a,b'
                $dump = @{ editorProtocols = (@($e.Proto.Items) -join ','); editorVpnItems = $e.Vpn.Items.Count; editorVpnIndex = $e.Vpn.SelectedIndex
                           editorPortAfterHttps = $e.Port.Text; editorPathEnabled = $e.Path.Enabled; editorKeyEnabled = $e.Key.Enabled
                           editorProtoBack = ('#{0:X2}{1:X2}{2:X2}' -f $e.Proto.BackColor.R, $e.Proto.BackColor.G, $e.Proto.BackColor.B); editorVpnBack = ('#{0:X2}{1:X2}{2:X2}' -f $e.Vpn.BackColor.R, $e.Vpn.BackColor.G, $e.Vpn.BackColor.B)
                           editorTimeoutType = $e.Timeout.GetType().Name; editorAutoFlat = [string]$e.Auto.FlatStyle; mainAutoFlat = [string]$chkAuto.FlatStyle
                           editorBounds = "$($e2.Width)x$($e2.Height)"; managerBefore = ($before -join ' ; '); layoutIssues = @(Get-LayoutIssues $e2) }
                Save-TrayState 'editor' $dump
                $e2.AcceptButton.PerformClick()
              }
              [void](Show-BookmarkEditor $null $m.Items)
              Update-ManagerList; Update-AfterBookmarkChange
              $added = $m.Items | Where-Object { $_.name -eq 'Selftest Added' } | Select-Object -First 1
              $script:dlgHook = { param($e3) $script:ed.Desc.Text = 'edited by selftest'; $script:ed.Name.Text = 'Selftest Renamed'; $e3.AcceptButton.PerformClick() }
              if ($added) { [void](Show-BookmarkEditor $added $m.Items); Update-ManagerList; Update-AfterBookmarkChange }
              Save-TrayState 'manager' @{ managerRows = (@($m.List.Items | ForEach-Object { ($_.SubItems | ForEach-Object { $_.Text }) -join '|' }) -join ' ; ') }
              $d.Close()
            }
            Show-BookmarkManager
          } catch { [System.IO.File]::AppendAllText($script:errLog, "snapshot: $($_ | Out-String)`r`n") }
          Exit-Tray
        })
      $snap.Start()
    }
  })
$chkAuto.Checked = Test-AutoStart

# Run once at start: tell the user about missing installation files and clean legacy text logs of every profile.
function Invoke-StartupSelfCheck {
  $script:installIssue = ''; $script:legacyCleaned = 0
  $iss = @(Get-TrayInstallIssues $PSScriptRoot)
  if ($iss.Count -gt 0) {
    $script:installIssue = "설치 파일 누락: $($iss -join ', ') - 관리자 PowerShell에서 'openconnectsg upgrade --force' 를 실행하세요."
    try { $tray.ShowBalloonTip(6000, 'OpenConnectSg', $script:installIssue, 'Warning') } catch { }
  }
  if ($isAdmin -and (Test-Path -LiteralPath $root)) {
    foreach ($d in @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue)) {
      if (@(Clear-LegacyLogs $d.FullName).Count -gt 0) { $script:legacyCleaned++ }
    }
  }
}

try { Invoke-StartupSelfCheck } catch { }
if ($Hidden) {
  # Build state without showing the window
  $timer.Start(); $showTimer.Start(); Update-All -Force
  [System.Windows.Forms.Application]::Run()
} else {
  [System.Windows.Forms.Application]::Run($form)
}
