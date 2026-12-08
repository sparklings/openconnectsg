#Requires -Version 5.1
<#
.SYNOPSIS
  openconnectsg - Unified CLI tool for OpenConnect VPN profile management and service orchestration.
.DESCRIPTION
  Entry point syntax: `openconnectsg <verb> [arguments]`.
  Provides end-to-end profile lifecycle management, DPAPI-backed daemon execution,
  and single-tunnel enforcement on Windows systems.
.NOTES
  Save encoding: UTF-8 with BOM, CRLF line endings.
  Exit codes: 0 Success, 1 Runtime error, 2 Usage error.
#>
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8
$script:Version = '1.2.2'

$programFiles = if ([string]::IsNullOrWhiteSpace($env:ProgramFiles)) { 'C:\Program Files' } else { $env:ProgramFiles }
$ocRoot       = Join-Path $programFiles 'OpenConnect'
$root         = Join-Path $ocRoot 'profiles'
$nssmDir      = Join-Path $programFiles 'nssm'
$nssm         = Join-Path $nssmDir 'nssm.exe'
$binDir       = Join-Path $ocRoot 'bin'
$defaultFile  = Join-Path $root 'default.txt'

# --- Windows Event Log (EVTX) infrastructure ---------------------------------
$script:EventSource = 'OpenConnectSg'

function Register-OcsEventInfra {
  # Register the Application-log event source and the Event Viewer Custom View (idempotent).
  try {
    if (-not [System.Diagnostics.EventLog]::SourceExists($script:EventSource)) {
      [System.Diagnostics.EventLog]::CreateEventSource($script:EventSource, 'Application')
    }
  } catch {}
  try {
    $viewDir = Join-Path $env:ProgramData 'Microsoft\Event Viewer\Views'
    if (-not (Test-Path $viewDir)) { New-Item -ItemType Directory -Path $viewDir -Force | Out-Null }
    $xml = @'
<ViewerConfig>
  <QueryConfig>
    <QueryParams><UserQuery /></QueryParams>
    <QueryNode>
      <Name>OpenConnectSg</Name>
      <Description>OpenConnectSg VPN service events</Description>
      <QueryList>
        <Query Id="0" Path="Application">
          <Select Path="Application">*[System[Provider[@Name='OpenConnectSg']]]</Select>
        </Query>
      </QueryList>
    </QueryNode>
  </QueryConfig>
</ViewerConfig>
'@
    [System.IO.File]::WriteAllText((Join-Path $viewDir 'OpenConnectSg.xml'), $xml, (New-Object System.Text.UTF8Encoding($false)))
  } catch {}
}

function Unregister-OcsEventInfra {
  try { if ([System.Diagnostics.EventLog]::SourceExists($script:EventSource)) { [System.Diagnostics.EventLog]::DeleteEventSource($script:EventSource) } } catch {}
  try {
    $view = Join-Path $env:ProgramData 'Microsoft\Event Viewer\Views\OpenConnectSg.xml'
    if (Test-Path $view) { Remove-Item $view -Force -ErrorAction SilentlyContinue }
  } catch {}
}

function Write-OcsEvent {
  # EventID taxonomy: 1000-1002 service, 2000-2002 tunnel, 3000-3002 warning, 4000-4003 error, 5000-5001 admin
  param([int]$Id, [ValidateSet('Information','Warning','Error')][string]$Level = 'Information', [string]$ProfileName = '', [string]$Message = '')
  try {
    $body = "Profile: $ProfileName`r`n$Message"
    Write-EventLog -LogName Application -Source $script:EventSource -EventId $Id -EntryType $Level -Message $body -ErrorAction Stop
  } catch {}
}

function Get-OcsEvents {
  param([string]$ProfileName, [int]$Max = 15, $Since, [int[]]$Levels)
  try {
    $f = @{ LogName = 'Application'; ProviderName = $script:EventSource }
    if ($Since) { $f.StartTime = [datetime]$Since }
    if ($Levels) { $f.Level = $Levels }
    $ev = @(Get-WinEvent -FilterHashtable $f -MaxEvents 1000 -ErrorAction SilentlyContinue)
    if ($ProfileName) {
      $rx = '(?m)^Profile:\s*' + [regex]::Escape($ProfileName) + '\s*$'
      $ev = @($ev | Where-Object { $_.Message -match $rx })
    }
    return @($ev | Select-Object -First $Max)
  } catch { return @() }
}

function Get-OcsEventDetail {
  param($Event)
  $lines = @(($Event.Message -split "`r?`n") | Where-Object { $_ -and $_ -notmatch '^(Profile|Server):' })
  return ($lines -join ' ')
}

function Get-OcsRecentIssues {
  # Warnings/errors since the latest service start (EventID 1000) for a profile.
  param([string]$ProfileName)
  $ev = @(Get-OcsEvents -ProfileName $ProfileName -Max 200)
  for ($i = 0; $i -lt $ev.Count; $i++) {
    if ($ev[$i].Id -eq 1000) { $ev = @($ev[0..$i]); break }
  }
  return @($ev | Where-Object { $_.Level -in 2, 3 } | Select-Object -First 3)
}

function Invoke-LogMigration {
  # Remove legacy text-log configuration (NSSM AppStdout/AppStderr) and logs\ directory. Idempotent.
  param([string]$ServiceName)
  if ([string]::IsNullOrWhiteSpace($ServiceName)) { return }
  try {
    $base = "HKLM:\SYSTEM\CurrentControlSet\Services\$ServiceName\Parameters"
    if (Test-Path $base) {
      foreach ($n in 'AppStdout','AppStderr','AppRotateFiles','AppRotateBytes') {
        Remove-ItemProperty -Path $base -Name $n -ErrorAction SilentlyContinue
      }
    }
  } catch {}
  try {
    $ld = Join-Path (Join-Path $root $ServiceName) 'logs'
    if (Test-Path $ld) { Remove-Item $ld -Recurse -Force -ErrorAction SilentlyContinue }
  } catch {}
}

function Show-Banner {
  param([string]$SubTitle = "Windows Background Daemon & DPAPI Automation Wrapper")
  Write-Host ""
  Write-Host '   ____                   ______                            __  _____      ' -ForegroundColor Cyan
  Write-Host '  / __ \____  ___  ____  / ____/___  ____  ____  ___  _____/ /_/ ___/____ _' -ForegroundColor Cyan
  Write-Host ' / / / / __ \/ _ \/ __ \/ /   / __ \/ __ \/ __ \/ _ \/ ___/ __/\__ \/ __ `/' -ForegroundColor Cyan
  Write-Host '/ /_/ / /_/ /  __/ / / / /___/ /_/ / / / / / / /  __/ /__/ /_ ___/ / /_/ / ' -ForegroundColor Cyan
  Write-Host '\____/ .___/\___/_/ /_/\____/\____/_/ /_/_/ /_/\___/\___/\__//____/\__, /  ' -ForegroundColor Cyan
  Write-Host '    /_/                                                           /____/   ' -ForegroundColor Cyan
  # The rules follow the title length, so a long subtitle / version never sticks out past the "="
  $title = "  OpenConnectSg :: $SubTitle (v$script:Version)"
  $rule = ' ' + ('=' * [Math]::Max(78, $title.Length))
  Write-Host $rule -ForegroundColor DarkGray
  Write-Host $title -ForegroundColor White
  Write-Host $rule -ForegroundColor DarkGray
  Write-Host ""
}

# Files every complete installation has next to openconnectsg.ps1. Returns the missing ones (empty = complete).
# An upgrade started by an OLDER version only copies the files that version knew about, so new files can be missing afterwards.
function Get-InstallIssues {
  param([string]$BinDir)
  $need = @('openconnectsg.ps1', 'openconnectsg.cmd', 'init-openconnectsg.ps1', 'openconnectsg-tray.ps1', 'openconnectsg-bookmarks.ps1',
            'icons\ocsg-connected.ico', 'icons\ocsg-connecting.ico', 'icons\ocsg-disconnected.ico', 'icons\ocsg-error.ico')
  return @($need | Where-Object { -not (Test-Path -LiteralPath (Join-Path $BinDir $_)) })
}

function Show-Version {
  Show-Banner "System & Version Information"
  Write-Host "  Version       : openconnectsg $script:Version" -ForegroundColor Green
  Write-Host "  Binary Path   : $(Join-Path $ocRoot 'bin')" -ForegroundColor DarkCyan
  Write-Host "  Profiles Path : $root" -ForegroundColor DarkCyan
  Write-Host "  Repository    : https://github.com/sparklings/openconnectsg" -ForegroundColor DarkCyan
  Write-Host "  Documentation : https://github.com/sparklings/openconnectsg#readme" -ForegroundColor DarkCyan
  $issues = @(Get-InstallIssues $PSScriptRoot)
  if ($issues.Count -eq 0) { Write-Host "  Install check : OK (all files present)" -ForegroundColor Green }
  else {
    Write-Host "  Install check : INCOMPLETE - missing: $($issues -join ', ')" -ForegroundColor Yellow
    Write-Host "                  Fix: run 'openconnectsg upgrade --force' in an administrator PowerShell." -ForegroundColor Yellow
  }
  Write-Host ""
}

function Get-Profiles {
  $list = @()
  if (-not (Test-Path $root)) { return $list }
  $defaultName = ''
  if (Test-Path $defaultFile) { $defaultName = (Get-Content $defaultFile -Raw).Trim() }
  $i = 0
  foreach ($d in (Get-ChildItem -Path $root -Directory | Sort-Object Name)) {
    $i++
    $name   = $d.Name
    $server = ''
    $proto  = 'anyconnect'
    $group  = ''
    $conf   = Join-Path $d.FullName 'openconnect.conf'
    if (Test-Path $conf) {
      $cLines = Get-Content $conf -ErrorAction SilentlyContinue
      $sLine = $cLines | Where-Object { $_ -match '^server=' } | Select-Object -First 1
      if ($sLine) { $server = ($sLine -replace '^server=', '').Trim() -replace '^https?://', '' }
      $pLine = $cLines | Where-Object { $_ -match '^protocol=' } | Select-Object -First 1
      if ($pLine) { $proto = ($pLine -replace '^protocol=', '').Trim() }
      $gLine = $cLines | Where-Object { $_ -match '^authgroup=' } | Select-Object -First 1
      if ($gLine) { $group = ($gLine -replace '^authgroup=', '').Trim() }
    }
    if (-not $group) {
      $gf = Join-Path $d.FullName 'group.txt'
      if (Test-Path $gf) { $group = (Get-Content $gf -Raw).Trim() }
    }
    $user = ''
    $uf = Join-Path $d.FullName 'user.txt'
    if (Test-Path $uf) { $user = (Get-Content $uf -Raw).Trim() }
    $alias = ''
    $lf = Join-Path $d.FullName 'label.txt'
    if (Test-Path $lf) { $alias = (Get-Content $lf -Raw).Trim() }
    $status = 'N/A'
    $s = Get-Service -Name $name -ErrorAction SilentlyContinue
    if ($s) { $status = [string]$s.Status }
    $list += [pscustomobject]@{
      Index     = $i
      Name      = $name
      User      = $user
      Server    = $server
      Protocol  = $proto
      Group     = $group
      Alias     = $alias
      Status    = $status
      IsDefault = ($name -eq $defaultName)
    }
  }
  return $list
}

function Show-List {
  param($profiles)
  if (@($profiles).Count -eq 0) {
    Write-Host ""
    Write-Host " ==============================================================================" -ForegroundColor DarkGray
    Write-Host "  OpenConnectSg :: Profiles" -ForegroundColor White
    Write-Host " ==============================================================================" -ForegroundColor DarkGray
    Write-Host "  No registered profiles found. Run: openconnectsg setup" -ForegroundColor Yellow
    Write-Host " ==============================================================================" -ForegroundColor DarkGray
    Write-Host ""
    return
  }
  Write-Host ""
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host "  OpenConnectSg :: Profiles" -ForegroundColor White
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host ('  {0,-3} {1,-3} {2,-14} {3,-24} {4,-10} {5,-8} {6}' -f '#', 'DEF', 'USER', 'SERVER', 'PROTO', 'ALIAS', 'STATUS') -ForegroundColor Cyan
  Write-Host " ------------------------------------------------------------------------------" -ForegroundColor DarkGray
  foreach ($p in $profiles) {
    $defMark = if ($p.IsDefault) { '*' } else { ' ' }
    $aliasStr = if ($p.Alias) { $p.Alias } else { '-' }
    $stColor = if ($p.Status -eq 'Running') { 'Green' } elseif ($p.Status -eq 'Stopped') { 'DarkGray' } else { 'Yellow' }
    $protoStr = if ($p.Protocol -eq 'fortinet') { 'fortinet' } elseif ($p.Protocol -eq 'anyconnect') { 'cisco' } else { $p.Protocol }
    Write-Host ('  {0,-3} {1,-3} {2,-14} {3,-24} {4,-10} {5,-8} ' -f $p.Index, $defMark, $p.User, $p.Server, $protoStr, $aliasStr) -NoNewline
    Write-Host $p.Status -ForegroundColor $stColor
  }
  Write-Host " ------------------------------------------------------------------------------" -ForegroundColor DarkGray
  if (Test-Path $defaultFile) {
    $defName = (Get-Content $defaultFile -Raw).Trim()
    Write-Host "  Default profile: $defName" -ForegroundColor DarkCyan
  }
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host ""
}

function Resolve-Profile {
  param($profiles, $token)
  if ([string]::IsNullOrWhiteSpace($token)) {
    # If no token given, fallback to default profile if present
    if (Test-Path $defaultFile) {
      $def = (Get-Content $defaultFile -Raw).Trim()
      $hit = @($profiles | Where-Object { $_.Name -eq $def })
      if ($hit.Count -eq 1) { return $hit[0] }
    }
    throw 'Please specify a profile. Syntax: openconnectsg connect <profile>'
  }
  if ($token -match '^\d+$') {
    $hit = @($profiles | Where-Object { $_.Index -eq [int]$token })
    if ($hit.Count -eq 0) { throw "Profile index out of range: $token" }
    return $hit[0]
  }
  # Exact match on alias
  $hit = @($profiles | Where-Object { $_.Alias -and $_.Alias -eq $token })
  if ($hit.Count -eq 1) { return $hit[0] }
  if ($hit.Count -gt 1) { throw ("Alias '{0}' is ambiguous across multiple profiles. Specify by index: {1}" -f $token, (($hit | ForEach-Object { $_.Index }) -join ', ')) }
  # Exact match on username
  $hit = @($profiles | Where-Object { $_.User -and $_.User -eq $token })
  if ($hit.Count -eq 1) { return $hit[0] }
  if ($hit.Count -gt 1) { throw ("User account '{0}' is ambiguous across multiple profiles. Specify by index: {1}" -f $token, (($hit | ForEach-Object { $_.Index }) -join ', ')) }
  # Substring match
  $pat = '*' + [System.Management.Automation.WildcardPattern]::Escape($token) + '*'
  $hit = @($profiles | Where-Object {
    ($_.Alias  -and $_.Alias  -like $pat) -or
    ($_.User   -and $_.User   -like $pat) -or
    ($_.Server -and $_.Server -like $pat) -or
    ($_.Name   -like $pat)
  })
  if ($hit.Count -eq 1) { return $hit[0] }
  if ($hit.Count -eq 0) { throw "No matching profile found: $token" }
  throw ("Multiple profiles match '{0}'. Please be more specific: {1}" -f $token, (($hit | ForEach-Object { $_.Name }) -join ', '))
}

$script:LastNssmError = $null

function Assert-Nssm {
  if (-not (Test-Path $nssm)) {
    throw "NSSM binary not found at $nssm. Please run 'openconnectsg setup' first."
  }
}

function Invoke-Nssm {
  param([string[]]$Argv)
  Assert-Nssm
  $prev = $ErrorActionPreference
  $ErrorActionPreference = 'SilentlyContinue'
  $script:LastNssmError = $null
  $out = & $nssm @Argv 2>&1
  $code = $LASTEXITCODE
  $ErrorActionPreference = $prev
  if ($code -ne 0 -and $out) {
    $script:LastNssmError = ($out | Out-String).Trim()
  }
  return $code
}

# Only the given profile's service auto-starts at boot; all others are set to Manual
# so that a reboot never brings up multiple tunnels at once.
function Set-AutoStartProfile {
  param([string]$Name)
  foreach ($s in @(Get-Service -Name 'openconnect_*' -ErrorAction SilentlyContinue)) {
    $want = if ($s.Name -eq $Name) { 'Automatic' } else { 'Manual' }
    try { Set-Service -Name $s.Name -StartupType $want -ErrorAction Stop } catch { }
  }
}

function Wait-ServiceStatus {
  param([string]$Name, [string]$Want, [int]$TimeoutSec = 15)
  for ($n = 0; $n -lt $TimeoutSec; $n++) {
    $s = Get-Service -Name $Name -ErrorAction SilentlyContinue
    if (-not $s) { return 'N/A' }
    if ([string]$s.Status -eq $Want) { return $Want }
    Start-Sleep -Seconds 1
  }
  $s = Get-Service -Name $Name -ErrorAction SilentlyContinue
  if ($s) { return [string]$s.Status } else { return 'N/A' }
}

function Test-IsAdmin {
  try {
    $id = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object System.Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
  } catch {
    return $false
  }
}

function Ensure-AdminPrivilege {
  param(
    [string]$ActionName,
    [string[]]$CommandArgs
  )
  if (Test-IsAdmin) { return }

  Write-Host ""
  Write-Host " [Elevation Required]" -ForegroundColor Yellow
  Write-Host "   Administrative privileges are required to $ActionName openconnectsg tunnels/services." -ForegroundColor White
  Write-Host "   Requesting elevation via User Account Control (UAC)..." -ForegroundColor DarkCyan

  $selfPath = $MyInvocation.MyCommand.Definition
  if ([string]::IsNullOrWhiteSpace($selfPath) -or -not (Test-Path $selfPath)) {
    $selfPath = Join-Path $binDir 'openconnectsg.ps1'
  }
  if (-not (Test-Path $selfPath)) {
    $selfPath = Join-Path $PSScriptRoot 'openconnectsg.ps1'
  }

  $escapedArgs = ($CommandArgs | ForEach-Object { if ($_ -match '\s') { "'$_'" } else { $_ } }) -join ' '
  $argStr = "-NoProfile -ExecutionPolicy Bypass -Command `"& '$selfPath' $escapedArgs; Write-Host ''; Read-Host 'Press Enter to close this window...'`""

  try {
    $p = Start-Process powershell.exe -Verb RunAs -ArgumentList $argStr -PassThru
    Write-Host "   UAC prompt initiated (Process ID: $($p.Id)). Please approve to continue." -ForegroundColor DarkCyan
    Write-Host ""
    $p.WaitForExit()
    exit $p.ExitCode
  } catch {
    try {
      $sh = New-Object -ComObject Shell.Application
      $sh.ShellExecute("powershell.exe", $argStr, "", "runas", 1)
      Write-Host "   UAC prompt initiated via ShellExecute. Please approve to continue." -ForegroundColor DarkCyan
      Write-Host ""
      exit 0
    } catch {
      throw "Administrative privileges are required for '$ActionName'. Please run openconnectsg from an elevated Administrator PowerShell console."
    }
  }
}

function Stop-TunnelProcess {
  param([string]$ServiceName)
  [void](Invoke-Nssm @('stop', $ServiceName))
  $final = Wait-ServiceStatus $ServiceName 'Stopped' 15

  # Terminate any lingering openconnect.exe processes associated with this profile
  $pDir = Join-Path $root $ServiceName
  $confPath = Join-Path $pDir 'openconnect.conf'
  try {
    $procs = Get-CimInstance Win32_Process -Filter "Name = 'openconnect.exe'" -ErrorAction SilentlyContinue
    foreach ($p in $procs) {
      if ($p.CommandLine -and ($p.CommandLine -like "*$confPath*" -or $p.CommandLine -like "*$ServiceName*")) {
        Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
      }
    }
  } catch {}

  # Clean up any stale Wintun devices in error state
  try {
    Get-PnpDevice -Class Net -ErrorAction SilentlyContinue | Where-Object {
      $_.InstanceId -like "*WINTUN*" -and ($_.Status -ne 'OK' -or $_.Problem -ne 'CM_PROB_NONE')
    } | ForEach-Object {
      & pnputil /remove-device $_.InstanceId 2>&1 | Out-Null
    }
  } catch {}

  if ($final -eq 'Stopped') {
    Write-OcsEvent -Id 2002 -ProfileName $ServiceName -Message 'VPN tunnel disconnected (service stopped).'
    $hbPath = Join-Path $pDir 'heartbeat.status'
    if (Test-Path $hbPath) { try { Set-Content -Path $hbPath -Value "LastReceived=$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')`r`nCount=0`r`nStatus=STOPPED`r`n" -Force } catch {} }
  }

  return ($final -eq 'Stopped')
}

function Do-Connect {
  param($profiles, $token, [bool]$debugMode = $false)
  $callArgs = @('connect')
  if (-not [string]::IsNullOrWhiteSpace($token)) { $callArgs += $token }
  if ($debugMode) { $callArgs += '--debug' }
  Ensure-AdminPrivilege 'connect' $callArgs

  $t = Resolve-Profile $profiles $token
  Register-OcsEventInfra
  Invoke-LogMigration $t.Name
  $profConf = Join-Path (Join-Path $root $t.Name) 'openconnect.conf'
  if (Test-Path $profConf) {
    try {
      $cLines = @(Get-Content $profConf -ErrorAction SilentlyContinue | Where-Object { $_ -notmatch '^interface=' -and $_ -notmatch '^force-dpd=' })
      $isFortinet = $cLines | Where-Object { $_ -match '^protocol=fortinet' }
      if ($isFortinet -and -not ($cLines | Where-Object { $_ -match '^no-dtls' })) {
        $cLines += "no-dtls"
      }
      Set-Content -Path $profConf -Value $cLines -Encoding ascii
    } catch {}
  }

  Write-Host ""
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host "  OpenConnectSg :: Connect" -ForegroundColor White
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host ""

  # Single active connection policy: disconnect any other active tunnels
  $otherRunning = @($profiles | Where-Object { $_.Name -ne $t.Name -and $_.Status -eq 'Running' })
  if ($otherRunning.Count -gt 0) {
    Write-Host " [1/2] Enforcing single-tunnel policy..." -ForegroundColor Cyan
    foreach ($p in $otherRunning) {
      Write-Host "   Disconnecting other active session: $($p.Name)..." -ForegroundColor Gray
      [void](Stop-TunnelProcess $p.Name)
    }
    Write-Host "   Conflicting sessions closed." -ForegroundColor Green
    Write-Host ""
  }

  $cur = Get-Service -Name $t.Name -ErrorAction SilentlyContinue
  if ($debugMode) {
    # On-demand debug mode: run openconnect in this console, stream raw output, write no files.
    if ($cur -and [string]$cur.Status -ne 'Stopped') { [void](Stop-TunnelProcess $t.Name) }
    Write-Host " [Debug] Raw openconnect stream for '$($t.Name)' (Ctrl+C to stop). No log files are written." -ForegroundColor Yellow
    Write-Host ""
    Do-ServiceRun $t.Name -DebugConsole
    return 0
  }
  if ($cur -and [string]$cur.Status -eq 'Running') {
    Write-Host " Already connected: $($t.Name)" -ForegroundColor Yellow
    Write-Host ""
    Write-Host " ==============================================================================" -ForegroundColor DarkGray
    Write-Host "  Status: Running" -ForegroundColor Green
    Write-Host " ==============================================================================" -ForegroundColor DarkGray
    Write-Host ""
    return 0
  }

  Write-Host " [2/2] Starting service..." -ForegroundColor Cyan
  Write-Host "   Target Service : $($t.Name)" -ForegroundColor White
  if ($cur -and [string]$cur.Status -ne 'Stopped' -and [string]$cur.Status -ne 'Running') {
    Write-Host "   Resetting previous session state ($($cur.Status))..." -ForegroundColor Gray
    [void](Stop-TunnelProcess $t.Name)
    [void](Wait-ServiceStatus $t.Name 'Stopped' 10)
  }

  $attemptStart = (Get-Date).AddSeconds(-2)
  [void](Invoke-Nssm @('start', $t.Name))
  Set-Content $defaultFile $t.Name -NoNewline -Encoding ascii
  Set-AutoStartProfile $t.Name

  Write-Host "   Waiting for running status..." -ForegroundColor Gray
  $final = Wait-ServiceStatus $t.Name 'Running' 15
  if ($final -ne 'Running') {
    Start-Sleep -Milliseconds 800
    $evs = @(Get-OcsEvents -ProfileName $t.Name -Max 20 -Since $attemptStart)
    $combined = (@($evs | Sort-Object TimeCreated | ForEach-Object { Get-OcsEventDetail $_ }) -join "`n")

    Write-Host ""
    Write-Host " ==============================================================================" -ForegroundColor DarkGray
    Write-Host "  OpenConnectSg :: Connection Error" -ForegroundColor Red
    Write-Host " ==============================================================================" -ForegroundColor DarkGray
    Write-Host ""
    Write-Host " [Failure Reason]" -ForegroundColor Cyan
    if ($combined -match 'sslvpn_login_permission_denied|Permission denied') {
      Write-Host "   Authentication failed: VPN server returned 'Permission denied'." -ForegroundColor Yellow
      Write-Host "   Server message: sslvpn_login_permission_denied" -ForegroundColor Gray
      Write-Host ""
      Write-Host " [Possible Causes]" -ForegroundColor Cyan
      Write-Host "   - Server-side account authorization policy or user group restriction" -ForegroundColor White
      Write-Host "   - Invalid or expired credentials" -ForegroundColor White
    } elseif ($combined -match 'Too many bad login attempts') {
      Write-Host "   Authentication blocked: Too many bad login attempts." -ForegroundColor Yellow
      Write-Host ""
      Write-Host " [Possible Causes]" -ForegroundColor Cyan
      Write-Host "   - Temporary lock by firewall security policy. Wait a few minutes." -ForegroundColor White
    } elseif ($combined -match 'Failed to complete authentication|fgetws') {
      Write-Host "   Authentication failed: VPN server rejected credentials." -ForegroundColor Yellow
      Write-Host ""
      Write-Host " [Possible Causes]" -ForegroundColor Cyan
      Write-Host "   - Invalid password or prompt timeout." -ForegroundColor White
    } else {
      Write-Host "   Service failed to reach Running state (Current: $final)" -ForegroundColor Yellow
      if ($script:LastNssmError) {
        Write-Host "   Service error: $script:LastNssmError" -ForegroundColor Red
      }
      if (-not [string]::IsNullOrWhiteSpace($combined.Trim())) {
        Write-Host "   $($combined.Trim())" -ForegroundColor Gray
      }
    }
    Write-Host ""
    Write-Host " [Event Log]" -ForegroundColor Cyan
    Write-Host "   openconnectsg logs $($t.Name)        (recent events)" -ForegroundColor DarkCyan
    Write-Host "   openconnectsg logs --gui            (Windows Event Viewer)" -ForegroundColor DarkCyan
    Write-Host "   openconnectsg connect $($t.Name) --debug   (raw stream)" -ForegroundColor DarkCyan
    Write-Host ""
    Write-Host " ==============================================================================" -ForegroundColor DarkGray
    Write-Host ""
    return 1
  }

  Write-Host "   Service reached Running status." -ForegroundColor Green
  Write-Host ""
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host "  Status: Running" -ForegroundColor Green
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host ""
  return 0
}

function Do-Disconnect {
  param($profiles, $token)
  $callArgs = @('disconnect')
  if (-not [string]::IsNullOrWhiteSpace($token)) { $callArgs += $token }
  Ensure-AdminPrivilege 'disconnect' $callArgs

  Write-Host ""
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host "  OpenConnectSg :: Disconnect" -ForegroundColor White
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host ""

  if ([string]::IsNullOrWhiteSpace($token) -or $token -eq 'all') {
    $rc = 0
    $runningProfiles = @($profiles | Where-Object { $_.Status -eq 'Running' })
    if ($runningProfiles.Count -eq 0) {
      Write-Host "  No active tunnels are currently running." -ForegroundColor DarkGray
    } else {
      Write-Host " Stopping active tunnels:" -ForegroundColor Cyan
      foreach ($p in $runningProfiles) {
        Write-Host "   - $($p.Name) ... " -NoNewline
        $stopped = Stop-TunnelProcess $p.Name
        if (-not $stopped) {
          Write-Host "Failed to stop." -ForegroundColor Yellow
          if ($script:LastNssmError) {
            Write-Host "     Reason: $script:LastNssmError" -ForegroundColor Red
          }
          $rc = 1
        } else {
          Write-Host "Stopped." -ForegroundColor Green
        }
      }
    }
    Write-Host ""
    Write-Host " ==============================================================================" -ForegroundColor DarkGray
    if ($rc -eq 0) {
      Write-Host "  Status: Disconnected" -ForegroundColor Green
    } else {
      Write-Host "  Status: Failed to Disconnect" -ForegroundColor Red
    }
    Write-Host " ==============================================================================" -ForegroundColor DarkGray
    Write-Host ""
    return $rc
  }

  $t = Resolve-Profile $profiles $token
  Write-Host " Stopping tunnel:" -ForegroundColor Cyan
  Write-Host "   - $($t.Name) ... " -NoNewline
  $stopped = Stop-TunnelProcess $t.Name
  if (-not $stopped) {
    $cur = Get-Service -Name $t.Name -ErrorAction SilentlyContinue
    $st = if ($cur) { $cur.Status } else { 'Unknown' }
    Write-Host "Failed (Current: $st)" -ForegroundColor Yellow
    if ($script:LastNssmError) {
      Write-Host "     Reason: $script:LastNssmError" -ForegroundColor Red
    }
    Write-Host ""
    Write-Host " ==============================================================================" -ForegroundColor DarkGray
    Write-Host "  Warning: Service did not stop gracefully." -ForegroundColor Yellow
    Write-Host "  Status: Failed to Disconnect" -ForegroundColor Red
    Write-Host " ==============================================================================" -ForegroundColor DarkGray
    Write-Host ""
    return 1
  }

  Write-Host "Stopped." -ForegroundColor Green
  Write-Host ""
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host "  Status: Disconnected" -ForegroundColor Green
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host ""
  return 0
}

function Do-Status {
  param($profiles, $token)
  if ([string]::IsNullOrWhiteSpace($token)) {
    if (Test-Path $defaultFile) {
      $def = (Get-Content $defaultFile -Raw).Trim()
      $hit = @($profiles | Where-Object { $_.Name -eq $def })
      if ($hit.Count -eq 1) { $token = $hit[0].Name }
    }
    if ([string]::IsNullOrWhiteSpace($token)) {
      $running = @($profiles | Where-Object { $_.Status -eq 'Running' })
      if ($running.Count -eq 1) { $token = $running[0].Name }
    }
  }

  if ([string]::IsNullOrWhiteSpace($token)) {
    Show-List $profiles
    return 0
  }

  $t = Resolve-Profile $profiles $token
  $s = Get-Service -Name $t.Name -ErrorAction SilentlyContinue
  $status = if ($s) { [string]$s.Status } else { 'N/A' }

  Write-Host ""
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host "  OpenConnectSg :: Profile Status" -ForegroundColor White
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host ""
  Write-Host " [Profile Details]" -ForegroundColor Cyan
  Write-Host "   Name       : $($t.Name)" -ForegroundColor White
  Write-Host "   Index      : $($t.Index)" -ForegroundColor White
  Write-Host "   Alias      : $(if ($t.Alias) { $t.Alias } else { '(none)' })" -ForegroundColor White
  Write-Host "   User       : $($t.User)" -ForegroundColor White
  $protoDisp = if ($t.Protocol -eq 'anyconnect') { 'cisco (anyconnect)' } elseif ($t.Protocol -eq 'fortinet') { 'fortinet' } else { $t.Protocol }
  Write-Host "   Protocol   : $protoDisp" -ForegroundColor White
  if ($t.Group) {
    Write-Host "   AuthGroup  : $($t.Group)" -ForegroundColor White
  }
  Write-Host "   Server     : $($t.Server)" -ForegroundColor White
  Write-Host "   Status     : $status" -ForegroundColor $(if ($status -eq 'Running') { 'Green' } else { 'DarkGray' })
  Write-Host "   Default    : $(if ($t.IsDefault) { 'Yes' } else { 'No' })" -ForegroundColor White

  $profDir = Join-Path $root $t.Name
  $hbFile = Join-Path $profDir 'heartbeat.status'
  if ($status -eq 'Running') {
    Write-Host ""
    Write-Host " [Heartbeat Monitor]" -ForegroundColor Cyan
    if (Test-Path $hbFile) {
      $hbRaw = Get-Content $hbFile -Raw -ErrorAction SilentlyContinue
      $lastRecv = if ($hbRaw -match 'LastReceived=([^\r\n]+)') { $matches[1].Trim() } else { $null }
      $hbCount  = if ($hbRaw -match 'Count=(\d+)') { [int]$matches[1].Trim() } else { 0 }
      $hbState  = if ($hbRaw -match 'Status=([^\r\n]+)') { $matches[1].Trim() } else { 'UNKNOWN' }
      if ($hbState -eq 'STARTING' -or $hbCount -eq 0) {
        Write-Host "   Status     : INITIALIZING (Awaiting first keepalive packet)" -ForegroundColor Yellow
      } elseif ($lastRecv) {
        try {
          $secAgo = [math]::Max(0, [int]((Get-Date) - [DateTime]::Parse($lastRecv)).TotalSeconds)
          if ($secAgo -le 30) {
            Write-Host "   Status     : ALIVE ($secAgo s ago, packets: $hbCount)" -ForegroundColor Green
          } elseif ($secAgo -le 90) {
            Write-Host "   Status     : IDLE ($secAgo s ago, packets: $hbCount)" -ForegroundColor Yellow
          } else {
            Write-Host "   Status     : STALE ($secAgo s ago, packets: $hbCount)" -ForegroundColor Red
          }
        } catch {
          Write-Host "   Status     : Recorded ($lastRecv, packets: $hbCount)" -ForegroundColor DarkCyan
        }
      } elseif ($hbState -eq 'STOPPED') {
        Write-Host "   Status     : STOPPED (Terminated)" -ForegroundColor Red
      }
    } else {
      Write-Host "   Status     : Waiting for keepalive packets..." -ForegroundColor DarkGray
    }
  }

  $hasErr = $false
  if ($status -eq 'Stopped') {
    Write-Host ""
    Write-Host " [Recent Error]" -ForegroundColor Cyan
    Write-Host "   None (Service is stopped)" -ForegroundColor DarkGray
  } else {
    $issues = @(Get-OcsRecentIssues $t.Name)
    if ($issues.Count -gt 0) {
      $hasErr = $true
      Write-Host ""
      Write-Host " [Recent Error]" -ForegroundColor Red
      foreach ($e in $issues) {
        $c = if ($e.Level -eq 2) { 'DarkRed' } else { 'DarkYellow' }
        Write-Host ("   {0:MM-dd HH:mm:ss} EID {1} {2}" -f $e.TimeCreated, $e.Id, (Get-OcsEventDetail $e)) -ForegroundColor $c
      }
    }
    if (-not $hasErr) {
      Write-Host ""
      Write-Host " [Recent Error]" -ForegroundColor Cyan
      Write-Host "   None (No warnings or errors in the Event Log)" -ForegroundColor DarkGray
    }
  }

  Write-Host ""
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host ""
  return 0
}

function Do-Default {
  param($profiles, $token)
  if ([string]::IsNullOrWhiteSpace($token)) {
    if (Test-Path $defaultFile) {
      $def = (Get-Content $defaultFile -Raw).Trim()
      $hit = @($profiles | Where-Object { $_.Name -eq $def })
      if ($hit.Count -eq 1) {
        Write-Host ""
        Write-Host " ==============================================================================" -ForegroundColor DarkGray
        Write-Host "  OpenConnectSg :: Current Default Profile" -ForegroundColor White
        Write-Host " ==============================================================================" -ForegroundColor DarkGray
        Write-Host "   Default Profile : $($hit[0].Name)" -ForegroundColor White
        Write-Host "   Alias / User    : $(if ($hit[0].Alias) { $hit[0].Alias } else { '(none)' }) ($($hit[0].User))" -ForegroundColor DarkCyan
        Write-Host " ==============================================================================" -ForegroundColor DarkGray
        Write-Host ""
        return 0
      }
    }
    Write-Host "No default profile set. Syntax: openconnectsg default <profile>" -ForegroundColor Yellow
    return 1
  }
  $t = Resolve-Profile $profiles $token
  Set-Content $defaultFile $t.Name -NoNewline -Encoding ascii
  Set-AutoStartProfile $t.Name
  Write-Host ""
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host "  OpenConnectSg :: Set Default Profile" -ForegroundColor White
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host "   Default Profile : $($t.Name)" -ForegroundColor White
  Write-Host "   Alias / User    : $(if ($t.Alias) { $t.Alias } else { '(none)' }) ($($t.User))" -ForegroundColor Green
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host ""
  return 0
}

function Do-Alias {
  param($profiles, $token, $alias)
  if ([string]::IsNullOrWhiteSpace($token) -or [string]::IsNullOrWhiteSpace($alias)) {
    throw 'Please provide both profile and alias. Syntax: openconnectsg alias <profile> <alias_name>'
  }
  $t = Resolve-Profile $profiles $token
  Set-Content (Join-Path (Join-Path $root $t.Name) 'label.txt') $alias -NoNewline -Encoding utf8
  Write-Host ""
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host "  OpenConnectSg :: Assign Alias" -ForegroundColor White
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host "   Target Profile  : $($t.Name)" -ForegroundColor White
  Write-Host "   Assigned Alias  : $alias" -ForegroundColor Green
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host ""
  return 0
}

function Do-Remove {
  param($profiles, $token)
  if ([string]::IsNullOrWhiteSpace($token)) {
    throw 'Please specify a profile to remove. Syntax: openconnectsg remove <profile>'
  }
  Ensure-AdminPrivilege 'remove' @('remove', $token)
  $t = Resolve-Profile $profiles $token

  Write-Host ""
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host "  OpenConnectSg :: Remove Profile" -ForegroundColor White
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host ""
  Write-Host " Target Profile:" -ForegroundColor Cyan
  Write-Host "   Name   : $($t.Name)" -ForegroundColor White
  Write-Host "   User   : $($t.User)" -ForegroundColor White
  Write-Host "   Status : $($t.Status)$(if ($t.Status -eq 'Running') { ' (will be stopped before removal)' })" -ForegroundColor White
  Write-Host ""
  Write-Host " This will stop the service, unregister it, and purge the profile directory." -ForegroundColor Yellow
  $ans = (Read-Host " Type 'yes' to proceed").Trim()
  if ($ans -ne 'yes') {
    Write-Host " Removal cancelled." -ForegroundColor DarkGray
    return 0
  }

  Write-Host ""
  Write-Host " Removing profile and service..." -ForegroundColor Cyan
  [void](Stop-TunnelProcess $t.Name)
  Write-Host "   - Service stopped" -ForegroundColor Gray
  [void](Invoke-Nssm @('remove', $t.Name, 'confirm'))
  Write-Host "   - Service unregistered" -ForegroundColor Gray
  Remove-Item (Join-Path $root $t.Name) -Recurse -Force -ErrorAction SilentlyContinue
  Write-Host "   - Profile files purged" -ForegroundColor Gray

  if ((Test-Path $defaultFile) -and ((Get-Content $defaultFile -Raw).Trim() -eq $t.Name)) {
    Remove-Item $defaultFile -Force -ErrorAction SilentlyContinue
  }

  Write-Host ""
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host "  Profile removed successfully." -ForegroundColor Green
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host ""
  return 0
}

function Do-Setup {
  param([string[]]$Extra)
  $setupArgs = @('setup')
  if ($Extra) { $setupArgs += $Extra }
  Ensure-AdminPrivilege 'setup' $setupArgs
  $init = Join-Path $PSScriptRoot 'init-openconnectsg.ps1'
  if (-not (Test-Path $init)) { throw "Setup wizard script not found: $init" }
  Write-Host "Launching interactive setup wizard..."
  & $init @Extra | Out-Host
  return $LASTEXITCODE
}

function Do-Uninstall {
  param([string]$ScopeArg)
  $uninstallArgs = @('uninstall')
  if (-not [string]::IsNullOrWhiteSpace($ScopeArg)) { $uninstallArgs += $ScopeArg }
  Ensure-AdminPrivilege 'uninstall' $uninstallArgs

  Write-Host ""
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host "  OpenConnectSg :: Uninstaller & Purge Utility" -ForegroundColor White
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host ""

  # Determine scope
  $mode = $null
  if ($ScopeArg -match '^(full|all|--all|--full)$') {
    $mode = 'full'
  } elseif ($ScopeArg -match '^(app|only|--app|--app-only|--only-app)$') {
    $mode = 'app'
  } else {
    Write-Host "Select uninstallation scope:"
    Write-Host "  [1] openconnectsg only (Recommended)"
    Write-Host "      - Stops and removes all openconnectsg profiles and services"
    Write-Host "      - Removes openconnectsg files and removes from System PATH"
    Write-Host "      - Keeps OpenConnect CLI and NSSM binaries intact"
    Write-Host ""
    Write-Host "  [2] Full Purge"
    Write-Host "      - Stops and removes all openconnectsg profiles and services"
    Write-Host "      - Completely uninstalls OpenConnect CLI ($ocRoot)"
    Write-Host "      - Completely removes NSSM ($nssmDir)"
    Write-Host "      - Purges all associated directories and PATH entries"
    Write-Host ""
    Write-Host "  [q] Cancel / Abort"
    Write-Host ""

    $choice = (Read-Host "Enter your choice [1/2/q]").Trim().ToLower()
    if ($choice -eq '1') {
      $mode = 'app'
    } elseif ($choice -eq '2') {
      $mode = 'full'
    } else {
      Write-Host "Uninstallation cancelled."
      return 0
    }
  }

  $confirm = (Read-Host "Are you sure you want to proceed with uninstallation? (Type 'yes' to proceed)").Trim()
  if ($confirm -ne 'yes') {
    Write-Host "Uninstallation cancelled."
    return 0
  }

  Write-Host ""
  Write-Host "[1/3] Terminating active tunnels and unregistering services..."
  $services = @(Get-Service -Name "openconnect*" -ErrorAction SilentlyContinue)
  foreach ($s in $services) {
    Write-Host "  Stopping service: $($s.Name)"
    try {
      if (Test-Path $nssm) {
        & $nssm stop $s.Name 2>&1 | Out-Null
        & $nssm remove $s.Name confirm 2>&1 | Out-Null
      } else {
        Stop-Service -Name $s.Name -Force -ErrorAction SilentlyContinue
        & sc.exe delete $s.Name 2>&1 | Out-Null
      }
    } catch {
      Write-Warning "Failed to stop/remove service $($s.Name): $($_.Exception.Message)"
    }
  }

  Write-Host "[2/3] Cleaning openconnectsg profiles and System PATH..."
  # Clean profiles
  if (Test-Path $root) {
    Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "  Purged profiles directory: $root"
  }

  # Clean bin from PATH
  $binDir = Join-Path $ocRoot 'bin'
  $mp = [Environment]::GetEnvironmentVariable('Path', 'Machine')
  if ($mp) {
    $paths = ($mp -split ';') | Where-Object {
      $p = $_.Trim()
      $p -and ($p.TrimEnd('\') -ne $binDir.TrimEnd('\'))
    }
    $newPath = ($paths -join ';')
    [Environment]::SetEnvironmentVariable('Path', $newPath, 'Machine')
    Write-Host "  Removed $binDir from System PATH."
  }

  Unregister-OcsEventInfra
  Write-Host "  Removed Event Log source and Event Viewer Custom View."

  # Remove tray GUI logon task and Start Menu shortcut
  try { Unregister-ScheduledTask -TaskName 'OpenConnectSg Tray' -Confirm:$false -ErrorAction Stop; Write-Host "  Removed tray logon task." } catch { }
  $lnk = Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\OpenConnectSg.lnk'
  if (Test-Path $lnk) { Remove-Item $lnk -Force -ErrorAction SilentlyContinue; Write-Host "  Removed Start Menu shortcut." }

  # Clean bin folder
  if (Test-Path $binDir) {
    Remove-Item $binDir -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "  Purged binary directory: $binDir"
  }

  # Clean repo folder if exists inside OpenConnect
  $repoDir = Join-Path $ocRoot 'repo'
  if (Test-Path $repoDir) {
    Remove-Item $repoDir -Recurse -Force -ErrorAction SilentlyContinue
  }

  if ($mode -eq 'full') {
    Write-Host "[3/3] Purging OpenConnect CLI and NSSM..."
    # NSSM directory
    $nssmDir = Join-Path $programFiles 'nssm'
    if (Test-Path $nssmDir) {
      Remove-Item $nssmDir -Recurse -Force -ErrorAction SilentlyContinue
      Write-Host "  Removed NSSM directory: $nssmDir"
    }

    # Clean NSSM and OpenConnect from System PATH
    $mpFull = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    if ($mpFull) {
      $pathsFull = ($mpFull -split ';') | Where-Object {
        $p = $_.Trim().TrimEnd('\')
        $p -and ($p -ne $ocRoot.TrimEnd('\')) -and ($p -ne $nssmDir.TrimEnd('\')) -and ($p -ne $binDir.TrimEnd('\'))
      }
      [Environment]::SetEnvironmentVariable('Path', ($pathsFull -join ';'), 'Machine')
      Write-Host "  Cleaned OpenConnect and NSSM from System PATH."
    }

    # OpenConnect Uninstaller if present
    $ocUninstaller = Join-Path $ocRoot 'Uninstall OpenConnect.exe'
    if (Test-Path $ocUninstaller) {
      Write-Host "  Running OpenConnect CLI uninstaller..."
      Start-Process $ocUninstaller -ArgumentList "/S" -Wait -ErrorAction SilentlyContinue
    }
    # Remaining OpenConnect directory
    if (Test-Path $ocRoot) {
      Remove-Item $ocRoot -Recurse -Force -ErrorAction SilentlyContinue
      Write-Host "  Purged OpenConnect directory: $ocRoot"
    }
    Write-Host ""
    Write-Host " ==============================================================================" -ForegroundColor DarkGray
    Write-Host "  Full uninstallation completed successfully. All components removed." -ForegroundColor Green
    Write-Host " ==============================================================================" -ForegroundColor DarkGray
    Write-Host ""
  } else {
    Write-Host "[3/3] Preserving OpenConnect CLI and NSSM binaries." -ForegroundColor Gray
    Write-Host ""
    Write-Host " ==============================================================================" -ForegroundColor DarkGray
    Write-Host "  openconnectsg uninstallation completed successfully." -ForegroundColor Green
    Write-Host "  OpenConnect CLI and NSSM have been preserved." -ForegroundColor White
    Write-Host " ==============================================================================" -ForegroundColor DarkGray
    Write-Host ""
  }

  return 0
}

function Compare-VersionString ($vCurrent, $vTarget) {
  if ($vCurrent -eq $vTarget) { return 0 }
  $pattern = '^v?(\d+)(?:\.(\d+))?(?:\.(\d+))?([a-zA-Z]?.*)$'
  $m1 = [regex]::Match($vCurrent, $pattern)
  $m2 = [regex]::Match($vTarget, $pattern)
  if ($m1.Success -and $m2.Success) {
    for ($i = 1; $i -le 3; $i++) {
      $p1 = if ($m1.Groups[$i].Success) { [int]$m1.Groups[$i].Value } else { 0 }
      $p2 = if ($m2.Groups[$i].Success) { [int]$m2.Groups[$i].Value } else { 0 }
      if ($p2 -gt $p1) { return 1 }
      if ($p2 -lt $p1) { return -1 }
    }
    $suf1 = if ($m1.Groups[4].Success) { $m1.Groups[4].Value } else { '' }
    $suf2 = if ($m2.Groups[4].Success) { $m2.Groups[4].Value } else { '' }
    if ($suf2 -gt $suf1) { return 1 }
    if ($suf2 -lt $suf1) { return -1 }
    return 0
  }
  return [string]::Compare($vTarget, $vCurrent, [System.StringComparison]::OrdinalIgnoreCase)
}

function Do-Upgrade {
  param($arg1, $arg2)
  $binDir = Join-Path $ocRoot 'bin'
  $installedFile = Join-Path $binDir '.installed'

  $force = $false
  $token = $null
  $upgradeArgs = @('upgrade')
  foreach ($a in @($arg1, $arg2)) {
    if ([string]::IsNullOrWhiteSpace($a)) { continue }
    if ($a -match '^(-f|--force|/f)$') {
      $force = $true
      $upgradeArgs += '--force'
    } elseif (-not $token) {
      $token = $a
      $upgradeArgs += $a
    }
  }

  Ensure-AdminPrivilege 'upgrade' $upgradeArgs

  Show-Banner "System Upgrade & Maintenance"

  $repoUrl = 'https://github.com/sparklings/openconnectsg.git'
  $zipUrl  = 'https://github.com/sparklings/openconnectsg/archive/refs/heads/main.zip'
  $tempWorkDir = Join-Path $env:TEMP ("openconnectsg_upgrade_" + [guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Path $tempWorkDir -Force | Out-Null
  $sourceDir = $null

  try {
    Write-Host " [Step 1/3] Fetching latest release package..." -ForegroundColor Cyan
    Write-Host ""

    # 1. If explicit local directory path provided and valid
    if (-not [string]::IsNullOrWhiteSpace($token) -and (Test-Path $token) -and (Test-Path (Join-Path $token 'src\openconnectsg.ps1'))) {
      $sourceDir = (Resolve-Path $token).Path
      Write-Host "   Source Type       : Local Directory" -ForegroundColor White
      Write-Host "   Source Path       : $sourceDir" -ForegroundColor DarkCyan
      Write-Host "   Status            : Local source directory verified." -ForegroundColor Green
    } else {
      # 2. Try git clone first if git command exists
      $hasGit = $null -ne (Get-Command git -ErrorAction SilentlyContinue)
      if ($hasGit) {
        Write-Host "   Source Type       : Remote Git Repository" -ForegroundColor White
        Write-Host "   Repository URL    : $repoUrl" -ForegroundColor DarkCyan
        Write-Host "   Cloning repository (depth 1)..." -ForegroundColor Gray
        $cloneDir = Join-Path $tempWorkDir 'repo'
        try {
          $gitProc = Start-Process -FilePath "git" -ArgumentList "clone", "--depth", "1", "--quiet", $repoUrl, "`"$cloneDir`"" -NoNewWindow -Wait -PassThru -ErrorAction SilentlyContinue
          if ($gitProc -and $gitProc.ExitCode -eq 0 -and (Test-Path (Join-Path $cloneDir 'src\openconnectsg.ps1'))) {
            $sourceDir = $cloneDir
            Write-Host "   Status            : Repository cloned successfully." -ForegroundColor Green
          } else {
            Write-Host "   Notice            : Git clone unavailable or failed. Switching to direct HTTPS archive." -ForegroundColor Yellow
          }
        } catch {
          Write-Host "   Notice            : Git clone error. Switching to direct HTTPS archive." -ForegroundColor Yellow
        }
      }

      # 3. Fallback to HTTPS archive download if git is not available or clone failed
      if ([string]::IsNullOrWhiteSpace($sourceDir)) {
        if (-not $hasGit) {
          Write-Host "   Source Type       : Direct HTTPS Archive (Git not detected)" -ForegroundColor White
        }
        Write-Host "   Download URL      : $zipUrl" -ForegroundColor DarkCyan
        Write-Host "   Downloading package archive..." -ForegroundColor Gray
        $zipFile = Join-Path $tempWorkDir 'openconnectsg-main.zip'
        $extractDir = Join-Path $tempWorkDir 'extracted'

        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
        try {
          Invoke-WebRequest -Uri $zipUrl -OutFile $zipFile -UseBasicParsing -TimeoutSec 30
        } catch {
          $wc = New-Object System.Net.WebClient
          $wc.DownloadFile($zipUrl, $zipFile)
        }

        if (-not (Test-Path $zipFile)) {
          throw "Failed to download update archive from GitHub."
        }

        Write-Host "   Extracting package files..." -ForegroundColor Gray
        Expand-Archive -Path $zipFile -DestinationPath $extractDir -Force
        $candidateDir = Join-Path $extractDir 'openconnectsg-main'
        if (-not (Test-Path (Join-Path $candidateDir 'src\openconnectsg.ps1'))) {
          $sub = Get-ChildItem -Path $extractDir -Directory | Select-Object -First 1
          if ($sub) { $candidateDir = $sub.FullName }
        }

        if (Test-Path (Join-Path $candidateDir 'src\openconnectsg.ps1')) {
          $sourceDir = $candidateDir
          Write-Host "   Status            : Package archive downloaded and extracted successfully." -ForegroundColor Green
        } else {
          throw "Failed to locate source files in extracted archive."
        }
      }
    }

    $srcBin = Join-Path $sourceDir 'src'
    $srcPs1 = Join-Path $srcBin 'openconnectsg.ps1'
    $srcCmd = Join-Path $srcBin 'openconnectsg.cmd'
    $initPs1 = Join-Path $srcBin 'init-openconnectsg.ps1'
    $installPs1 = Join-Path $sourceDir 'install\install-openconnectsg.ps1'

    if (-not (Test-Path $srcPs1)) { throw "Required file not found in source: $srcPs1" }

    # Detect new version string
    $newVer = $script:Version
    $vLine = Get-Content $srcPs1 -ErrorAction SilentlyContinue | Where-Object { $_ -match '^\$script:Version\s*=\s*[''"]([^''"]+)[''"]' } | Select-Object -First 1
    if ($vLine -and $vLine -match '^\$script:Version\s*=\s*[''"]([^''"]+)[''"]') {
      $newVer = $matches[1]
    }

    Write-Host ""
    Write-Host " [Step 2/3] Deploying updated binaries..." -ForegroundColor Cyan
    Write-Host ""
    Write-Host "   Target Directory  : $binDir" -ForegroundColor White
    Write-Host "   Target Version    : openconnectsg $newVer (Current: $script:Version)" -ForegroundColor White

    $cmp = Compare-VersionString $script:Version $newVer
    $installIssues = @(Get-InstallIssues $binDir)
    $missingComponents = $installIssues.Count -gt 0

    if ($cmp -le 0 -and -not $force -and -not $missingComponents) {
      Write-Host "   Status            : Already up to date. No upgrade required." -ForegroundColor Green
      Write-Host ""
      Write-Host " ==============================================================================" -ForegroundColor DarkGray
      Write-Host "  Already up to date! (openconnectsg $script:Version)" -ForegroundColor Green
      Write-Host "  No changes were made to binaries or active background services." -ForegroundColor White
      Write-Host " ==============================================================================" -ForegroundColor DarkGray
      Write-Host ""
      return 0
    }

    if ($missingComponents -and $cmp -le 0) {
      Write-Host "   Notice            : Missing files detected in ${binDir}: $($installIssues -join ', '). Deploying them..." -ForegroundColor Yellow
    } elseif ($force -and $cmp -le 0) {
      Write-Host "   Notice            : Force flag specified. Reinstalling version $newVer..." -ForegroundColor Yellow
    }

    Write-Host "   Deploying scripts..." -ForegroundColor Gray

    Copy-Item $srcPs1 $binDir -Force
    if (Test-Path $srcCmd)     { Copy-Item $srcCmd $binDir -Force }
    if (Test-Path $initPs1)    { Copy-Item $initPs1 $binDir -Force }
    $bookmarksPs1 = Join-Path $srcBin 'openconnectsg-bookmarks.ps1'
    if (Test-Path $bookmarksPs1) { Copy-Item $bookmarksPs1 $binDir -Force }   # host bookmarks module
    if (Test-Path $installPs1) { Copy-Item $installPs1 $binDir -Force }
    $trayPs1 = Join-Path $srcBin 'openconnectsg-tray.ps1'
    if (Test-Path $trayPs1)    { Copy-Item $trayPs1 $binDir -Force }
    $iconsSrc = Join-Path $srcBin 'icons'
    if (Test-Path $iconsSrc)   { Copy-Item $iconsSrc $binDir -Recurse -Force }   # tray state icons (.ico)

    # Deploy / update Start Menu shortcut for Tray GUI
    $targetTray = Join-Path $binDir 'openconnectsg-tray.ps1'
    if (Test-Path $targetTray) {
      try {
        $lnkPath = Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\OpenConnectSg.lnk'
        $wsh = New-Object -ComObject WScript.Shell
        $lnk = $wsh.CreateShortcut($lnkPath)
        $lnk.TargetPath = (Get-Command powershell.exe).Source
        $lnk.Arguments  = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$targetTray`""
        $lnk.WorkingDirectory = $binDir
        $lnk.Description = 'OpenConnectSg VPN tray'
        $lnkIcon = Join-Path $binDir 'icons\ocsg-disconnected.ico'
        $lnk.IconLocation = if (Test-Path $lnkIcon) { $lnkIcon } else { "$env:SystemRoot\System32\shell32.dll,18" }
        $lnk.Save()
        Write-Host "   Start Menu shortcut updated       : $lnkPath" -ForegroundColor Gray
      } catch { }
    }

    $dateStr = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $marker = "version=$newVer`r`nsource=https://github.com/sparklings/openconnectsg`r`ninstalled=$dateStr`r`n"
    [System.IO.File]::WriteAllText($installedFile, $marker, (New-Object System.Text.UTF8Encoding($false)))
    Write-Host "   Core scripts updated successfully." -ForegroundColor Green

    $profDir = Join-Path $ocRoot 'profiles'
    if (Test-Path $profDir) {
      Get-ChildItem -Path $profDir -Directory -ErrorAction SilentlyContinue | ForEach-Object {
        Invoke-LogMigration $_.Name
        $confPath = Join-Path $_.FullName 'openconnect.conf'
        if (Test-Path $confPath) {
          $cLines = @(Get-Content $confPath -ErrorAction SilentlyContinue | Where-Object { $_ -notmatch '^interface=' -and $_ -notmatch '^force-dpd=' })
          $isFortinet = $cLines | Where-Object { $_ -match '^protocol=fortinet' }
          if ($isFortinet -and -not ($cLines | Where-Object { $_ -match '^no-dtls' })) {
            $cLines += "no-dtls"
          }
          Set-Content -Path $confPath -Value $cLines -Encoding ascii
        }
      }
    }
    Register-OcsEventInfra
    Write-OcsEvent -Id 5001 -ProfileName '-' -Message "openconnectsg upgraded to $newVer."
    Write-Host "   Status            : Binaries deployed and profile configurations sanitized." -ForegroundColor Green

    Write-Host ""
    Write-Host " [Step 3/3] Synchronizing background services..." -ForegroundColor Cyan
    Write-Host ""
    $activeServices = @(Get-Service -Name openconnect* -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Running' })
    if ($activeServices.Count -gt 0) {
      foreach ($svc in $activeServices) {
        Write-Host "   Restarting active service : $($svc.Name)..." -ForegroundColor White
        Restart-Service -Name $svc.Name -Force -WarningAction SilentlyContinue
        Write-Host "   Service state             : Running (active)" -ForegroundColor Green
      }
    } else {
      Write-Host "   No active VPN services running. Service restart not required." -ForegroundColor Gray
    }

    Write-Host ""
    Write-Host " ==============================================================================" -ForegroundColor DarkGray
    Write-Host "  Upgrade completed successfully! (openconnectsg $newVer)" -ForegroundColor Green
    Write-Host " ==============================================================================" -ForegroundColor DarkGray
    Write-Host ""
    return 0
  } finally {
    if (Test-Path $tempWorkDir) {
      Remove-Item -Path $tempWorkDir -Recurse -Force -ErrorAction SilentlyContinue
    }
  }
}

# --- Service Daemon Runner (Internal entry point invoked by NSSM) ---
function Do-ServiceRun {
  param([string]$ServiceName, [switch]$DebugConsole)
  if ([string]::IsNullOrWhiteSpace($ServiceName)) {
    Write-Error "service-run requires a ServiceName argument."
    exit 1
  }
  $dir = Join-Path $root $ServiceName
  if (-not (Test-Path $dir)) {
    Write-Error "Profile directory not found: $dir"
    exit 1
  }
  $mutex = New-Object System.Threading.Mutex($false, "Global\$ServiceName")
  if (-not $mutex.WaitOne(0)) {
    Write-Error "Service $ServiceName is already running (Mutex held)."
    exit 1
  }
  $dpapiFailed = $false
  try {
    Register-OcsEventInfra
    Invoke-LogMigration $ServiceName
    Add-Type -AssemblyName System.Security
    $pwFile = Join-Path $dir 'pw.bin'
    $confFile = Join-Path $dir 'openconnect.conf'
    if (-not (Test-Path $pwFile))   { throw "Password artifact not found: $pwFile" }
    if (-not (Test-Path $confFile)) { throw "Configuration file not found: $confFile" }

    # Sanitize configuration: strip problematic interface= override causing Wintun adapter creation timeout
    $serverText = ''
    try {
      $confLines = @(Get-Content $confFile -ErrorAction SilentlyContinue | Where-Object { $_ -notmatch '^interface=' -and $_ -notmatch '^force-dpd=' })
      $isFortinet = $confLines | Where-Object { $_ -match '^protocol=fortinet' }
      if ($isFortinet -and -not ($confLines | Where-Object { $_ -match '^no-dtls' })) {
        $confLines += "no-dtls"
      }
      Set-Content -Path $confFile -Value $confLines -Encoding ascii
      $sl = $confLines | Where-Object { $_ -match '^server=' } | Select-Object -First 1
      if ($sl) { $serverText = ($sl -replace '^server=', '').Trim() -replace '^https?://', '' }
    } catch {}

    Write-OcsEvent -Id 1000 -ProfileName $ServiceName -Message "Service started. Server: $serverText"

    # Clean up any stale/ghost Wintun devices in error state to prevent CM_PROB_DISABLED_SERVICE (0x20) / timeout (0x102)
    try {
      $stale = @(Get-PnpDevice -Class Net -ErrorAction SilentlyContinue | Where-Object {
        $_.InstanceId -like "*WINTUN*" -and ($_.Status -ne 'OK' -or $_.Problem -ne 'CM_PROB_NONE')
      })
      foreach ($d in $stale) { & pnputil /remove-device $d.InstanceId 2>&1 | Out-Null }
      if ($stale.Count -gt 0) {
        Write-OcsEvent -Id 3001 -Level Warning -ProfileName $ServiceName -Message "Removed $($stale.Count) stale Wintun adapter(s) in error state."
      }
    } catch {}

    try {
      $enc = [System.IO.File]::ReadAllBytes($pwFile)
      $raw = [System.Security.Cryptography.ProtectedData]::Unprotect($enc, $null, 'LocalMachine')
    } catch {
      $dpapiFailed = $true
      Write-OcsEvent -Id 4003 -Level Error -ProfileName $ServiceName -Message "DPAPI credential decryption failed: $($_.Exception.Message)"
      throw
    }
    $enc = $null
    $pw = [System.Text.Encoding]::Unicode.GetString($raw)
    [System.Array]::Clear($raw, 0, $raw.Length)

    $hbStatus = Join-Path $dir 'heartbeat.status'
    try {
      Set-Content -Path $hbStatus -Value "LastReceived=$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')`r`nCount=0`r`nStatus=STARTING`r`n" -Force
    } catch {}

    if (-not ('OpenConnectSg.StreamDrainer' -as [type])) {
      $drainerCs = @'
namespace OpenConnectSg {
  using System;
  using System.Collections.Generic;
  using System.Diagnostics;
  using System.IO;
  using System.Text.RegularExpressions;
  using System.Threading;

  // Drains openconnect stdout/stderr entirely in memory (prevents 4KB pipe-buffer deadlock),
  // tracks keepalive heartbeats, and translates meaningful lines into Windows Event Log entries.
  public sealed class StreamDrainer {
    const string Source = "OpenConnectSg";
    static readonly RegexOptions O = RegexOptions.Compiled | RegexOptions.IgnoreCase;
    static readonly Regex Heartbeat   = new Regex(@"Unexpected pre-PPP packet header|GFtype\.heartbeat|< 00[0-9a-fA-F]{2}:", O);
    static readonly Regex Connecting  = new Regex(@"Attempting to connect to server|Connected to HTTPS on", O);
    static readonly Regex Established = new Regex(@"Connected as |Configured as ", O);
    static readonly Regex DtlsFail    = new Regex(@"DTLS handshake failed|Failed to establish DTLS|DTLS connection attempt failed|DTLS.*(?:timed? ?out|fail)", O);
    static readonly Regex Lockout     = new Regex(@"Too many bad login attempts", O);
    static readonly Regex AuthFail    = new Regex(@"sslvpn_login_permission_denied|Permission denied|Failed to complete authentication|fgetws|401 Unauthorized", O);
    static readonly Regex WintunFail  = new Regex(@"Failed to open tun|Wintun.*(?:timeout|timed out|failed)|0x102|Timed out waiting for .*(?:adapter|interface)", O);
    static readonly Regex Noise       = new Regex(@"WARNING: Support for Wintun is experimental|install the TAP-Windows driver instead|Using Wintun device|https://www\.infradead\.org", O);

    readonly string profile, server, hbPath;
    readonly bool debug;
    readonly object gate = new object();
    readonly Dictionary<int, DateTime> lastEmit = new Dictionary<int, DateTime>();
    long hbCount;
    DateTime lastHb = DateTime.MinValue, lastStatus = DateTime.MinValue;

    public StreamDrainer(string profile, string server, string hbPath, bool debug) {
      this.profile = profile; this.server = server; this.hbPath = hbPath; this.debug = debug;
    }

    public Thread[] Start(StreamReader stdout, StreamReader stderr) {
      Thread a = Spawn(stdout), b = Spawn(stderr);
      return new Thread[] { a, b };
    }

    Thread Spawn(StreamReader r) {
      Thread t = new Thread(() => {
        try { string line; while ((line = r.ReadLine()) != null) Handle(line); } catch {}
      });
      t.IsBackground = true; t.Start(); return t;
    }

    public void Finish() {
      if (hbCount > 0) WriteStatus("STOPPED", DateTime.Now);
    }

    void Handle(string line) {
      if (string.IsNullOrWhiteSpace(line)) return;
      if (Heartbeat.IsMatch(line)) { OnHeartbeat(); return; }
      if (debug) { try { Console.WriteLine(line); } catch {} }
      if (Noise.IsMatch(line)) return;
      if (Lockout.IsMatch(line))          Emit(4002, EventLogEntryType.Error, "Account locked by firewall (brute-force protection).", line);
      else if (AuthFail.IsMatch(line))    Emit(4000, EventLogEntryType.Error, "Authentication rejected by VPN gateway.", line);
      else if (WintunFail.IsMatch(line))  Emit(4001, EventLogEntryType.Error, "Wintun adapter creation failed or timed out.", line);
      else if (DtlsFail.IsMatch(line))    Emit(3000, EventLogEntryType.Warning, "DTLS handshake failed; falling back to TLS.", line);
      else if (Established.IsMatch(line)) Emit(2001, EventLogEntryType.Information, "VPN tunnel established.", line);
      else if (Connecting.IsMatch(line))  Emit(2000, EventLogEntryType.Information, "Connecting to VPN gateway.", line);
    }

    void OnHeartbeat() {
      DateTime now = DateTime.Now;
      lock (gate) {
        hbCount++;
        if (lastHb != DateTime.MinValue && (now - lastHb).TotalSeconds > 90)
          Emit(3002, EventLogEntryType.Warning, "Keepalive heartbeat delayed.", "Gap of " + (int)(now - lastHb).TotalSeconds + " s between heartbeats.");
        lastHb = now;
        if ((now - lastStatus).TotalSeconds >= 2) { lastStatus = now; WriteStatus("ALIVE", now); }
      }
    }

    void WriteStatus(string status, DateTime now) {
      try {
        File.WriteAllText(hbPath, string.Format("LastReceived={0:yyyy-MM-dd HH:mm:ss}\r\nCount={1}\r\nStatus={2}\r\n", now, hbCount, status), System.Text.Encoding.UTF8);
      } catch {}
    }

    void Emit(int id, EventLogEntryType type, string summary, string detail) {
      DateTime now = DateTime.Now;
      lock (gate) {
        DateTime last;
        if (lastEmit.TryGetValue(id, out last) && (now - last).TotalSeconds < 30) return; // throttle repeats
        lastEmit[id] = now;
      }
      try {
        string msg = "Profile: " + profile + "\r\nServer: " + server + "\r\n" + summary + "\r\nDetail: " + detail;
        EventLog.WriteEntry(Source, msg, type, id);
      } catch {}
    }
  }
}
'@
      Add-Type -TypeDefinition $drainerCs -Language CSharp
    }

    $ocExe = Join-Path $ocRoot 'openconnect.exe'
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $ocExe
    $psi.Arguments = "--config `"$confFile`" --passwd-on-stdin"
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true

    $proc = [System.Diagnostics.Process]::Start($psi)
    $writer = New-Object System.IO.StreamWriter($proc.StandardInput.BaseStream, (New-Object System.Text.UTF8Encoding($false)))
    $writer.WriteLine($pw)
    $writer.Flush()
    # Keep stdin stream open while openconnect is running to prevent EOF logout

    $drainer = New-Object OpenConnectSg.StreamDrainer($ServiceName, $serverText, $hbStatus, [bool]$DebugConsole)
    $threads = $drainer.Start($proc.StandardOutput, $proc.StandardError)

    $proc.WaitForExit()
    foreach ($th in $threads) { [void]$th.Join(2000) }
    $drainer.Finish()
    try { $writer.Close() } catch {}
    if ($proc.ExitCode -ne 0) {
      Write-OcsEvent -Id 1002 -Level Error -ProfileName $ServiceName -Message "openconnect.exe exited abnormally (exit code $($proc.ExitCode))."
    } else {
      Write-OcsEvent -Id 1001 -ProfileName $ServiceName -Message 'Service stopped (openconnect.exe exited normally).'
    }
    exit $proc.ExitCode
  } catch {
    if (-not $dpapiFailed) {
      Write-OcsEvent -Id 1002 -Level Error -ProfileName $ServiceName -Message "service-run aborted: $($_.Exception.Message)"
    }
    throw
  } finally {
    $pw = $null
    try { if ($writer) { $writer.Close() } } catch {}
    if ($proc -and -not $proc.HasExited) {
      try { $proc.Kill() } catch {}
    }
    try { $mutex.ReleaseMutex() } catch {}
  }
}

function Do-Logs {
  param($profiles, [string[]]$LogArgs)
  $gui = $false; $tail = 15; $level = 'All'; $raw = $false; $token = $null
  for ($i = 0; $i -lt $LogArgs.Count; $i++) {
    $a = [string]$LogArgs[$i]
    switch -Regex ($a) {
      '^(--gui|-g)$'       { $gui = $true }
      '^(--raw|-raw)$'     { $raw = $true }
      '^(--tail|-tail)$'   { if ($i + 1 -lt $LogArgs.Count) { $i++; [int]::TryParse($LogArgs[$i], [ref]$tail) | Out-Null } }
      '^(--level|-level)$' { if ($i + 1 -lt $LogArgs.Count) { $i++; $level = [string]$LogArgs[$i] } }
      default              { if (-not $token) { $token = $a } }
    }
  }
  if ($gui) {
    $view = Join-Path $env:ProgramData 'Microsoft\Event Viewer\Views\OpenConnectSg.xml'
    if (Test-Path $view) { Start-Process eventvwr.msc -ArgumentList "/v:`"$view`"" } else { Start-Process eventvwr.msc }
    Write-Host "  Windows Event Viewer launched (Custom Views > OpenConnectSg)." -ForegroundColor Green
    return 0
  }
  $profName = $null
  if ($token) {
    try { $profName = (Resolve-Profile $profiles $token).Name } catch { $profName = $token }
  }
  $levels = switch -Regex ($level) { '^err' { @(2) } '^warn' { @(2, 3) } default { $null } }
  $ev = @(Get-OcsEvents -ProfileName $profName -Max $tail -Levels $levels)

  Write-Host ""
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host "  OpenConnectSg :: Windows Event Log Viewer (EVTX)" -ForegroundColor White
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host "  Filter     : Source=OpenConnectSg, Profile=$(if ($profName) { $profName } else { 'All' }), Level=$level, Tail=$tail"
  Write-Host " ------------------------------------------------------------------------------" -ForegroundColor DarkGray
  Write-Host ("  {0,-18} {1,-6} {2,-5} {3}" -f 'TIME (LOCAL)', 'LEVEL', 'EID', 'PROFILE / MESSAGE') -ForegroundColor Gray
  Write-Host " ------------------------------------------------------------------------------" -ForegroundColor DarkGray
  if ($ev.Count -eq 0) {
    Write-Host "  (no events found)" -ForegroundColor DarkGray
  }
  foreach ($e in ($ev | Sort-Object TimeCreated)) {
    $lv = switch ($e.Level) { 2 { 'ERROR' } 3 { 'WARN' } default { 'INFO' } }
    $col = switch ($e.Level) { 2 { 'Red' } 3 { 'Yellow' } default { 'Green' } }
    $pn = if ($e.Message -match '(?m)^Profile:\s*(\S+)') { $matches[1] } else { '-' }
    $txt = if ($raw) { ($e.Message -replace "`r?`n", ' | ') } else { Get-OcsEventDetail $e }
    Write-Host ("  {0:MM-dd HH:mm:ss.fff} {1,-6} {2,-5} " -f $e.TimeCreated, $lv, $e.Id) -ForegroundColor $col -NoNewline
    Write-Host "$pn  $txt"
  }
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host "  Tip: openconnectsg logs -Level Error | logs <profile> | logs --gui | logs --raw" -ForegroundColor DarkGray
  Write-Host " ==============================================================================" -ForegroundColor DarkGray
  Write-Host ""
  return 0
}

function Get-ConnectArgs {
  param([string]$A1, [string]$A2)
  $dbg = $false; $tok = $null
  foreach ($x in @($A1, $A2)) {
    if ([string]::IsNullOrWhiteSpace($x)) { continue }
    if ($x -match '^(--debug|-debug)$') { $dbg = $true } elseif (-not $tok) { $tok = $x }
  }
  return [pscustomobject]@{ Token = $tok; Debug = $dbg }
}

function Do-Tray {
  $trayPs1 = Join-Path $PSScriptRoot 'openconnectsg-tray.ps1'
  if (-not (Test-Path $trayPs1)) { $trayPs1 = Join-Path $binDir 'openconnectsg-tray.ps1' }
  if (-not (Test-Path $trayPs1)) { Write-Host "Tray GUI not found: $trayPs1" -ForegroundColor Red; return 1 }
  Start-Process powershell.exe -WindowStyle Hidden -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', "`"$trayPs1`""
  Write-Host "  OpenConnectSg tray GUI started (see the notification area)." -ForegroundColor Green
  return 0
}

# Word-wrap plain text. First line starts with $FirstIndent, following lines with $NextIndent; a word longer than the
# available width stays on its own line (never cut). Returns the lines.
function Format-WrappedText {
  param([string]$Text, [int]$Width = 120, [string]$FirstIndent = '', [string]$NextIndent = '')
  $lines = New-Object System.Collections.ArrayList
  $cur = $FirstIndent; $hasWord = $false
  foreach ($w in @($Text -split '\s+' | Where-Object { $_ })) {
    if ($hasWord -and ($cur.Length + 1 + $w.Length) -gt $Width) { [void]$lines.Add($cur); $cur = $NextIndent + $w }
    elseif ($hasWord) { $cur = $cur + ' ' + $w }
    else { $cur = $cur + $w }
    $hasWord = $true
  }
  [void]$lines.Add($cur)
  return $lines.ToArray()
}

# One Usage row: command in the left column, description from column $DescCol. When the command reaches into the
# description column the description moves to the next line(s); long descriptions wrap and stay aligned.
function Format-UsageRow {
  param([string]$Command, [string]$Description, [int]$DescCol = 42, [int]$Width = 120)
  $cmdLines = @(Format-WrappedText -Text $Command -Width $Width -FirstIndent '  ' -NextIndent '      ')
  $pad = ' ' * $DescCol
  $descLines = @(Format-WrappedText -Text $Description -Width $Width -FirstIndent $pad -NextIndent $pad)
  $fits = ($cmdLines.Count -eq 1) -and ($cmdLines[0].Length -le ($DescCol - 2))
  if ($fits) {
    $descLines[0] = $cmdLines[0].PadRight($DescCol) + $descLines[0].Substring($DescCol)
    return $descLines
  }
  return @($cmdLines) + @($descLines)
}

function Show-Usage {
  Show-Banner "Command Line Interface Reference"
  $rows = @(
    @('openconnectsg', 'List profiles (= list, * indicates default)'),
    @('openconnectsg list', 'List all profiles and status'),
    @('openconnectsg status [<profile>]', 'Show detailed status of a profile'),
    @('openconnectsg connect [<profile>] [--debug]', 'Connect to profile (--debug streams raw openconnect output, no files)'),
    @('openconnectsg disconnect [<profile|all>]', 'Disconnect profile (or all active tunnels)'),
    @('openconnectsg setup', 'Add new profile via interactive wizard'),
    @('openconnectsg logs [<profile>] [--tail n] [--level error|warn] [--gui] [--raw]', 'Show Windows Event Log entries'),
    @('openconnectsg tray', 'Open the tray GUI (connect/disconnect, network view)'),
    @('openconnectsg bookmark <list|add|edit|remove|show>', "Manage host bookmarks (alias: bm; see 'bookmark help')"),
    @('openconnectsg open <bookmark> [--no-connect] [--dry-run]', 'Connect the mapped VPN and start SSH/Web/RDP client'),
    @('openconnectsg alias <profile> <alias>', 'Assign friendly alias to profile'),
    @('openconnectsg default <profile>', 'Set default profile'),
    @('openconnectsg remove <profile>', 'Remove profile and unregister Windows service'),
    @('openconnectsg upgrade [<source>] [--force]', 'Upgrade openconnectsg system binaries (skip if current)'),
    @('openconnectsg uninstall [<scope>]', 'Uninstall openconnectsg (scope: app or full)'),
    @('openconnectsg version', 'Display tool version and system details'),
    @('openconnectsg banner', 'Display welcome ASCII banner'),
    @('openconnectsg help', 'Display this help screen')
  )
  # Wrap at the console width (redirected output / unknown width: 120 columns, never wider)
  $width = 120
  try { $cw = [int]$Host.UI.RawUI.WindowSize.Width; if ($cw -ge 60) { $width = [Math]::Min($cw - 1, 120) } } catch { }
  Write-Host 'Usage:'
  foreach ($r in $rows) { foreach ($l in (Format-UsageRow -Command $r[0] -Description $r[1] -Width $width)) { Write-Host $l } }
  Write-Host ''
  Write-Host 'Aliases:'
  $aliases = 'ls -> list, up/start -> connect, down/stop -> disconnect, gui -> tray, log -> logs, add -> setup, rm -> remove, un/purge -> uninstall, update -> upgrade, bm -> bookmark'
  foreach ($l in (Format-WrappedText -Text $aliases -Width $width -FirstIndent '  ' -NextIndent '  ')) { Write-Host $l }
  Write-Host ''
  Write-Host 'Identifier:'
  Write-Host '  <profile> = Index (#) | Alias | Account name | Service name substring'
  Write-Host '  <scope>   = app (openconnectsg only) | full (purge CLI & NSSM)'
}

# --- Host bookmarks module (functions only) ---
$bookmarksLib = Join-Path $PSScriptRoot 'openconnectsg-bookmarks.ps1'
if (-not (Test-Path $bookmarksLib)) { $bookmarksLib = Join-Path $binDir 'openconnectsg-bookmarks.ps1' }
if (Test-Path $bookmarksLib) { . $bookmarksLib }

# Bookmark commands need openconnectsg-bookmarks.ps1; an upgrade started by an older version may not have installed it.
function Invoke-BookmarkCommand {
  param([string[]]$Argv)
  if (-not (Get-Command Do-Bookmark -ErrorAction SilentlyContinue)) {
    Write-Host "Error: the host bookmark module (openconnectsg-bookmarks.ps1) is not installed next to openconnectsg.ps1." -ForegroundColor Red
    Write-Host "       Run 'openconnectsg upgrade --force' in an administrator PowerShell to install the missing files." -ForegroundColor Yellow
    return 1
  }
  return (Do-Bookmark $Argv)
}

# --- Entry point dispatch ---
$action = if ($args.Count -ge 1) { [string]$args[0] } else { 'list' }
$a1     = if ($args.Count -ge 2) { [string]$args[1] } else { $null }
$a2     = if ($args.Count -ge 3) { [string]$args[2] } else { $null }

$exitCode = 0
try {
  switch ($action.ToLower()) {
    'list'         { Show-List (Get-Profiles) }
    'ls'           { Show-List (Get-Profiles) }
    'status'       { $exitCode = Do-Status     (Get-Profiles) $a1 }
    'connect'      { $ca = Get-ConnectArgs $a1 $a2; $exitCode = Do-Connect (Get-Profiles) $ca.Token $ca.Debug }
    'start'        { $ca = Get-ConnectArgs $a1 $a2; $exitCode = Do-Connect (Get-Profiles) $ca.Token $ca.Debug }
    'up'           { $ca = Get-ConnectArgs $a1 $a2; $exitCode = Do-Connect (Get-Profiles) $ca.Token $ca.Debug }
    'logs'         { $exitCode = Do-Logs       (Get-Profiles) @($args | Select-Object -Skip 1) }
    'log'          { $exitCode = Do-Logs       (Get-Profiles) @($args | Select-Object -Skip 1) }
    'event-init'   { Register-OcsEventInfra } # Internal: used by installer/setup wizard
    'disconnect'   { $exitCode = Do-Disconnect (Get-Profiles) $a1 }
    'stop'         { $exitCode = Do-Disconnect (Get-Profiles) $a1 }
    'down'         { $exitCode = Do-Disconnect (Get-Profiles) $a1 }
    'setup'        { $exitCode = Do-Setup @($args | Select-Object -Skip 1) }
    'add'          { $exitCode = Do-Setup @($args | Select-Object -Skip 1) }
    'install'      { $exitCode = Do-Setup @($args | Select-Object -Skip 1) } # Compatibility alias
    'alias'        { $exitCode = Do-Alias      (Get-Profiles) $a1 $a2 }
    'label'        { $exitCode = Do-Alias      (Get-Profiles) $a1 $a2 } # Compatibility alias
    'default'      { $exitCode = Do-Default    (Get-Profiles) $a1 }
    'remove'       { $exitCode = Do-Remove     (Get-Profiles) $a1 }
    'rm'           { $exitCode = Do-Remove     (Get-Profiles) $a1 }
    'delete'       { $exitCode = Do-Remove     (Get-Profiles) $a1 }
    'upgrade'      { $exitCode = Do-Upgrade    $a1 $a2 }
    'update'       { $exitCode = Do-Upgrade    $a1 $a2 }
    'uninstall'    { $exitCode = Do-Uninstall  $a1 }
    'un'           { $exitCode = Do-Uninstall  $a1 }
    'purge'        { $exitCode = Do-Uninstall  $a1 }
    'service-run'  { Do-ServiceRun $a1 } # Daemon runner invoked by Windows Service
    'bookmark'     { $exitCode = Invoke-BookmarkCommand @($args | Select-Object -Skip 1) }
    'bookmarks'    { $exitCode = Invoke-BookmarkCommand @($args | Select-Object -Skip 1) }
    'bm'           { $exitCode = Invoke-BookmarkCommand @($args | Select-Object -Skip 1) }
    'open'         { $exitCode = Invoke-BookmarkCommand (@('open') + @($args | Select-Object -Skip 1)) }
    'tray'         { $exitCode = Do-Tray }
    'gui'          { $exitCode = Do-Tray }
    'version'      { Show-Version }
    'banner'       { Show-Banner }
    '-v'           { Write-Host "openconnectsg $script:Version" }
    '--version'    { Write-Host "openconnectsg $script:Version" }
    'help'         { Show-Usage }
    '-h'           { Show-Usage }
    '--help'       { Show-Usage }
    default        { Write-Host "Error: Unknown command '$action'"; Show-Usage; $exitCode = 2 }
  }
} catch {
  Write-Host "Error: $($_.Exception.Message)"
  $exitCode = 1
}
exit $exitCode

