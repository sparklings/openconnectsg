#Requires -Version 5.1
<#
.SYNOPSIS
  openconnectsg host bookmarks: data layer, validation and storage (FR-01), CLI (FR-02), launcher engine (FR-03, FR-05).
.DESCRIPTION
  Dot-sourced by openconnectsg.ps1 (and by the tray GUI). This file only defines functions and constants;
  it has no side effects when loaded. Bookmarks never contain secrets (see docs/security-credentials.md).
.NOTES
  Save encoding: UTF-8 with BOM, CRLF line endings.
#>

$script:BmProtocols    = @('ssh', 'http', 'https', 'rdp')
$script:BmDefaultPorts = @{ ssh = 22; http = 80; https = 443; rdp = 3389 }
# Field whitelist: any other key is rejected (secret-looking keys get a dedicated message).
$script:BmFields       = @('id', 'name', 'host', 'port', 'protocol', 'path', 'vpnProfile', 'user', 'autoConnect', 'connectTimeout', 'description', 'tags', 'createdAt', 'sshKey')
$script:BmSecretKeys   = '(?i)^(pass(word|wd|phrase)?|pwd|pw|secret|token|apikey|api_key|credentials?)$'

# ============================================================================
#  Storage location (cascading resolution)
# ============================================================================
function Get-BookmarkStorePaths {
  # Ordered candidates. 'explicit'/'env' only exist when supplied.
  param([string]$File)
  $local   = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { Join-Path $env:USERPROFILE 'AppData\Local' }
  $common  = if ($env:ProgramData)  { $env:ProgramData }  else { 'C:\ProgramData' }
  $progs   = if ($env:ProgramFiles) { $env:ProgramFiles } else { 'C:\Program Files' }
  $list = New-Object System.Collections.ArrayList
  if ($File) { [void]$list.Add([pscustomobject]@{ Kind = 'explicit'; Path = $File }) }
  if ($env:OCSG_BOOKMARKS_FILE) { [void]$list.Add([pscustomobject]@{ Kind = 'env'; Path = $env:OCSG_BOOKMARKS_FILE }) }
  [void]$list.Add([pscustomobject]@{ Kind = 'user';   Path = (Join-Path $local  'OpenConnectSg\bookmarks.json') })
  [void]$list.Add([pscustomobject]@{ Kind = 'shared'; Path = (Join-Path $common 'OpenConnectSg\bookmarks.json') })
  [void]$list.Add([pscustomobject]@{ Kind = 'install'; Path = (Join-Path $progs 'OpenConnectSg\bookmarks.json') })
  return @($list)
}

function Resolve-BookmarkFile {
  # Read: first existing candidate (falls back to the user store). Write: explicit/env override, else the user store.
  param([string]$File, [switch]$ForWrite)
  $c = @(Get-BookmarkStorePaths -File $File)
  $first = $c[0]
  if ($first.Kind -eq 'explicit' -or $first.Kind -eq 'env') { return $first.Path }
  $user = $c | Where-Object { $_.Kind -eq 'user' } | Select-Object -First 1
  if ($ForWrite) { return $user.Path }
  foreach ($x in $c) { if (Test-Path -LiteralPath $x.Path) { return $x.Path } }
  return $user.Path
}

# ============================================================================
#  Record handling
# ============================================================================
function Get-BookmarkDefaultPort([string]$Protocol) {
  if ($Protocol -and $script:BmDefaultPorts.ContainsKey($Protocol.ToLower())) { return [int]$script:BmDefaultPorts[$Protocol.ToLower()] }
  return $null
}

function ConvertTo-BookmarkRecord {
  # Normalise any object / hashtable into the canonical record. Unknown keys are kept in .Extra for validation.
  param($Source)
  $props = @{}
  if ($Source -is [System.Collections.IDictionary]) { foreach ($k in $Source.Keys) { $props[[string]$k] = $Source[$k] } }
  else { foreach ($p in $Source.PSObject.Properties) { $props[$p.Name] = $p.Value } }
  $get = { param($n) $hit = $props.Keys | Where-Object { $_ -ieq $n } | Select-Object -First 1; if ($null -ne $hit) { $props[$hit] } else { $null } }
  $str = { param($v) if ($null -eq $v) { '' } else { ([string]$v).Trim() } }
  $proto = (& $str (& $get 'protocol')).ToLower()
  $portRaw = & $get 'port'
  $port = $null
  if ($null -ne $portRaw -and "$portRaw".Trim() -ne '') { $tmp = 0; if ([int]::TryParse("$portRaw".Trim(), [ref]$tmp)) { $port = $tmp } else { $port = "$portRaw" } }
  $acRaw = & $get 'autoConnect'
  $auto = $true
  if ($null -ne $acRaw) { if ($acRaw -is [bool]) { $auto = $acRaw } else { $auto = ("$acRaw" -match '^(1|true|yes|y|on)$') } }
  $toRaw = & $get 'connectTimeout'
  $timeout = 30
  if ($null -ne $toRaw -and "$toRaw".Trim() -ne '') { $t = 0; if ([int]::TryParse("$toRaw".Trim(), [ref]$t)) { $timeout = $t } else { $timeout = "$toRaw" } }
  $tagsRaw = & $get 'tags'
  $tags = @()
  if ($null -ne $tagsRaw) { $tags = @(@($tagsRaw) | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ }) }
  $known = @{}; foreach ($f in $script:BmFields) { $known[$f.ToLower()] = $true }
  $extra = @($props.Keys | Where-Object { -not $known.ContainsKey($_.ToLower()) })
  return [pscustomobject]@{
    id = (& $str (& $get 'id')); name = (& $str (& $get 'name')); host = (& $str (& $get 'host')); port = $port
    protocol = $proto; path = (& $str (& $get 'path')); vpnProfile = (& $str (& $get 'vpnProfile')); user = (& $str (& $get 'user'))
    autoConnect = $auto; connectTimeout = $timeout; description = (& $str (& $get 'description')); tags = $tags
    createdAt = (& $str (& $get 'createdAt')); sshKey = (& $str (& $get 'sshKey')); Extra = $extra
  }
}

function Test-BookmarkRecord {
  # Returns an array of error strings (empty = valid). $ProfileNames: registered profile names/aliases, or $null to skip the check.
  param($Record, [string[]]$ProfileNames = $null)
  $e = New-Object System.Collections.ArrayList
  $r = $Record
  $label = if ($r.name) { "'$($r.name)'" } else { '(unnamed)' }
  foreach ($x in @($r.Extra)) {
    if ($x -match $script:BmSecretKeys) { [void]$e.Add("${label}: field '$x' is not allowed - bookmarks must not store secrets (use SSH keys / the OS credential store)") }
    else { [void]$e.Add("${label}: unknown field '$x'") }
  }
  if (-not $r.name) { [void]$e.Add('name is required') }
  elseif ($r.name.Length -gt 64 -or $r.name -match '[\x00-\x1f"''`;$<>|&^%]') { [void]$e.Add("${label}: name must be 1-64 characters without control characters or quotes, backticks and ; $ < > | & ^ %") }
  if ($r.id -and $r.id -notmatch '^[A-Za-z0-9._-]{1,64}$') { [void]$e.Add("${label}: id must match [A-Za-z0-9._-]{1,64}") }
  if (-not $r.host) { [void]$e.Add("${label}: host is required") }
  elseif ($r.host.Length -gt 253 -or -not (Test-BookmarkHost $r.host)) { [void]$e.Add("${label}: host must be a host name or IP address (letters, digits, '.', '-', ':' only; no leading '-')") }
  if (-not $r.protocol) { [void]$e.Add("${label}: protocol is required (ssh, http, https, rdp)") }
  elseif ($script:BmProtocols -notcontains $r.protocol) { [void]$e.Add("${label}: protocol '$($r.protocol)' is not supported (ssh, http, https, rdp)") }
  if ($null -ne $r.port) {
    if ($r.port -isnot [int] -or $r.port -lt 1 -or $r.port -gt 65535) { [void]$e.Add("${label}: port must be a number between 1 and 65535") }
  }
  if (-not $r.vpnProfile) { [void]$e.Add("${label}: vpnProfile is required") }
  elseif ($null -ne $ProfileNames -and -not ($ProfileNames | Where-Object { $_ -ieq $r.vpnProfile })) {
    [void]$e.Add("${label}: vpnProfile '$($r.vpnProfile)' is not a registered profile (see: openconnectsg list)")
  }
  if ($r.user -and ($r.user -notmatch '^[A-Za-z0-9_@][A-Za-z0-9._@\\-]{0,63}$')) { [void]$e.Add("${label}: user may contain letters, digits and . _ @ \ - only (max 64, no leading '-')") }
  if ($r.path) {
    if ($r.path -notmatch '^/' -or $r.path -match '[\s\x00-\x1f"''`<>^|]') { [void]$e.Add("${label}: path must start with '/' and contain no spaces, quotes or control characters") }
    if ($r.protocol -in @('ssh', 'rdp')) { [void]$e.Add("${label}: path is only valid for http/https") }
  }
  if ($r.sshKey) {
    if ($r.protocol -and $r.protocol -ne 'ssh') { [void]$e.Add("${label}: sshKey is only valid for ssh") }
    if ($r.sshKey -match '[\x00-\x1f"''`<>|&;$%^*?]' -or $r.sshKey.StartsWith('-')) { [void]$e.Add("${label}: sshKey must be a plain file path (no quotes, control characters or shell characters)") }
  }
  if ($r.connectTimeout -isnot [int] -or $r.connectTimeout -lt 1 -or $r.connectTimeout -gt 600) { [void]$e.Add("${label}: connectTimeout must be 1-600 seconds") }
  if ($r.description.Length -gt 256 -or $r.description -match '[\x00-\x1f]') { [void]$e.Add("${label}: description must be at most 256 characters without control characters") }
  if (@($r.tags).Count -gt 16) { [void]$e.Add("${label}: at most 16 tags") }
  foreach ($t in @($r.tags)) { if ($t -notmatch '^[A-Za-z0-9._-]{1,32}$') { [void]$e.Add("${label}: tag '$t' must match [A-Za-z0-9._-]{1,32}") } }
  if ($r.createdAt) { $d = [DateTime]::MinValue; if (-not [DateTime]::TryParse($r.createdAt, [ref]$d)) { [void]$e.Add("${label}: createdAt is not a valid date") } }
  return @($e)
}

function Test-BookmarkHost([string]$HostName) {
  if ($HostName.StartsWith('-')) { return $false }
  $ip = $null
  if ([System.Net.IPAddress]::TryParse($HostName, [ref]$ip)) { return $true }
  return ($HostName -match '^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$')
}

function New-BookmarkId {
  param([string]$Name, [string[]]$ExistingIds = @())
  $slug = ($Name.ToLower() -replace '[^a-z0-9]+', '-').Trim('-')
  if ($slug.Length -gt 40) { $slug = $slug.Substring(0, 40).Trim('-') }
  if (-not $slug) { $slug = ([guid]::NewGuid().ToString('N')).Substring(0, 8) }
  $base = "bm-$slug"; $id = $base; $n = 2
  while ($ExistingIds | Where-Object { $_ -ieq $id }) { $id = "$base-$n"; $n++ }
  return $id
}

function Complete-BookmarkRecord {
  # Fill in generated/default values (id, createdAt, default port) on a normalised record.
  param($Record, [string[]]$ExistingIds = @())
  if (-not $Record.id) { $Record.id = New-BookmarkId $Record.name $ExistingIds }
  if (-not $Record.createdAt) { $Record.createdAt = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ') }
  if ($null -eq $Record.port) { $dp = Get-BookmarkDefaultPort $Record.protocol; if ($null -ne $dp) { $Record.port = $dp } }
  return $Record
}

# ============================================================================
#  Read / write
# ============================================================================
function Get-Bookmarks {
  # Returns normalised records (not validated). A missing or empty file yields an empty list.
  param([string]$File)
  $path = Resolve-BookmarkFile -File $File
  if (-not (Test-Path -LiteralPath $path)) { return @() }
  $text = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
  if ([string]::IsNullOrWhiteSpace($text)) { return @() }
  try { $json = ConvertFrom-Json -InputObject $text -ErrorAction Stop }
  catch { throw "Bookmark file is not valid JSON: $path ($($_.Exception.Message))" }
  if ($null -eq $json) { return @() }
  return @(@($json) | ForEach-Object { ConvertTo-BookmarkRecord $_ })
}

function ConvertTo-BookmarkJsonObject($r) {
  $o = [ordered]@{ id = $r.id; name = $r.name; host = $r.host }
  if ($null -ne $r.port) { $o.port = [int]$r.port }
  $o.protocol = $r.protocol
  if ($r.path) { $o.path = $r.path }
  $o.vpnProfile = $r.vpnProfile
  if ($r.user) { $o.user = $r.user }
  if ($r.sshKey) { $o.sshKey = $r.sshKey }
  $o.autoConnect = [bool]$r.autoConnect
  $o.connectTimeout = [int]$r.connectTimeout
  if ($r.description) { $o.description = $r.description }
  if (@($r.tags).Count -gt 0) { $o.tags = @($r.tags) }
  $o.createdAt = $r.createdAt
  return $o
}

function Save-Bookmarks {
  # Validates every record (incl. duplicate id/name) and writes the file atomically as UTF-8 without BOM.
  param($Bookmarks, [string]$File, [string[]]$ProfileNames = $null)
  $list = @($Bookmarks)
  $errors = New-Object System.Collections.ArrayList
  foreach ($r in $list) { foreach ($m in (Test-BookmarkRecord $r $ProfileNames)) { [void]$errors.Add($m) } }
  $dupId = @($list | Group-Object { $_.id.ToLower() } | Where-Object { $_.Count -gt 1 })
  foreach ($g in $dupId) { [void]$errors.Add("duplicate id '$($g.Name)'") }
  $dupName = @($list | Group-Object { $_.name.ToLower() } | Where-Object { $_.Count -gt 1 })
  foreach ($g in $dupName) { [void]$errors.Add("duplicate name '$($g.Name)'") }
  if ($errors.Count -gt 0) { throw ("Bookmark validation failed:`n  - " + (@($errors) -join "`n  - ")) }
  $path = Resolve-BookmarkFile -File $File -ForWrite
  $dir = Split-Path -Parent $path
  if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Force -Path $dir) }
  Set-BookmarkStoreAcl $dir
  $objs = @($list | ForEach-Object { ConvertTo-BookmarkJsonObject $_ })
  $json = if ($objs.Count -eq 0) { '[]' } else { ConvertTo-Json -InputObject $objs -Depth 5 }
  $tmp = "$path.tmp-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
  [System.IO.File]::WriteAllText($tmp, $json + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
  # The target may be locked for a moment (virus scanner, indexer, another reader): retry the atomic swap briefly.
  $done = $false; $lastError = $null
  for ($try = 1; $try -le 10 -and -not $done; $try++) {
    try {
      if (Test-Path -LiteralPath $path) { [System.IO.File]::Replace($tmp, $path, [NullString]::Value) } else { [System.IO.File]::Move($tmp, $path) }
      $done = $true
    } catch {
      $lastError = $_.Exception.Message
      Start-Sleep -Milliseconds (50 * $try)
    }
  }
  if (-not $done) {
    Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    throw "Could not write the bookmark file '$path': $lastError"
  }
  return $path
}

function Set-BookmarkStoreAcl {
  # The machine-wide store (ProgramData) is readable by everyone but writable by administrators only.
  param([string]$Directory)
  try {
    $common = if ($env:ProgramData) { $env:ProgramData } else { 'C:\ProgramData' }
    if (-not $Directory.StartsWith($common, [System.StringComparison]::OrdinalIgnoreCase)) { return }
    $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $admin) { return }
    & icacls $Directory /inheritance:r /grant '*S-1-5-18:(OI)(CI)F' /grant '*S-1-5-32-544:(OI)(CI)F' /grant '*S-1-5-32-545:(OI)(CI)RX' | Out-Null
  } catch { Write-Warning "Could not restrict permissions on ${Directory}: $($_.Exception.Message)" }
}

function Find-Bookmark {
  # Resolve <name|id>: exact id, exact name, then a unique substring of id/name/host.
  param($Bookmarks, [string]$Token)
  $list = @($Bookmarks)
  if ([string]::IsNullOrWhiteSpace($Token)) { throw 'Please specify a bookmark (name or id).' }
  $hit = @($list | Where-Object { $_.id -ieq $Token })
  if ($hit.Count -eq 1) { return $hit[0] }
  $hit = @($list | Where-Object { $_.name -ieq $Token })
  if ($hit.Count -eq 1) { return $hit[0] }
  if ($hit.Count -gt 1) { throw "Bookmark name '$Token' is ambiguous. Use the id: $((($hit | ForEach-Object { $_.id }) -join ', '))" }
  $pat = '*' + [System.Management.Automation.WildcardPattern]::Escape($Token) + '*'
  $hit = @($list | Where-Object { $_.id -like $pat -or $_.name -like $pat -or $_.host -like $pat })
  if ($hit.Count -eq 1) { return $hit[0] }
  if ($hit.Count -eq 0) { throw "No matching bookmark found: $Token" }
  throw "Multiple bookmarks match '$Token': $((($hit | ForEach-Object { $_.name }) -join ', '))"
}

function Resolve-BookmarkProfile {
  # Exact (case-insensitive) match of the mapped VPN on profile name or alias.
  param($Profiles, [string]$Vpn)
  $hit = @(@($Profiles) | Where-Object { $_.Name -ieq $Vpn -or ($_.Alias -and $_.Alias -ieq $Vpn) })
  if ($hit.Count -eq 1) { return $hit[0] }
  if ($hit.Count -gt 1) { throw "VPN '$Vpn' matches several profiles; use the full profile name: $((($hit | ForEach-Object { $_.Name }) -join ', '))" }
  return $null
}

function Get-ProfileReferenceNames {
  # Names and aliases usable as vpnProfile.
  param($Profiles)
  return @(@($Profiles) | ForEach-Object { $_.Name; if ($_.Alias) { $_.Alias } })
}

# ============================================================================
#  Display helpers (80-column TUI, East Asian wide characters count as 2 columns)
# ============================================================================
function Get-DisplayWidth([string]$Text) {
  $w = 0
  foreach ($ch in $Text.ToCharArray()) {
    $c = [int]$ch
    if (($c -ge 0x1100 -and $c -le 0x115F) -or ($c -ge 0x2E80 -and $c -le 0xA4CF) -or ($c -ge 0xAC00 -and $c -le 0xD7A3) -or
        ($c -ge 0xF900 -and $c -le 0xFAFF) -or ($c -ge 0xFE30 -and $c -le 0xFE6F) -or ($c -ge 0xFF00 -and $c -le 0xFF60) -or
        ($c -ge 0xFFE0 -and $c -le 0xFFE6)) { $w += 2 } else { $w += 1 }
  }
  return $w
}

function Format-DisplayCell {
  # Truncate (marker '~') or pad $Text to exactly $Width display columns.
  param([string]$Text, [int]$Width)
  if ($null -eq $Text) { $Text = '' }
  if ((Get-DisplayWidth $Text) -le $Width) { return $Text + (' ' * ($Width - (Get-DisplayWidth $Text))) }
  $sb = New-Object System.Text.StringBuilder
  $used = 0
  foreach ($ch in $Text.ToCharArray()) {
    $cw = Get-DisplayWidth ([string]$ch)
    if ($used + $cw -gt ($Width - 1)) { break }
    [void]$sb.Append($ch); $used += $cw
  }
  [void]$sb.Append('~'); $used += 1
  return $sb.ToString() + (' ' * [Math]::Max(0, $Width - $used))
}

function Write-BmRule([string]$Char = '-') { Write-Host (' ' + ($Char * 78)) -ForegroundColor DarkGray }
function Write-BmHeader([string]$Title) {
  Write-Host ''
  Write-BmRule '='
  Write-Host "  OpenConnectSg :: $Title" -ForegroundColor White
  Write-BmRule '='
}

# ============================================================================
#  Argument parsing
# ============================================================================
$script:BmValueOptions  = @{
  name = 'name'; host = 'host'; proto = 'protocol'; protocol = 'protocol'; vpn = 'vpn'; vpnprofile = 'vpn'; user = 'user'; port = 'port'
  desc = 'description'; description = 'description'; path = 'path'; tags = 'tags'; tag = 'tags'; key = 'sshKey'; sshkey = 'sshKey'
  timeout = 'connectTimeout'; connecttimeout = 'connectTimeout'; file = 'file'
}
$script:BmSwitchOptions = @{
  noautoconnect = 'noAutoConnect'; autoconnect = 'autoConnect'; force = 'force'; f = 'force'; yes = 'yes'; y = 'yes'
  noconnect = 'noConnect'; dryrun = 'dryRun'; nocheck = 'noCheck'
}

function ConvertFrom-BookmarkArgs {
  # Tokens: -Name x / --name x (value options), -Force / --dry-run (switches), everything else is positional.
  param([string[]]$Argv)
  $pos = New-Object System.Collections.ArrayList
  $opt = @{}; $sw = @{}
  $list = @($Argv | Where-Object { $null -ne $_ })
  for ($i = 0; $i -lt $list.Count; $i++) {
    $tok = [string]$list[$i]
    if ($tok -match '^--?[A-Za-z][A-Za-z-]*$') {
      $key = (($tok -replace '^-+', '').ToLower()) -replace '-', ''
      if ($script:BmSwitchOptions.ContainsKey($key)) { $sw[$script:BmSwitchOptions[$key]] = $true; continue }
      if ($script:BmValueOptions.ContainsKey($key)) {
        if ($i + 1 -ge $list.Count) { throw (New-Object System.ArgumentException("Option '$tok' needs a value")) }
        $i++
        $opt[$script:BmValueOptions[$key]] = [string]$list[$i]
        continue
      }
      throw (New-Object System.ArgumentException("Unknown option: $tok"))
    }
    [void]$pos.Add($tok)
  }
  return [pscustomobject]@{ Positional = @($pos); Options = $opt; Switches = $sw }
}

function Merge-BookmarkOptions {
  # Build a normalised record from an optional base record plus command-line overrides.
  param($Base, [hashtable]$Options, [hashtable]$Switches, $Profiles = @())
  $h = @{}
  if ($Base) { foreach ($f in $script:BmFields) { $h[$f] = $Base.$f } }
  foreach ($k in @('name', 'host', 'protocol', 'path', 'user', 'sshKey', 'description', 'port', 'connectTimeout')) {
    if ($Options.ContainsKey($k)) { $h[$k] = $Options[$k] }
  }
  if ($Options.ContainsKey('vpn')) { $h['vpnProfile'] = $Options['vpn'] }
  if ($Options.ContainsKey('tags')) { $h['tags'] = @($Options['tags'] -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
  if ($Switches.ContainsKey('autoConnect')) { $h['autoConnect'] = $true }
  if ($Switches.ContainsKey('noAutoConnect')) { $h['autoConnect'] = $false }
  # Changing the protocol without an explicit port moves the port to the new protocol's default.
  if ($Base -and $Options.ContainsKey('protocol') -and -not $Options.ContainsKey('port')) {
    $oldDefault = Get-BookmarkDefaultPort $Base.protocol
    if ($null -ne $oldDefault -and "$($Base.port)" -eq "$oldDefault") { $h['port'] = $null }
  }
  $rec = ConvertTo-BookmarkRecord $h
  $p = Resolve-BookmarkProfile $Profiles $rec.vpnProfile
  if ($p) { $rec.vpnProfile = $p.Name }
  return $rec
}

# ============================================================================
#  Interactive input (separate functions so tests can mock them)
# ============================================================================
function Read-BookmarkInput {
  param([string]$Prompt, [string]$Default = '')
  $label = if ($Default) { "$Prompt [$Default]" } else { $Prompt }
  $v = Read-Host "  $label"
  if ($null -eq $v) { throw 'Input was aborted.' }
  $v = $v.Trim()
  if ($v -eq '') { return $Default }
  return $v
}

function Read-BookmarkField {
  param([string]$Prompt, [string]$Default = '', [scriptblock]$Validate = $null)
  for ($n = 0; $n -lt 3; $n++) {
    $v = Read-BookmarkInput $Prompt $Default
    if (-not $Validate) { return $v }
    $msg = & $Validate $v
    if (-not $msg) { return $v }
    Write-Host "  ! $msg" -ForegroundColor Yellow
  }
  throw 'Too many invalid inputs; aborted.'
}

function Read-BookmarkWizard {
  # Prompts for every field (Enter keeps the default / current value). Returns @{Options; Switches}.
  param($Base = $null, $Profiles = @())
  $d = $Base
  $opt = @{}; $sw = @{}
  $profs = @($Profiles)
  $defVpn = ''
  if ($d -and $d.vpnProfile) { $defVpn = $d.vpnProfile }
  else {
    $dp = @($profs | Where-Object { $_.IsDefault })
    if ($dp.Count -eq 1) { $defVpn = $dp[0].Name } elseif ($profs.Count -eq 1) { $defVpn = $profs[0].Name }
  }
  $dName = if ($d) { $d.name } else { '' }
  $opt.name = Read-BookmarkField 'Name' $dName {
    param($v)
    if (-not $v) { 'name is required' }
    elseif ($v.Length -gt 64 -or $v -match '[\x00-\x1f"''`;$<>|&^%]') { 'name: 1-64 characters, no quotes or shell characters' }
  }
  $dHost = if ($d) { $d.host } else { '' }
  $opt.host = Read-BookmarkField 'Host (name or IP)' $dHost {
    param($v)
    if (-not $v -or $v.Length -gt 253 -or -not (Test-BookmarkHost $v)) { 'host must be a host name or IP address' }
  }
  $dProto = if ($d -and $d.protocol) { $d.protocol } else { 'ssh' }
  $opt.protocol = (Read-BookmarkField 'Protocol (ssh/http/https/rdp)' $dProto {
    param($v)
    if ($script:BmProtocols -notcontains $v.ToLower()) { 'protocol must be ssh, http, https or rdp' }
  }).ToLower()
  $defPort = ''
  if ($d -and $d.protocol -eq $opt.protocol -and $null -ne $d.port) { $defPort = "$($d.port)" } else { $defPort = "$(Get-BookmarkDefaultPort $opt.protocol)" }
  $opt.port = Read-BookmarkField 'Port' $defPort {
    param($v)
    $n = 0
    if (-not [int]::TryParse($v, [ref]$n) -or $n -lt 1 -or $n -gt 65535) { 'port must be 1-65535' }
  }
  if ($profs.Count -gt 0) { Write-Host ('  Registered VPN profiles: ' + ((Get-ProfileReferenceNames $profs) -join ', ')) -ForegroundColor DarkGray }
  $opt.vpn = Read-BookmarkField 'VPN profile' $defVpn {
    param($v)
    if (-not (Resolve-BookmarkProfile $profs $v)) { "'$v' is not a registered profile (see: openconnectsg list)" }
  }
  $dUser = if ($d) { $d.user } else { '' }
  $opt.user = Read-BookmarkField 'User (optional)' $dUser {
    param($v)
    if ($v -and $v -notmatch '^[A-Za-z0-9_@][A-Za-z0-9._@\\-]{0,63}$') { 'user: letters, digits and . _ @ \ - only' }
  }
  if ($opt.protocol -in @('http', 'https')) {
    $dPath = if ($d) { $d.path } else { '' }
    $opt.path = Read-BookmarkField 'URL path (optional, e.g. /login)' $dPath {
      param($v)
      if ($v -and ($v -notmatch '^/' -or $v -match '[\s\x00-\x1f"''`<>^|]')) { "path must start with '/' and contain no spaces or quotes" }
    }
  }
  if ($opt.protocol -eq 'ssh') {
    $dKey = if ($d) { $d.sshKey } else { '' }
    $opt.sshKey = Read-BookmarkField 'SSH key file (optional)' $dKey {
      param($v)
      if ($v -and ($v -match '[\x00-\x1f"''`<>|&;$%^*?]' -or $v.StartsWith('-'))) { 'sshKey must be a plain file path' }
    }
  }
  $dDesc = if ($d) { $d.description } else { '' }
  $opt.description = Read-BookmarkField 'Description (optional)' $dDesc
  $dTags = if ($d) { (@($d.tags) -join ',') } else { '' }
  $opt.tags = Read-BookmarkField 'Tags (comma separated, optional)' $dTags
  $dTimeout = if ($d) { "$($d.connectTimeout)" } else { '30' }
  $opt.connectTimeout = Read-BookmarkField 'VPN connect timeout (seconds)' $dTimeout {
    param($v)
    $n = 0
    if (-not [int]::TryParse($v, [ref]$n) -or $n -lt 1 -or $n -gt 600) { 'timeout must be 1-600' }
  }
  $dAuto = if ($d -and -not $d.autoConnect) { 'n' } else { 'y' }
  $ac = Read-BookmarkField 'Connect the VPN automatically when needed? (y/n)' $dAuto {
    param($v)
    if ($v -notmatch '^(y|yes|n|no)$') { 'answer y or n' }
  }
  if ($ac -match '^(n|no)$') { $sw.noAutoConnect = $true } else { $sw.autoConnect = $true }
  return [pscustomobject]@{ Options = $opt; Switches = $sw }
}

# ============================================================================
#  Launch plan (what `open` would start)
# ============================================================================
function ConvertTo-ProcessArgString {
  # Join arguments into a Windows command line; arguments with white space are double-quoted
  # (validated records contain no quotes, so no escaping is needed).
  param([string[]]$Arguments)
  return (@($Arguments | ForEach-Object { if ($_ -eq '' -or $_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' ')
}

function Get-BookmarkUrlHost([string]$HostName) {
  if ($HostName -match ':' -and $HostName -notmatch '^\[') { return "[$HostName]" }
  return $HostName
}

function Get-BookmarkLaunchPlan {
  # $UseWindowsTerminal: $true/$false to force, $null to detect wt.exe.
  param($Record, $UseWindowsTerminal = $null)
  $r = $Record
  $port = if ($null -ne $r.port) { [int]$r.port } else { [int](Get-BookmarkDefaultPort $r.protocol) }
  $plan = [ordered]@{ Protocol = $r.protocol; TargetHost = $r.host; Port = $port; Kind = 'process'; FilePath = ''; Arguments = @(); ArgumentString = ''; Url = ''; Display = '' }
  switch ($r.protocol) {
    'ssh' {
      $target = if ($r.user) { "$($r.user)@$($r.host)" } else { $r.host }
      $sshArgs = @('-p', "$port")
      if ($r.sshKey) { $sshArgs += @('-i', $r.sshKey) }
      $sshArgs += $target
      if ($null -eq $UseWindowsTerminal) { $UseWindowsTerminal = [bool](Get-Command 'wt.exe' -ErrorAction SilentlyContinue) }
      if ($UseWindowsTerminal) { $plan.FilePath = 'wt.exe'; $plan.Arguments = @('new-tab', '--title', $r.name, 'ssh') + $sshArgs }
      else { $plan.FilePath = 'ssh.exe'; $plan.Arguments = $sshArgs }
    }
    { $_ -eq 'http' -or $_ -eq 'https' } {
      $defaultPort = Get-BookmarkDefaultPort $r.protocol
      $portPart = if ($port -ne $defaultPort) { ":$port" } else { '' }
      $plan.Kind = 'url'
      $plan.Url = "$($r.protocol)://$(Get-BookmarkUrlHost $r.host)$portPart$($r.path)"
    }
    'rdp' {
      $plan.FilePath = 'mstsc.exe'
      $plan.Arguments = @("/v:$(Get-BookmarkUrlHost $r.host):$port")
    }
    default { throw "Unsupported protocol: $($r.protocol)" }
  }
  $plan.Arguments = @($plan.Arguments)
  if ($plan.Kind -eq 'url') { $plan.Display = "open $($plan.Url)" }
  else {
    $plan.ArgumentString = ConvertTo-ProcessArgString $plan.Arguments
    $plan.Display = "$($plan.FilePath) $($plan.ArgumentString)"
  }
  return [pscustomobject]$plan
}

# ============================================================================
#  CLI: openconnectsg bookmark | bm | open
# ============================================================================
function Show-BookmarkUsage {
  $usage = @'

Usage:
  openconnectsg bookmark list [--tag <tag>]        List bookmarks (alias: ls)
  openconnectsg bookmark add [options]             Add a bookmark (interactive wizard without -Name)
  openconnectsg bookmark edit <name|id> [options]  Change fields (interactive when no option is given)
  openconnectsg bookmark remove <name|id> [-Force] Remove a bookmark (alias: rm)
  openconnectsg bookmark show <name|id>            Show details and the mapped VPN status
  openconnectsg open <name|id> [--no-connect] [--dry-run] [--no-check] [--yes]
                                                   Connect the mapped VPN if needed, then start the client
  Alias: bm = bookmark, bookmark open = open

Options (add / edit):
  -Name <n>  -Host <h>  -Proto ssh|http|https|rdp  -Vpn <profile>  -Port <p>  -User <u>
  -Desc <text>  -Path </p> (http/https)  -Key <ssh key file>  -Tags a,b  -Timeout <sec>
  -AutoConnect | -NoAutoConnect   -File <bookmarks.json>

Store: --file > OCSG_BOOKMARKS_FILE > %LOCALAPPDATA% > %ProgramData% > %ProgramFiles%
'@
  Write-Host $usage
}

function Show-BookmarkList {
  param($Bookmarks, [string]$StorePath, $Profiles = @())
  $list = @($Bookmarks)
  Write-BmHeader "Bookmarks ($($list.Count))"
  if ($list.Count -eq 0) {
    Write-Host '  No bookmarks. Add one: openconnectsg bookmark add' -ForegroundColor Yellow
    Write-Host "  Store: $StorePath" -ForegroundColor DarkGray
    Write-BmRule '='
    Write-Host ''
    return
  }
  Write-Host ('  ' + (Format-DisplayCell 'ID' 12) + ' ' + (Format-DisplayCell 'NAME' 14) + ' ' + (Format-DisplayCell 'TARGET' 20) + ' ' + (Format-DisplayCell 'PROTO' 5) + ' ' + (Format-DisplayCell 'VPN' 14) + ' AUTO') -ForegroundColor Cyan
  Write-BmRule '-'
  foreach ($b in $list) {
    $target = "$($b.host):$($b.port)"
    $auto = if ($b.autoConnect) { 'yes' } else { 'no' }
    $vp = Resolve-BookmarkProfile $Profiles $b.vpnProfile
    $vpn = if ($vp -and $vp.Alias) { $vp.Alias } else { $b.vpnProfile }
    Write-Host ('  ' + (Format-DisplayCell $b.id 12) + ' ' + (Format-DisplayCell $b.name 14) + ' ' + (Format-DisplayCell $target 20) + ' ' + (Format-DisplayCell $b.protocol 5) + ' ' + (Format-DisplayCell $vpn 14) + ' ' + $auto)
  }
  Write-BmRule '-'
  Write-Host "  Store: $StorePath" -ForegroundColor DarkGray
  Write-BmRule '='
  Write-Host ''
}

function Show-BookmarkDetail {
  param($Bookmark, $Profiles = @())
  $b = $Bookmark
  $p = Resolve-BookmarkProfile $Profiles $b.vpnProfile
  $state = if (-not $p) { 'NOT REGISTERED' } elseif ($p.Status -eq 'Running') { 'Running (connected)' } else { "$($p.Status)" }
  $stColor = if (-not $p) { 'Red' } elseif ($p.Status -eq 'Running') { 'Green' } else { 'Yellow' }
  Write-BmHeader "Bookmark: $($b.name)"
  Write-Host ("  {0,-13}: {1}" -f 'ID', $b.id)
  Write-Host ("  {0,-13}: {1}" -f 'Name', $b.name)
  Write-Host ("  {0,-13}: {1}:{2}  ({3})" -f 'Target', $b.host, $b.port, $b.protocol)
  if ($b.user) { Write-Host ("  {0,-13}: {1}" -f 'User', $b.user) }
  if ($b.path) { Write-Host ("  {0,-13}: {1}" -f 'Path', $b.path) }
  if ($b.sshKey) { Write-Host ("  {0,-13}: {1}" -f 'SSH key', $b.sshKey) }
  Write-Host ("  {0,-13}: {1}" -f 'VPN profile', $b.vpnProfile) -NoNewline
  Write-Host "   [$state]" -ForegroundColor $stColor
  Write-Host ("  {0,-13}: {1} (timeout {2}s)" -f 'Auto connect', $(if ($b.autoConnect) { 'yes' } else { 'no' }), $b.connectTimeout)
  if ($b.description) { Write-Host ("  {0,-13}: {1}" -f 'Description', $b.description) }
  if (@($b.tags).Count -gt 0) { Write-Host ("  {0,-13}: {1}" -f 'Tags', (@($b.tags) -join ', ')) }
  Write-Host ("  {0,-13}: {1}" -f 'Created', $b.createdAt)
  $plan = Get-BookmarkLaunchPlan $b
  Write-Host ("  {0,-13}: {1}" -f 'Launch', $plan.Display) -ForegroundColor DarkCyan
  Write-BmRule '='
  Write-Host ''
}

function Do-Bookmark {
  # $Argv = arguments after the sub-command word (bookmark|bm|open). Returns an exit code: 0 ok, 1 error, 2 usage.
  param([string[]]$Argv = @(), $Profiles = $null, [hashtable]$Deps = @{})
  try {
    $argv = @($Argv | Where-Object { $null -ne $_ })
    $sub = 'list'; $rest = @($argv)
    if ($argv.Count -ge 1 -and $argv[0] -notmatch '^-') { $sub = ([string]$argv[0]).ToLower(); $rest = @($argv | Select-Object -Skip 1) }
    elseif ($argv.Count -ge 1 -and $argv[0] -match '^-{1,2}(h|help|\?)$') { $sub = 'help'; $rest = @() }
    $a = ConvertFrom-BookmarkArgs $rest
    $file = if ($a.Options.ContainsKey('file')) { $a.Options['file'] } else { $null }
    if ($null -eq $Profiles) { $Profiles = if (Get-Command Get-Profiles -ErrorAction SilentlyContinue) { @(Get-Profiles) } else { @() } }
    $Profiles = @($Profiles)
    $names = Get-ProfileReferenceNames $Profiles

    switch ($sub) {
      { $_ -eq 'list' -or $_ -eq 'ls' } {
        $all = @(Get-Bookmarks -File $file)
        if ($a.Options.ContainsKey('tags')) { $t = $a.Options['tags']; $all = @($all | Where-Object { @($_.tags) -contains $t }) }
        Show-BookmarkList $all (Resolve-BookmarkFile -File $file) $Profiles
        return 0
      }
      { $_ -eq 'add' -or $_ -eq 'new' } {
        $existing = @(Get-Bookmarks -File $file)
        $opt = $a.Options; $sw = $a.Switches
        if (-not $opt.ContainsKey('name')) {
          Write-BmHeader 'New bookmark'
          $w = Read-BookmarkWizard $null $Profiles
          $opt = $w.Options; $sw = $w.Switches
        }
        $rec = Merge-BookmarkOptions $null $opt $sw $Profiles
        $rec = Complete-BookmarkRecord $rec @($existing | ForEach-Object { $_.id })
        $saved = Save-Bookmarks -Bookmarks (@($existing) + $rec) -File $file -ProfileNames $names
        Write-Host "  Bookmark added: $($rec.name) ($($rec.id))  -> $saved" -ForegroundColor Green
        return 0
      }
      { $_ -eq 'edit' -or $_ -eq 'set' } {
        if ($a.Positional.Count -lt 1) { throw (New-Object System.ArgumentException('Syntax: openconnectsg bookmark edit <name|id> [options]')) }
        $existing = @(Get-Bookmarks -File $file)
        $target = Find-Bookmark $existing $a.Positional[0]
        $opt = $a.Options; $sw = $a.Switches
        $changed = (@($opt.Keys | Where-Object { $_ -ne 'file' }).Count + $sw.Count)
        if ($changed -eq 0) {
          Write-BmHeader "Edit bookmark: $($target.name)"
          Write-Host '  (Enter keeps the current value)' -ForegroundColor DarkGray
          $w = Read-BookmarkWizard $target $Profiles
          $opt = $w.Options; $sw = $w.Switches
        }
        $rec = Merge-BookmarkOptions $target $opt $sw $Profiles
        $rec.id = $target.id; $rec.createdAt = $target.createdAt
        $out = @($existing | ForEach-Object { if ($_.id -ieq $target.id) { $rec } else { $_ } })
        $saved = Save-Bookmarks -Bookmarks $out -File $file -ProfileNames $names
        Write-Host "  Bookmark updated: $($rec.name) ($($rec.id))  -> $saved" -ForegroundColor Green
        return 0
      }
      { $_ -eq 'remove' -or $_ -eq 'rm' -or $_ -eq 'delete' -or $_ -eq 'del' } {
        if ($a.Positional.Count -lt 1) { throw (New-Object System.ArgumentException('Syntax: openconnectsg bookmark remove <name|id> [-Force]')) }
        $existing = @(Get-Bookmarks -File $file)
        $target = Find-Bookmark $existing $a.Positional[0]
        Write-Host "  Remove bookmark: $($target.name) ($($target.id))  $($target.host):$($target.port) via $($target.vpnProfile)" -ForegroundColor Yellow
        if (-not ($a.Switches.ContainsKey('force') -or $a.Switches.ContainsKey('yes'))) {
          $ans = Read-BookmarkInput 'Remove this bookmark? [y/N]' 'n'
          if ($ans -notmatch '^(y|yes)$') { Write-Host '  Cancelled.' -ForegroundColor DarkGray; return 0 }
        }
        $out = @($existing | Where-Object { $_.id -ine $target.id })
        $saved = Save-Bookmarks -Bookmarks $out -File $file -ProfileNames $names
        Write-Host "  Bookmark removed: $($target.name)  -> $saved" -ForegroundColor Green
        return 0
      }
      { $_ -eq 'show' -or $_ -eq 'info' } {
        if ($a.Positional.Count -lt 1) { throw (New-Object System.ArgumentException('Syntax: openconnectsg bookmark show <name|id>')) }
        $target = Find-Bookmark @(Get-Bookmarks -File $file) $a.Positional[0]
        Show-BookmarkDetail $target $Profiles
        return 0
      }
      'open' {
        if ($a.Positional.Count -lt 1) { throw (New-Object System.ArgumentException('Syntax: openconnectsg open <name|id> [--no-connect] [--dry-run] [--no-check] [--yes]')) }
        $target = Find-Bookmark @(Get-Bookmarks -File $file) $a.Positional[0]
        return (Do-BookmarkOpen $target $Profiles $a.Switches $Deps)
      }
      'help' { Show-BookmarkUsage; return 0 }
      default { Write-Host "Error: Unknown bookmark command '$sub'" -ForegroundColor Red; Show-BookmarkUsage; return 2 }
    }
  } catch [System.ArgumentException] {
    Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red
    Show-BookmarkUsage
    return 2
  } catch {
    Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red
    return 1
  }
}

# ============================================================================
#  Launcher engine (FR-03, FR-05): tunnel state, auto connect, reachability, client start
# ============================================================================
function Get-OpenConnectAdapters {
  # Names of the "OpenConnect Tunnel" adapters that are up (.NET API: a few ms, no CIM).
  return @([System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | Where-Object {
      $_.Description -like 'OpenConnect Tunnel*' -and $_.OperationalStatus -eq 'Up' } | ForEach-Object { $_.Name })
}

function Get-ProfileTunnelState {
  # Connected = service Running AND the tunnel adapter (named after the gateway host) is up.
  # Returns Connected | Connecting | Disconnected. $Adapters: names of up adapters (null = query the system).
  param($Profile, $Adapters = $null)
  $st = [string]$Profile.Status
  if ($st -ne 'Running') {
    if ($st -match 'Pending') { return 'Connecting' }
    return 'Disconnected'
  }
  if ($null -eq $Adapters) { $Adapters = Get-OpenConnectAdapters }
  $all = @($Adapters)
  $gw = ([string]$Profile.Server) -replace ':\d+$', ''
  $hit = @($all | Where-Object { $_ -eq $gw -or $_ -like "$gw *" })
  if ($hit.Count -gt 0 -or $all.Count -eq 1) { return 'Connected' }
  return 'Connecting'
}

function Test-TcpPort {
  # True when a TCP connection to host:port succeeds within $TimeoutMs.
  param([string]$HostName, [int]$Port, [int]$TimeoutMs = 3000)
  $c = New-Object System.Net.Sockets.TcpClient
  try {
    $iar = $c.BeginConnect($HostName, $Port, $null, $null)
    if (-not $iar.AsyncWaitHandle.WaitOne($TimeoutMs, $false)) { return $false }
    $c.EndConnect($iar)
    return $c.Connected
  } catch { return $false }
  finally { $c.Close() }
}

function Invoke-BookmarkVpnConnect {
  # Connects the profile. Non-admin: only the `connect` step is elevated (UAC, hidden window); the caller stays unelevated.
  param([string]$ProfileName, [bool]$IsAdmin)
  if ($IsAdmin) {
    $r = @(Do-Connect @(Get-Profiles) $ProfileName $false)
    $code = $r | Where-Object { $_ -is [int] } | Select-Object -Last 1
    if ($null -eq $code) { return 0 }
    return [int]$code
  }
  $self = Join-Path $PSScriptRoot 'openconnectsg.ps1'
  if (-not (Test-Path $self) -and $binDir) { $self = Join-Path $binDir 'openconnectsg.ps1' }
  if (-not (Test-Path $self)) { throw "openconnectsg.ps1 not found next to the bookmarks module ($PSScriptRoot)" }
  $argStr = "-NoProfile -ExecutionPolicy Bypass -File `"$self`" connect `"$ProfileName`""
  try { $p = Start-Process powershell.exe -Verb RunAs -WindowStyle Hidden -ArgumentList $argStr -PassThru -Wait }
  catch { throw "Elevation was cancelled or failed: $($_.Exception.Message)" }
  return [int]$p.ExitCode
}

function Start-BookmarkClient {
  param($Plan)
  # URLs go through explorer.exe so the browser starts with the normal user's rights even when this process is elevated (tray).
  if ($Plan.Kind -eq 'url') { Start-Process -FilePath 'explorer.exe' -ArgumentList $Plan.Url }
  else { Start-Process -FilePath $Plan.FilePath -ArgumentList $Plan.ArgumentString -WindowStyle Normal }
}

function Get-BookmarkOpenDeps {
  # Side-effecting operations as replaceable script blocks (tests substitute fakes).
  param([hashtable]$Override = @{})
  $d = @{
    IsAdmin        = { Test-IsAdmin }
    GetProfiles    = { @(Get-Profiles) }
    GetTunnelState = { param($p) Get-ProfileTunnelState $p }
    Connect        = { param($name, $admin) Invoke-BookmarkVpnConnect $name $admin }
    TestPort       = { param($h, $port) Test-TcpPort $h $port 3000 }
    Launch         = { param($plan) Start-BookmarkClient $plan }
    Confirm        = { param($question) ((Read-BookmarkInput "$question [y/N]" 'n') -match '^(y|yes)$') }
    Sleep          = { param($ms) Start-Sleep -Milliseconds $ms }
  }
  foreach ($k in $Override.Keys) { $d[$k] = $Override[$k] }
  return $d
}

function Write-BmStep([string]$Text, [string]$Color = 'Gray') { Write-Host "  $Text" -ForegroundColor $Color }

function Do-BookmarkOpen {
  # Returns 0 when the client was started (or, with --dry-run, when the plan was printed); 1 on any failure.
  param($Bookmark, $Profiles = @(), [hashtable]$Switches = @{}, [hashtable]$Deps = @{})
  $b = $Bookmark
  $dep = Get-BookmarkOpenDeps $Deps
  $dry = $Switches.ContainsKey('dryRun')
  $plan = Get-BookmarkLaunchPlan $b
  $profiles = @($Profiles)
  $p = Resolve-BookmarkProfile $profiles $b.vpnProfile
  if (-not $p) { throw "VPN profile '$($b.vpnProfile)' of bookmark '$($b.name)' is not registered (see: openconnectsg list)" }
  $state = & $dep.GetTunnelState $p
  $others = @($profiles | Where-Object { $_.Name -ne $p.Name -and $_.Status -eq 'Running' })
  $isAdmin = [bool](& $dep.IsAdmin)
  $mayConnect = ($b.autoConnect -and -not $Switches.ContainsKey('noConnect'))

  Write-BmHeader "Open: $($b.name)"
  Write-BmStep ("{0,-12}: {1} ({2})" -f 'Bookmark', $b.name, $b.id) 'White'
  Write-BmStep ("{0,-12}: {1}  [{2}]" -f 'VPN profile', $p.Name, $state) 'White'
  Write-BmStep ("{0,-12}: {1}:{2}  ({3})" -f 'Target', $b.host, $plan.Port, $b.protocol) 'White'

  if ($dry) {
    Write-Host ''
    Write-BmStep 'Plan:' 'Cyan'
    if ($state -eq 'Connected') { Write-BmStep "1. VPN already connected - skip" }
    elseif ($state -eq 'Connecting') { Write-BmStep "1. VPN is starting - wait up to $($b.connectTimeout)s" }
    elseif ($mayConnect) {
      Write-BmStep "1. Connect VPN '$($p.Name)' (timeout $($b.connectTimeout)s; UAC prompt: $(if ($isAdmin) { 'no' } else { 'yes' }))"
      foreach ($o in $others) { Write-BmStep "   single-tunnel: '$($o.Name)' is connected and would be disconnected (asks first unless --yes)" 'Yellow' }
    } else { Write-BmStep "1. VPN not connected and $(if ($Switches.ContainsKey('noConnect')) { '--no-connect' } else { 'autoConnect=false' }): would stop here (exit 1)" 'Yellow' }
    if ($Switches.ContainsKey('noCheck')) { Write-BmStep '2. Reachability check skipped (--no-check)' } else { Write-BmStep "2. Check TCP $($b.host):$($plan.Port)" }
    Write-BmStep "3. Launch: $($plan.Display)" 'DarkCyan'
    Write-Host ''
    Write-BmStep 'Dry run: nothing was connected or started.' 'Yellow'
    Write-BmRule '='
    return 0
  }

  # --- 1. tunnel ---------------------------------------------------------
  if ($state -eq 'Disconnected') {
    if (-not $mayConnect) {
      $why = if ($Switches.ContainsKey('noConnect')) { '--no-connect was given' } else { 'autoConnect is off for this bookmark' }
      Write-BmStep "VPN '$($p.Name)' is not connected and $why - nothing started." 'Yellow'
      Write-BmStep "Connect first: openconnectsg connect $($p.Name)" 'DarkGray'
      Write-BmRule '='
      return 1
    }
    if ($others.Count -gt 0 -and -not $Switches.ContainsKey('yes')) {
      $names = ($others | ForEach-Object { $_.Name }) -join ', '
      if (-not (& $dep.Confirm "Single-tunnel policy: '$names' is connected and will be disconnected. Switch to '$($p.Name)'?")) {
        Write-BmStep "Cancelled; the existing tunnel ($names) was kept." 'Yellow'
        Write-BmRule '='
        return 1
      }
    }
    Write-BmStep "Connecting VPN '$($p.Name)'$(if (-not $isAdmin) { ' (approve the UAC prompt)' }) ..." 'Cyan'
    $code = & $dep.Connect $p.Name $isAdmin
    if ($code -ne 0) {
      Write-BmStep "VPN connect failed (exit code $code)." 'Red'
      Write-BmStep "Details: openconnectsg logs $($p.Name)   |   openconnectsg connect $($p.Name) --debug" 'DarkGray'
      Write-BmRule '='
      return 1
    }
  }
  if ($state -ne 'Connected') {
    $ok = $false
    for ($i = 0; $i -lt [int]$b.connectTimeout; $i++) {
      $cur = Resolve-BookmarkProfile @(& $dep.GetProfiles) $b.vpnProfile
      if ($cur -and (& $dep.GetTunnelState $cur) -eq 'Connected') { $ok = $true; break }
      & $dep.Sleep 1000
    }
    if (-not $ok) {
      Write-BmStep "VPN '$($p.Name)' did not reach the Connected state within $($b.connectTimeout)s." 'Red'
      Write-BmStep 'Possible causes: slow gateway, authentication problem, tunnel adapter not created (Wintun).' 'DarkGray'
      Write-BmStep "Details: openconnectsg logs $($p.Name)   |   openconnectsg connect $($p.Name) --debug" 'DarkGray'
      Write-BmRule '='
      return 1
    }
    Write-BmStep 'VPN tunnel is up.' 'Green'
  } else { Write-BmStep 'VPN already connected.' 'Green' }

  # --- 2. reachability -----------------------------------------------------
  if (-not $Switches.ContainsKey('noCheck')) {
    if (-not (& $dep.TestPort $b.host $plan.Port)) {
      Write-BmStep "Cannot reach $($b.host):$($plan.Port) through the tunnel." 'Red'
      Write-BmStep 'Possible causes: host is down, a firewall blocks the port, the route to this host is not pushed by the VPN (split tunnel), or the port is wrong.' 'DarkGray'
      Write-BmStep 'Check the route in the tray (Route lookup) or retry with --no-check to start the client anyway.' 'DarkGray'
      Write-BmRule '='
      return 1
    }
    Write-BmStep "$($b.host):$($plan.Port) is reachable." 'Green'
  }

  # --- 3. launch -----------------------------------------------------------
  try { & $dep.Launch $plan }
  catch {
    Write-BmStep "Could not start the client: $($_.Exception.Message)" 'Red'
    Write-BmRule '='
    return 1
  }
  Write-BmStep "Started: $($plan.Display)" 'Green'
  Write-BmRule '='
  return 0
}
