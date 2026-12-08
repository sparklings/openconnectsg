#Requires -Version 5.1
# Bookmark launcher engine (#8, FR-03/FR-05): tunnel state, auto connect, single-tunnel confirm, reachability, client start.
# All side effects (UAC connect, TCP check, process start, prompts) go through replaceable dependencies.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'helpers\OcsTestHelper.ps1')
. (Join-Path (Get-OcsRepoRoot) 'src\openconnectsg-bookmarks.ps1')

function New-Prof($name, $status, $server = 'gw.example.com:443', $alias = '') {
  [pscustomobject]@{ Index = 1; Name = $name; Alias = $alias; Status = $status; Server = $server; IsDefault = $false }
}

# Runs Do-BookmarkOpen with recording fake dependencies. $States: tunnel states returned by successive GetTunnelState calls
# (the last one repeats). Returns Rc, Text and the list of calls made.
function Invoke-Open {
  param($Bookmark, $Profiles, [hashtable]$Switches = @{}, [string[]]$States = @('Connected'), [bool]$Admin = $true,
        [int]$ConnectCode = 0, [bool]$PortOpen = $true, [bool]$Answer = $true, [bool]$LaunchThrows = $false)
  $ctx = @{ Calls = (New-Object System.Collections.ArrayList); N = 0; States = $States; Admin = $Admin; ConnectCode = $ConnectCode; PortOpen = $PortOpen; Answer = $Answer; LaunchThrows = $LaunchThrows; Profiles = $Profiles }
  $deps = @{
    IsAdmin        = { $ctx.Admin }.GetNewClosure()
    GetProfiles    = { $ctx.Profiles }.GetNewClosure()
    GetTunnelState = { param($p) $i = [Math]::Min($ctx.N, $ctx.States.Count - 1); $ctx.N++; $ctx.States[$i] }.GetNewClosure()
    Connect        = { param($name, $admin) [void]$ctx.Calls.Add("connect:${name}:$admin"); $ctx.ConnectCode }.GetNewClosure()
    TestPort       = { param($h, $port) [void]$ctx.Calls.Add("port:${h}:$port"); $ctx.PortOpen }.GetNewClosure()
    Launch         = { param($plan) [void]$ctx.Calls.Add("launch:$($plan.Display)"); if ($ctx.LaunchThrows) { throw 'boom' } }.GetNewClosure()
    Confirm        = { param($q) [void]$ctx.Calls.Add('confirm'); $ctx.Answer }.GetNewClosure()
    Sleep          = { param($ms) [void]$ctx.Calls.Add('sleep') }.GetNewClosure()
  }
  $all = @(& { Do-BookmarkOpen $Bookmark $Profiles $Switches $deps } *>&1)
  $rc = @($all | Where-Object { $_ -is [int] }) | Select-Object -Last 1
  return [pscustomobject]@{ Rc = $rc; Text = ($all | Where-Object { $_ -isnot [int] } | Out-String); Calls = @($ctx.Calls) }
}

function New-Bm($o = @{}) {
  $h = @{ name = 'Web'; host = 'srv.internal'; protocol = 'ssh'; vpnProfile = 'seoul-dc'; user = 'ops'; connectTimeout = 3 }
  foreach ($k in $o.Keys) { $h[$k] = $o[$k] }
  return (ConvertTo-BookmarkRecord $h)
}

Describe 'Get-ProfileTunnelState' {
  It 'a stopped service is Disconnected and a pending one Connecting' {
    Get-ProfileTunnelState (New-Prof 'a' 'Stopped') @() | Should Be 'Disconnected'
    Get-ProfileTunnelState (New-Prof 'a' 'N/A') @() | Should Be 'Disconnected'
    Get-ProfileTunnelState (New-Prof 'a' 'StartPending') @() | Should Be 'Connecting'
  }
  It 'Running without a tunnel adapter is Connecting' {
    Get-ProfileTunnelState (New-Prof 'a' 'Running') @() | Should Be 'Connecting'
    Get-ProfileTunnelState (New-Prof 'a' 'Running') @('other.host', 'third.host') | Should Be 'Connecting'
  }
  It 'Running with the adapter named after the gateway is Connected' {
    Get-ProfileTunnelState (New-Prof 'a' 'Running' 'gw.example.com:443') @('gw.example.com') | Should Be 'Connected'
    Get-ProfileTunnelState (New-Prof 'a' 'Running' 'gw.example.com') @('gw.example.com 2') | Should Be 'Connected'
  }
  It 'falls back to the only tunnel adapter that is up' {
    Get-ProfileTunnelState (New-Prof 'a' 'Running' 'gw.example.com:443') @('renamed') | Should Be 'Connected'
  }
}

Describe 'Test-TcpPort' {
  It 'is true for a listening port and false for a closed one' {
    $l = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
    $l.Start()
    $port = $l.LocalEndpoint.Port
    try { Test-TcpPort '127.0.0.1' $port 2000 | Should Be $true } finally { $l.Stop() }
    Test-TcpPort '127.0.0.1' $port 1000 | Should Be $false
  }
}

Describe 'Start-BookmarkClient' {
  It 'opens URLs through the shell and processes with an argument string' {
    Mock Start-Process {}
    Start-BookmarkClient (Get-BookmarkLaunchPlan (New-Bm @{ protocol = 'https'; host = 'wiki.corp' }))
    Assert-MockCalled Start-Process -Times 1 -ParameterFilter { $FilePath -eq 'explorer.exe' -and $ArgumentList -eq 'https://wiki.corp' }
    Start-BookmarkClient (Get-BookmarkLaunchPlan (New-Bm @{ protocol = 'rdp'; host = '10.0.0.9' }))
    Assert-MockCalled Start-Process -Times 1 -ParameterFilter { $FilePath -eq 'mstsc.exe' -and $ArgumentList -eq '/v:10.0.0.9:3389' }
  }
}

Describe 'Invoke-BookmarkVpnConnect' {
  It 'as administrator runs Do-Connect in-process and returns its exit code' {
    function Get-Profiles { @((New-Prof 'p1' 'Stopped')) }
    function Do-Connect { param($profiles, $token, [bool]$debugMode) $script:lastToken = $token; return 3 }
    Invoke-BookmarkVpnConnect 'p1' $true | Should Be 3
    $script:lastToken | Should Be 'p1'
  }
  It 'as a normal user elevates only the connect step (hidden, waits for it)' {
    Mock Start-Process { [pscustomobject]@{ ExitCode = 0 } }
    Invoke-BookmarkVpnConnect 'p1' $false | Should Be 0
    Assert-MockCalled Start-Process -Times 1 -ParameterFilter { $Verb -eq 'RunAs' -and $WindowStyle -eq 'Hidden' -and $Wait -and $ArgumentList -match 'openconnectsg\.ps1" connect "p1"' }
  }
  It 'reports a cancelled UAC prompt' {
    Mock Start-Process { throw 'The operation was canceled by the user.' }
    { Invoke-BookmarkVpnConnect 'p1' $false } | Should Throw 'Elevation was cancelled or failed'
  }
}

Describe 'Do-BookmarkOpen' {
  $seoul = New-Prof 'seoul-dc' 'Stopped'
  $other = New-Prof 'corp-vpn' 'Running' 'corp.example.com:443'

  It 'already connected: no connect, reachability check, then launch (exit 0)' {
    $r = Invoke-Open (New-Bm) @((New-Prof 'seoul-dc' 'Running')) @{} @('Connected')
    $r.Rc | Should Be 0
    $r.Calls[0] | Should Be 'port:srv.internal:22'
    @($r.Calls | Where-Object { $_ -like 'launch:*' }).Count | Should Be 1
    @($r.Calls | Where-Object { $_ -like 'connect:*' }).Count | Should Be 0
    $r.Text | Should Match 'already connected'
  }

  It 'disconnected + autoConnect: connects (admin), waits until Connected, then checks and launches' {
    $r = Invoke-Open (New-Bm) @($seoul) @{} @('Disconnected', 'Connecting', 'Connected')
    $r.Rc | Should Be 0
    $r.Calls[0] | Should Be 'connect:seoul-dc:True'
    @($r.Calls | Where-Object { $_ -eq 'sleep' }).Count | Should Be 1
    @($r.Calls | Where-Object { $_ -like 'launch:*' }).Count | Should Be 1
    $r.Text | Should Match 'tunnel is up'
  }

  It 'a non-admin session passes admin=False to the connect step (UAC path)' {
    $r = Invoke-Open (New-Bm) @($seoul) @{} @('Disconnected', 'Connected') $false
    $r.Rc | Should Be 0
    $r.Calls[0] | Should Be 'connect:seoul-dc:False'
    $r.Text | Should Match 'UAC'
  }

  It 'a service that is already starting is waited for, not connected again' {
    $r = Invoke-Open (New-Bm) @((New-Prof 'seoul-dc' 'StartPending')) @{} @('Connecting', 'Connecting', 'Connected')
    $r.Rc | Should Be 0
    @($r.Calls | Where-Object { $_ -like 'connect:*' }).Count | Should Be 0
    @($r.Calls | Where-Object { $_ -eq 'sleep' }).Count | Should Be 1
  }

  It '--no-connect stops with exit 1 when the VPN is down (nothing connected or launched)' {
    $r = Invoke-Open (New-Bm) @($seoul) @{ noConnect = $true } @('Disconnected')
    $r.Rc | Should Be 1
    $r.Calls.Count | Should Be 0
    $r.Text | Should Match '--no-connect'
  }

  It 'autoConnect=false behaves like --no-connect when the VPN is down, but still launches when it is up' {
    $bm = New-Bm @{ autoConnect = $false }
    (Invoke-Open $bm @($seoul) @{} @('Disconnected')).Rc | Should Be 1
    $up = Invoke-Open $bm @((New-Prof 'seoul-dc' 'Running')) @{} @('Connected')
    $up.Rc | Should Be 0
    @($up.Calls | Where-Object { $_ -like 'launch:*' }).Count | Should Be 1
  }

  It 'single-tunnel policy: asks before switching; refusing keeps the other tunnel and exits 1' {
    $r = Invoke-Open (New-Bm) @($seoul, $other) @{} @('Disconnected') $true 0 $true $false
    $r.Rc | Should Be 1
    ($r.Calls -contains 'confirm') | Should Be $true
    @($r.Calls | Where-Object { $_ -like 'connect:*' }).Count | Should Be 0
    $r.Text | Should Match 'corp-vpn'
  }

  It 'single-tunnel policy: accepting (or --yes) switches the tunnel' {
    $a = Invoke-Open (New-Bm) @($seoul, $other) @{} @('Disconnected', 'Connected') $true 0 $true $true
    $a.Rc | Should Be 0
    ($a.Calls -contains 'confirm') | Should Be $true
    $y = Invoke-Open (New-Bm) @($seoul, $other) @{ yes = $true } @('Disconnected', 'Connected')
    $y.Rc | Should Be 0
    ($y.Calls -contains 'confirm') | Should Be $false
    ($y.Calls -contains 'connect:seoul-dc:True') | Should Be $true
  }

  It 'a failed connect (non-zero exit) stops before the reachability check and launch' {
    $r = Invoke-Open (New-Bm) @($seoul) @{} @('Disconnected') $true 1
    $r.Rc | Should Be 1
    @($r.Calls | Where-Object { $_ -like 'port:*' -or $_ -like 'launch:*' }).Count | Should Be 0
    $r.Text | Should Match 'openconnectsg logs'
  }

  It 'a tunnel that never comes up times out after connectTimeout polls with a diagnosis' {
    $r = Invoke-Open (New-Bm @{ connectTimeout = 4 }) @($seoul) @{} @('Disconnected', 'Connecting')
    $r.Rc | Should Be 1
    @($r.Calls | Where-Object { $_ -eq 'sleep' }).Count | Should Be 4
    @($r.Calls | Where-Object { $_ -like 'launch:*' }).Count | Should Be 0
    $r.Text | Should Match 'did not reach the Connected state within 4s'
  }

  It 'an unreachable host after the VPN is up gives a diagnosis and does not launch; --no-check skips the test' {
    $r = Invoke-Open (New-Bm) @((New-Prof 'seoul-dc' 'Running')) @{} @('Connected') $true 0 $false
    $r.Rc | Should Be 1
    $r.Text | Should Match 'Cannot reach srv.internal:22'
    @($r.Calls | Where-Object { $_ -like 'launch:*' }).Count | Should Be 0
    $n = Invoke-Open (New-Bm) @((New-Prof 'seoul-dc' 'Running')) @{ noCheck = $true } @('Connected') $true 0 $false
    $n.Rc | Should Be 0
    @($n.Calls | Where-Object { $_ -like 'port:*' }).Count | Should Be 0
  }

  It 'checks the protocol port that will actually be used (https default 443, rdp 3389)' {
    ((Invoke-Open (New-Bm @{ protocol = 'https'; user = '' }) @((New-Prof 'seoul-dc' 'Running'))).Calls -contains 'port:srv.internal:443') | Should Be $true
    ((Invoke-Open (New-Bm @{ protocol = 'rdp'; user = '' }) @((New-Prof 'seoul-dc' 'Running'))).Calls -contains 'port:srv.internal:3389') | Should Be $true
  }

  It 'a client that cannot be started is reported (exit 1)' {
    $r = Invoke-Open (New-Bm) @((New-Prof 'seoul-dc' 'Running')) @{} @('Connected') $true 0 $true $true $true
    $r.Rc | Should Be 1
    $r.Text | Should Match 'Could not start the client: boom'
  }

  It '--dry-run changes nothing and describes the steps' {
    $down = Invoke-Open (New-Bm) @($seoul, $other) @{ dryRun = $true } @('Disconnected')
    $down.Rc | Should Be 0
    $down.Calls.Count | Should Be 0
    $down.Text | Should Match "Connect VPN 'seoul-dc'"
    $down.Text | Should Match "single-tunnel: 'corp-vpn'"
    $down.Text | Should Match 'Dry run'
    $stop = Invoke-Open (New-Bm) @($seoul) @{ dryRun = $true; noConnect = $true } @('Disconnected')
    $stop.Text | Should Match 'would stop here'
    $up = Invoke-Open (New-Bm) @((New-Prof 'seoul-dc' 'Running')) @{ dryRun = $true; noCheck = $true } @('Connected')
    $up.Text | Should Match 'already connected - skip'
    $up.Text | Should Match 'skipped \(--no-check\)'
    $up.Calls.Count | Should Be 0
  }

  It 'throws when the mapped VPN profile is not registered' {
    { Invoke-Open (New-Bm @{ vpnProfile = 'gone' }) @($seoul) } | Should Throw 'not registered'
  }
}
