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
  if (Test-Path -LiteralPath $path) { [System.IO.File]::Replace($tmp, $path, [NullString]::Value) } else { [System.IO.File]::Move($tmp, $path) }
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
