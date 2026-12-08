#Requires -Version 5.1
# Bookmark data layer (#6, FR-01): storage resolution, normalisation, validation, read/write.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'helpers\OcsTestHelper.ps1')
. (Join-Path (Get-OcsRepoRoot) 'src\openconnectsg-bookmarks.ps1')

function New-TestDir { $d = Join-Path ([System.IO.Path]::GetTempPath()) ('ocs-bm-' + [guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Force $d | Out-Null; return $d }
function New-Rec($o) {
  $base = @{ name = 'Prod Web 01'; host = '10.20.1.15'; protocol = 'ssh'; vpnProfile = 'seoul-dc'; user = 'ubuntu' }
  foreach ($k in $o.Keys) { $base[$k] = $o[$k] }
  return (ConvertTo-BookmarkRecord $base)
}

Describe 'Storage resolution (cascading)' {
  $d = New-TestDir
  $old = @{ L = $env:LOCALAPPDATA; P = $env:ProgramData; F = $env:ProgramFiles; E = $env:OCSG_BOOKMARKS_FILE }
  $env:LOCALAPPDATA = Join-Path $d 'local'; $env:ProgramData = Join-Path $d 'common'; $env:ProgramFiles = Join-Path $d 'progs'
  $env:OCSG_BOOKMARKS_FILE = $null; Remove-Item Env:OCSG_BOOKMARKS_FILE -ErrorAction SilentlyContinue

  It 'lists explicit, env, user, shared and install candidates in priority order' {
    $env:OCSG_BOOKMARKS_FILE = 'C:\x\env.json'
    try { (@(Get-BookmarkStorePaths -File 'C:\x\a.json') | ForEach-Object { $_.Kind }) -join ',' | Should Be 'explicit,env,user,shared,install' }
    finally { Remove-Item Env:OCSG_BOOKMARKS_FILE }
  }

  It 'falls back to the user store when nothing exists' {
    Resolve-BookmarkFile | Should Be (Join-Path $env:LOCALAPPDATA 'OpenConnectSg\bookmarks.json')
  }

  It 'reads the shared store when the user store is missing' {
    $sh = Join-Path $env:ProgramData 'OpenConnectSg\bookmarks.json'
    New-Item -ItemType Directory -Force (Split-Path $sh) | Out-Null; Set-Content $sh '[]'
    Resolve-BookmarkFile | Should Be $sh
  }

  It 'always writes to the user store (copy-on-write) unless a file is given' {
    Resolve-BookmarkFile -ForWrite | Should Be (Join-Path $env:LOCALAPPDATA 'OpenConnectSg\bookmarks.json')
    Resolve-BookmarkFile -File 'C:\x\a.json' -ForWrite | Should Be 'C:\x\a.json'
  }

  It 'prefers the user store over the shared store once it exists' {
    $u = Join-Path $env:LOCALAPPDATA 'OpenConnectSg\bookmarks.json'
    New-Item -ItemType Directory -Force (Split-Path $u) | Out-Null; Set-Content $u '[]'
    Resolve-BookmarkFile | Should Be $u
  }

  It 'honours the OCSG_BOOKMARKS_FILE override for reads and writes' {
    $env:OCSG_BOOKMARKS_FILE = 'C:\x\env.json'
    try { Resolve-BookmarkFile | Should Be 'C:\x\env.json'; Resolve-BookmarkFile -ForWrite | Should Be 'C:\x\env.json' }
    finally { Remove-Item Env:OCSG_BOOKMARKS_FILE }
  }

  $env:LOCALAPPDATA = $old.L; $env:ProgramData = $old.P; $env:ProgramFiles = $old.F
  Remove-Item $d -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'ConvertTo-BookmarkRecord (normalisation)' {
  It 'applies defaults: autoConnect true, connectTimeout 30, empty tags' {
    $r = New-Rec @{}
    $r.autoConnect | Should Be $true
    $r.connectTimeout | Should Be 30
    @($r.tags).Count | Should Be 0
  }
  It 'lower-cases the protocol and trims text' {
    (New-Rec @{ protocol = ' SSH '; name = '  Web  ' }).protocol | Should Be 'ssh'
    (New-Rec @{ name = '  Web  ' }).name | Should Be 'Web'
  }
  It 'keeps a numeric port as int and a non-numeric port as text for validation' {
    (New-Rec @{ port = '2222' }).port | Should Be 2222
    (New-Rec @{ port = 'abc' }).port | Should Be 'abc'
  }
  It 'collects unknown keys in Extra' {
    @((New-Rec @{ foo = 1 }).Extra) | Should Be @('foo')
  }
  It 'treats property names case-insensitively' {
    (ConvertTo-BookmarkRecord ([pscustomobject]@{ NAME = 'A'; HOST = 'h'; Protocol = 'ssh'; VPNPROFILE = 'v' })).vpnProfile | Should Be 'v'
  }
}

Describe 'Test-BookmarkRecord (validation)' {
  It 'accepts a complete valid record' {
    @(Test-BookmarkRecord (New-Rec @{ port = 22 }) @('seoul-dc')).Count | Should Be 0
  }
  foreach ($f in 'name', 'host', 'protocol', 'vpnProfile') {
    It "requires $f" {
      $r = New-Rec @{}; $r.$f = ''
      (@(Test-BookmarkRecord $r) -join ' ') | Should Match $f
    }
  }
  It 'rejects an unsupported protocol' {
    (@(Test-BookmarkRecord (New-Rec @{ protocol = 'telnet' })) -join ' ') | Should Match 'not supported'
  }
  foreach ($p in 'ssh', 'http', 'https', 'rdp') {
    It "accepts protocol $p" { @(Test-BookmarkRecord (New-Rec @{ protocol = $p; user = '' })).Count | Should Be 0 }
  }
  foreach ($port in 0, 65536, -1) {
    It "rejects port $port" { (@(Test-BookmarkRecord (New-Rec @{ port = $port })) -join ' ') | Should Match 'port' }
  }
  It 'accepts the port boundaries 1 and 65535' {
    @(Test-BookmarkRecord (New-Rec @{ port = 1 })).Count | Should Be 0
    @(Test-BookmarkRecord (New-Rec @{ port = 65535 })).Count | Should Be 0
  }
  It 'rejects a non-numeric port' {
    (@(Test-BookmarkRecord (New-Rec @{ port = 'abc' })) -join ' ') | Should Match 'port'
  }
  It 'checks the mapped VPN against the registered profiles (name or alias, case-insensitive)' {
    @(Test-BookmarkRecord (New-Rec @{}) @('SEOUL-DC')).Count | Should Be 0
    (@(Test-BookmarkRecord (New-Rec @{ vpnProfile = 'ghost' }) @('seoul-dc')) -join ' ') | Should Match 'not a registered profile'
  }
  It 'skips the profile check when no profile list is given' {
    @(Test-BookmarkRecord (New-Rec @{ vpnProfile = 'ghost' })).Count | Should Be 0
  }

  # ---- security: command injection / secrets (#25) ----
  foreach ($bad in '-oProxyCommand=calc', 'a;calc', 'a b', 'a&b', 'a|b', 'host`whoami', '$(calc)', 'a"b', "a'b", '-h', 'a/b') {
    It "rejects the host '$bad'" { (@(Test-BookmarkRecord (New-Rec @{ host = $bad })) -join ' ') | Should Match 'host' }
  }
  foreach ($ok in 'wiki.internal.corp', '10.20.1.15', 'srv-01', '::1', '2001:db8::1', 'a') {
    It "accepts the host '$ok'" { @(Test-BookmarkRecord (New-Rec @{ host = $ok })).Count | Should Be 0 }
  }
  foreach ($bad in '-oProxyCommand=x', 'a b', 'a;b', 'a|b', 'a"b') {
    It "rejects the user '$bad'" { (@(Test-BookmarkRecord (New-Rec @{ user = $bad })) -join ' ') | Should Match 'user' }
  }
  It 'accepts domain and e-mail style user names' {
    @(Test-BookmarkRecord (New-Rec @{ user = 'CORP\alice' })).Count | Should Be 0
    @(Test-BookmarkRecord (New-Rec @{ user = 'alice@corp.example' })).Count | Should Be 0
  }
  It 'rejects names with shell metacharacters or control characters' {
    foreach ($n in 'a;b', 'a"b', 'a$b', "a`tb", 'a|b') { (@(Test-BookmarkRecord (New-Rec @{ name = $n })) -join ' ') | Should Match 'name' }
  }
  It 'accepts Korean and spaced names' {
    @(Test-BookmarkRecord (New-Rec @{ name = '운영 웹서버 01' })).Count | Should Be 0
  }
  It 'rejects URL paths that do not start with / or contain spaces / quotes' {
    foreach ($p in 'dashboard', '/a b', '/a"b', "/a'b", '/a<b') { (@(Test-BookmarkRecord (New-Rec @{ protocol = 'https'; user = ''; path = $p })) -join ' ') | Should Match 'path' }
    @(Test-BookmarkRecord (New-Rec @{ protocol = 'https'; user = ''; path = '/dashboard.action?x=1&y=2#top' })).Count | Should Be 0
  }
  It 'allows path only for http/https and sshKey only for ssh' {
    (@(Test-BookmarkRecord (New-Rec @{ path = '/x' })) -join ' ') | Should Match 'path is only valid'
    (@(Test-BookmarkRecord (New-Rec @{ protocol = 'https'; user = ''; sshKey = 'C:\k\id' })) -join ' ') | Should Match 'sshKey is only valid'
  }
  foreach ($key in 'password', 'Password', 'passphrase', 'token', 'secret', 'apiKey', 'pwd') {
    It "refuses to store a '$key' field" {
      $h = @{ name = 'x'; host = 'h'; protocol = 'ssh'; vpnProfile = 'v' }; $h[$key] = 'hunter2'
      (@(Test-BookmarkRecord (ConvertTo-BookmarkRecord $h)) -join ' ') | Should Match 'must not store secrets'
    }
  }
  It 'rejects other unknown fields' {
    (@(Test-BookmarkRecord (New-Rec @{ colour = 'red' })) -join ' ') | Should Match "unknown field 'colour'"
  }
  It 'validates sshKey as a plain path' {
    foreach ($k in '-oProxyCommand=x', 'C:\k"id', 'C:\k;id') { (@(Test-BookmarkRecord (New-Rec @{ sshKey = $k })) -join ' ') | Should Match 'sshKey' }
    @(Test-BookmarkRecord (New-Rec @{ sshKey = 'C:\Users\me\.ssh\id_ed25519' })).Count | Should Be 0
  }
  It 'validates tags, timeout and description' {
    (@(Test-BookmarkRecord (New-Rec @{ tags = @('ok', 'bad tag') })) -join ' ') | Should Match 'tag'
    (@(Test-BookmarkRecord (New-Rec @{ connectTimeout = 0 })) -join ' ') | Should Match 'connectTimeout'
    (@(Test-BookmarkRecord (New-Rec @{ connectTimeout = 601 })) -join ' ') | Should Match 'connectTimeout'
    (@(Test-BookmarkRecord (New-Rec @{ description = ('x' * 257) })) -join ' ') | Should Match 'description'
  }
}

Describe 'Defaults, ids and lookup' {
  It 'assigns the protocol default port' {
    foreach ($kv in @(@('ssh', 22), @('http', 80), @('https', 443), @('rdp', 3389))) {
      (Complete-BookmarkRecord (New-Rec @{ protocol = $kv[0] })).port | Should Be $kv[1]
    }
  }
  It 'keeps an explicit port' { (Complete-BookmarkRecord (New-Rec @{ port = 2222 })).port | Should Be 2222 }
  It 'generates a bm- id slug and a UTC createdAt' {
    $r = Complete-BookmarkRecord (New-Rec @{ name = 'Prod Web Server 01' })
    $r.id | Should Be 'bm-prod-web-server-01'
    $r.createdAt | Should Match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$'
  }
  It 'makes generated ids unique' {
    New-BookmarkId 'Web' @('bm-web', 'bm-web-2') | Should Be 'bm-web-3'
  }
  It 'falls back to a random id for names without ASCII letters' {
    New-BookmarkId '운영서버' @() | Should Match '^bm-[0-9a-f]{8}$'
  }

  $list = @(
    (Complete-BookmarkRecord (New-Rec @{ name = 'Prod Web 01'; host = '10.0.0.1' })),
    (Complete-BookmarkRecord (New-Rec @{ name = 'Prod DB 01'; host = '10.0.0.2' })),
    (Complete-BookmarkRecord (New-Rec @{ name = 'Wiki'; host = 'wiki.corp'; protocol = 'https'; user = '' })))
  It 'finds by exact id' { (Find-Bookmark $list 'bm-wiki').name | Should Be 'Wiki' }
  It 'finds by exact name (case-insensitive)' { (Find-Bookmark $list 'prod db 01').host | Should Be '10.0.0.2' }
  It 'finds by a unique substring' { (Find-Bookmark $list 'wiki.co').name | Should Be 'Wiki' }
  It 'reports ambiguous substrings' { { Find-Bookmark $list 'prod' } | Should Throw 'Multiple bookmarks' }
  It 'reports unknown bookmarks' { { Find-Bookmark $list 'zzz' } | Should Throw 'No matching bookmark' }
  It 'reports an empty token' { { Find-Bookmark $list '' } | Should Throw 'specify a bookmark' }
}

Describe 'Save-Bookmarks / Get-Bookmarks (round trip)' {
  $d = New-TestDir
  $f = Join-Path $d 'sub\bm.json'

  It 'returns an empty list for a missing file' { @(Get-Bookmarks -File $f).Count | Should Be 0 }

  It 'creates the directory and writes UTF-8 without BOM' {
    $r = Complete-BookmarkRecord (New-Rec @{ name = '운영 서버' })
    [void](Save-Bookmarks @($r) -File $f)
    $b = [System.IO.File]::ReadAllBytes($f)
    ($b[0] -eq 0xEF -and $b[1] -eq 0xBB) | Should Be $false
    [System.Text.Encoding]::UTF8.GetString($b) | Should Match '운영 서버'
  }

  It 'round-trips a single record as a JSON array' {
    $r = Complete-BookmarkRecord (New-Rec @{ name = 'One' })
    [void](Save-Bookmarks @($r) -File $f)
    (Get-Content -Raw $f).TrimStart() | Should Match '^\['
    $back = @(Get-Bookmarks -File $f)
    $back.Count | Should Be 1
    $back[0].name | Should Be 'One'
    $back[0].port | Should Be 22
    $back[0].autoConnect | Should Be $true
  }

  It 'round-trips several records with tags, path and description' {
    $a = Complete-BookmarkRecord (New-Rec @{ name = 'A'; tags = @('prod', 'web'); description = 'Node 1' })
    $b = Complete-BookmarkRecord (New-Rec @{ name = 'B'; protocol = 'https'; user = ''; path = '/dashboard.action'; autoConnect = $false; connectTimeout = 15 })
    [void](Save-Bookmarks @($a, $b) -File $f)
    $back = @(Get-Bookmarks -File $f)
    $back.Count | Should Be 2
    (@($back[0].tags) -join ',') | Should Be 'prod,web'
    $back[1].path | Should Be '/dashboard.action'
    $back[1].autoConnect | Should Be $false
    $back[1].connectTimeout | Should Be 15
  }

  It 'waits for a briefly locked target file and then saves (no data loss, no temp files left)' {
    $ok = Complete-BookmarkRecord (New-Rec @{ name = 'Locked' })
    [void](Save-Bookmarks @($ok) -File $f)
    $marker = "$f.locked"
    $job = Start-Job -ArgumentList $f, $marker -ScriptBlock {
      param($p, $m)
      $fs = [System.IO.File]::Open($p, 'Open', 'Read', 'None')
      Set-Content $m 'x'
      Start-Sleep -Milliseconds 700
      $fs.Close()
    }
    try {
      $n = 0
      while (-not (Test-Path $marker) -and $n -lt 100) { Start-Sleep -Milliseconds 100; $n++ }
      $two = Complete-BookmarkRecord (New-Rec @{ name = 'Second' }) @($ok.id)
      [void](Save-Bookmarks @($ok, $two) -File $f)
    } finally { [void](Wait-Job $job -Timeout 20); Remove-Job $job -Force; Remove-Item $marker -ErrorAction SilentlyContinue }
    @(Get-Bookmarks -File $f).Count | Should Be 2
    @(Get-ChildItem (Split-Path $f) -Filter ((Split-Path $f -Leaf) + '.tmp-*')).Count | Should Be 0
  }

  It 'writes an empty list as []' {
    [void](Save-Bookmarks @() -File $f)
    @(Get-Bookmarks -File $f).Count | Should Be 0
    (Get-Content -Raw $f).Trim() | Should Be '[]'
  }

  It 'refuses to save invalid records and leaves the existing file untouched' {
    $ok = Complete-BookmarkRecord (New-Rec @{ name = 'Keep' })
    [void](Save-Bookmarks @($ok) -File $f)
    $before = Get-Content -Raw $f
    $bad = Complete-BookmarkRecord (New-Rec @{ name = 'Bad'; host = 'a;calc' })
    { Save-Bookmarks @($ok, $bad) -File $f } | Should Throw 'validation failed'
    (Get-Content -Raw $f) | Should Be $before
  }

  It 'refuses duplicate ids and names' {
    $a = Complete-BookmarkRecord (New-Rec @{ name = 'Dup' })
    $b = Complete-BookmarkRecord (New-Rec @{ name = 'dup'; id = 'bm-other' })
    { Save-Bookmarks @($a, $b) -File $f } | Should Throw 'duplicate name'
    $c = Complete-BookmarkRecord (New-Rec @{ name = 'Other'; id = $a.id })
    { Save-Bookmarks @($a, $c) -File $f } | Should Throw 'duplicate id'
  }

  It 'refuses an unregistered VPN profile when the profile list is supplied' {
    $a = Complete-BookmarkRecord (New-Rec @{ name = 'X'; vpnProfile = 'ghost' })
    { Save-Bookmarks @($a) -File $f -ProfileNames @('seoul-dc') } | Should Throw 'not a registered profile'
  }

  It 'reports invalid JSON with the file path' {
    Set-Content $f '{ not json' -Encoding UTF8
    { Get-Bookmarks -File $f } | Should Throw 'not valid JSON'
  }

  It 'reads a hand-written file (BOM, single object, mixed case keys)' {
    $json = '{ "Name": "Hand", "Host": "h.example", "Protocol": "SSH", "vpnProfile": "v" }'
    [System.IO.File]::WriteAllText($f, $json, (New-Object System.Text.UTF8Encoding($true)))
    $r = @(Get-Bookmarks -File $f)
    $r.Count | Should Be 1
    $r[0].protocol | Should Be 'ssh'
  }

  It 'never writes secret-like keys, even if a record carried them' {
    $a = Complete-BookmarkRecord (New-Rec @{ name = 'S'; password = 'x' })
    { Save-Bookmarks @($a) -File $f } | Should Throw 'must not store secrets'
  }

  Remove-Item $d -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'Resolve-BookmarkProfile / Get-ProfileReferenceNames' {
  $profiles = @(
    [pscustomobject]@{ Name = 'openconnect_alice_vpn1'; Alias = 'seoul-dc' },
    [pscustomobject]@{ Name = 'openconnect_bob_vpn2'; Alias = '' })
  It 'matches by alias (case-insensitive)' { (Resolve-BookmarkProfile $profiles 'SEOUL-DC').Name | Should Be 'openconnect_alice_vpn1' }
  It 'matches by exact profile name' { (Resolve-BookmarkProfile $profiles 'openconnect_bob_vpn2').Name | Should Be 'openconnect_bob_vpn2' }
  It 'does not substring-match' { Resolve-BookmarkProfile $profiles 'seoul' | Should BeNullOrEmpty }
  It 'lists names and aliases as valid references' { (Get-ProfileReferenceNames $profiles).Count | Should Be 3 }
}
