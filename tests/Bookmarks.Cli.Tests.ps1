#Requires -Version 5.1
# Bookmark CLI (#7, FR-02): argument parsing, table rendering, launch plan, CRUD commands, dispatcher integration.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'helpers\OcsTestHelper.ps1')
. (Join-Path (Get-OcsRepoRoot) 'src\openconnectsg-bookmarks.ps1')

# Scripted answers for the interactive wizard (replaces the Read-Host wrapper for this file).
$global:BmAnswers = New-Object System.Collections.Queue
function Read-BookmarkInput {
  param([string]$Prompt, [string]$Default = '')
  if ($global:BmAnswers.Count -eq 0) { throw "unexpected prompt: $Prompt" }
  $v = [string]$global:BmAnswers.Dequeue()
  if ($v -eq '') { return $Default }
  return $v
}

function New-TestFile { Join-Path ([System.IO.Path]::GetTempPath()) ('ocs-bmcli-' + [guid]::NewGuid().ToString('N') + '.json') }
$script:profs = @(
  [pscustomobject]@{ Index = 1; Name = 'seoul-dc'; Alias = 'seoul'; Status = 'Running'; IsDefault = $true },
  [pscustomobject]@{ Index = 2; Name = 'corp-vpn'; Alias = ''; Status = 'Stopped'; IsDefault = $false }
)

function Invoke-Bm {
  param([string[]]$A)
  $deps = @{ IsAdmin = { $true }; GetTunnelState = { param($p) if ($p.Status -eq 'Running') { 'Connected' } else { 'Disconnected' } } }
  $all = @(& { Do-Bookmark -Argv $A -Profiles $script:profs -Deps $deps } *>&1)
  $rc = @($all | Where-Object { $_ -is [int] }) | Select-Object -Last 1
  $text = ($all | Where-Object { $_ -isnot [int] } | Out-String)
  return [pscustomobject]@{ Rc = $rc; Text = $text }
}

Describe 'ConvertFrom-BookmarkArgs' {
  It 'separates positional arguments, value options and switches' {
    $a = ConvertFrom-BookmarkArgs @('web', '-Host', '10.0.0.1', '--dry-run', '-Force', '-Proto', 'ssh')
    $a.Positional -join ',' | Should Be 'web'
    $a.Options['host'] | Should Be '10.0.0.1'
    $a.Options['protocol'] | Should Be 'ssh'
    $a.Switches['dryRun'] | Should Be $true
    $a.Switches['force'] | Should Be $true
  }
  It 'accepts one or two leading dashes and any case' {
    (ConvertFrom-BookmarkArgs @('--NAME', 'x')).Options['name'] | Should Be 'x'
    (ConvertFrom-BookmarkArgs @('-no-connect')).Switches['noConnect'] | Should Be $true
    (ConvertFrom-BookmarkArgs @('--NoCheck')).Switches['noCheck'] | Should Be $true
  }
  It 'maps option aliases' {
    $a = ConvertFrom-BookmarkArgs @('-Desc', 'd', '-Key', 'k', '-Timeout', '9', '-Tag', 'a')
    $a.Options['description'] | Should Be 'd'
    $a.Options['sshKey'] | Should Be 'k'
    $a.Options['connectTimeout'] | Should Be '9'
    $a.Options['tags'] | Should Be 'a'
  }
  It 'rejects unknown options and missing values as usage errors' {
    { ConvertFrom-BookmarkArgs @('-Bogus') } | Should Throw 'Unknown option'
    { ConvertFrom-BookmarkArgs @('-Host') } | Should Throw 'needs a value'
  }
}

Describe 'Display width helpers' {
  It 'counts Hangul and CJK characters as two columns' {
    Get-DisplayWidth 'abc' | Should Be 3
    Get-DisplayWidth (-join [char[]](0xC6B4, 0xC601)) | Should Be 4
  }
  It 'pads and truncates to the exact display width' {
    (Format-DisplayCell 'ab' 5).Length | Should Be 5
    (Get-DisplayWidth (Format-DisplayCell 'abcdefghij' 5)) | Should Be 5
    (Format-DisplayCell 'abcdefghij' 5) | Should Be 'abcd~'
    $ko = -join [char[]](0xC6B4, 0xC601, 0xC6F9, 0xC11C, 0xBC84)
    (Get-DisplayWidth (Format-DisplayCell $ko 7)) | Should Be 7
    (Get-DisplayWidth (Format-DisplayCell $ko 6)) | Should Be 6
  }
}

Describe 'Merge-BookmarkOptions' {
  It 'builds a record from options and resolves the VPN alias to the profile name' {
    $r = Merge-BookmarkOptions $null @{ name = 'web'; host = 'h.example'; protocol = 'ssh'; vpn = 'seoul'; tags = 'a, b' } @{} $script:profs
    $r.vpnProfile | Should Be 'seoul-dc'
    (@($r.tags) -join ',') | Should Be 'a,b'
    $r.autoConnect | Should Be $true
  }
  It 'applies -NoAutoConnect and keeps untouched fields on edit' {
    $base = ConvertTo-BookmarkRecord @{ id = 'bm-x'; name = 'web'; host = 'h'; protocol = 'ssh'; vpnProfile = 'seoul-dc'; user = 'u'; port = 2222; createdAt = '2026-01-01T00:00:00Z' }
    $r = Merge-BookmarkOptions $base @{ description = 'new' } @{ noAutoConnect = $true } $script:profs
    $r.user | Should Be 'u'
    $r.port | Should Be 2222
    $r.description | Should Be 'new'
    $r.autoConnect | Should Be $false
  }
  It 'moves the port to the new protocol default when the protocol changes' {
    $base = ConvertTo-BookmarkRecord @{ id = 'bm-x'; name = 'web'; host = 'h'; protocol = 'ssh'; vpnProfile = 'seoul-dc'; port = 22 }
    (Merge-BookmarkOptions $base @{ protocol = 'rdp' } @{} $script:profs).port | Should BeNullOrEmpty
    (Merge-BookmarkOptions $base @{ protocol = 'rdp'; port = '3390' } @{} $script:profs).port | Should Be 3390
  }
}

Describe 'Get-BookmarkLaunchPlan' {
  It 'ssh in Windows Terminal: new-tab with title, port, key and user@host' {
    $r = ConvertTo-BookmarkRecord @{ name = 'Prod Web 01'; host = '10.20.1.15'; protocol = 'ssh'; vpnProfile = 'v'; user = 'ubuntu'; port = 2200; sshKey = 'C:\keys\id_ed25519' }
    $p = Get-BookmarkLaunchPlan $r $true
    $p.FilePath | Should Be 'wt.exe'
    $p.Display | Should Be 'wt.exe new-tab --title "Prod Web 01" ssh -p 2200 -i C:\keys\id_ed25519 ubuntu@10.20.1.15'
  }
  It 'ssh without Windows Terminal: ssh.exe -p <port> host' {
    $r = ConvertTo-BookmarkRecord @{ name = 'n'; host = 'h.example'; protocol = 'ssh'; vpnProfile = 'v' }
    $p = Get-BookmarkLaunchPlan $r $false
    $p.FilePath | Should Be 'ssh.exe'
    $p.Display | Should Be 'ssh.exe -p 22 h.example'
  }
  It 'https omits the default port and appends the path; other ports are kept' {
    $r = ConvertTo-BookmarkRecord @{ name = 'n'; host = 'wiki.corp'; protocol = 'https'; vpnProfile = 'v'; path = '/dash.action' }
    (Get-BookmarkLaunchPlan $r).Url | Should Be 'https://wiki.corp/dash.action'
    $r2 = ConvertTo-BookmarkRecord @{ name = 'n'; host = 'wiki.corp'; protocol = 'http'; vpnProfile = 'v'; port = 8080 }
    (Get-BookmarkLaunchPlan $r2).Url | Should Be 'http://wiki.corp:8080'
    (Get-BookmarkLaunchPlan $r2).Kind | Should Be 'url'
  }
  It 'rdp uses mstsc /v:host:port; IPv6 hosts are bracketed' {
    $r = ConvertTo-BookmarkRecord @{ name = 'n'; host = '10.0.0.9'; protocol = 'rdp'; vpnProfile = 'v' }
    $p = Get-BookmarkLaunchPlan $r
    $p.FilePath | Should Be 'mstsc.exe'
    $p.Display | Should Be 'mstsc.exe /v:10.0.0.9:3389'
    $r6 = ConvertTo-BookmarkRecord @{ name = 'n'; host = 'fd00::1'; protocol = 'rdp'; vpnProfile = 'v' }
    (Get-BookmarkLaunchPlan $r6).Arguments[0] | Should Be '/v:[fd00::1]:3389'
  }
  It 'quotes only arguments that contain white space' {
    ConvertTo-ProcessArgString @('a', 'b c', '-p', '22') | Should Be 'a "b c" -p 22'
  }
}

Describe 'Do-Bookmark (CRUD)' {
  It 'list on a missing store shows the empty hint and exits 0' {
    $f = New-TestFile
    $r = Invoke-Bm @('list', '-File', $f)
    $r.Rc | Should Be 0
    $r.Text | Should Match 'No bookmarks'
  }

  It 'add (inline) stores a normalised record and defaults id/port/createdAt' {
    $f = New-TestFile
    $r = Invoke-Bm @('add', '-Name', 'Web 01', '-Host', '10.0.0.5', '-Proto', 'ssh', '-Vpn', 'seoul', '-User', 'ubuntu', '-File', $f)
    $r.Rc | Should Be 0
    $b = @(Get-Bookmarks -File $f)
    $b.Count | Should Be 1
    $b[0].id | Should Be 'bm-web-01'
    $b[0].port | Should Be 22
    $b[0].vpnProfile | Should Be 'seoul-dc'
    $b[0].createdAt | Should Match '^\d{4}-\d\d-\d\dT'
    Remove-Item $f
  }

  It 'add rejects an unregistered VPN and a duplicate name cleanly (exit 1, nothing extra written)' {
    $f = New-TestFile
    (Invoke-Bm @('add', '-Name', 'a', '-Host', 'h', '-Proto', 'ssh', '-Vpn', 'nosuch', '-File', $f)).Rc | Should Be 1
    Test-Path $f | Should Be $false
    [void](Invoke-Bm @('add', '-Name', 'a', '-Host', 'h', '-Proto', 'ssh', '-Vpn', 'seoul', '-File', $f))
    $dup = Invoke-Bm @('add', '-Name', 'A', '-Host', 'h2', '-Proto', 'ssh', '-Vpn', 'seoul', '-File', $f)
    $dup.Rc | Should Be 1
    $dup.Text | Should Match 'duplicate'
    @(Get-Bookmarks -File $f).Count | Should Be 1
    Remove-Item $f
  }

  It 'add reports unknown options as a usage error (exit 2)' {
    $f = New-TestFile
    (Invoke-Bm @('add', '-Bogus', 'x', '-File', $f)).Rc | Should Be 2
  }

  It 'add runs the interactive wizard when -Name is missing' {
    $f = New-TestFile
    # name, host, protocol, port, vpn, user, sshKey, description, tags, timeout, autoConnect
    foreach ($a in @('Wiz Host', 'wiz.example', 'ssh', '', 'seoul', 'admin', '', 'wizard made', 'x,y', '', 'n')) { $global:BmAnswers.Enqueue($a) }
    $r = Invoke-Bm @('add', '-File', $f)
    $r.Rc | Should Be 0
    $b = @(Get-Bookmarks -File $f)[0]
    $b.name | Should Be 'Wiz Host'
    $b.port | Should Be 22
    $b.user | Should Be 'admin'
    (@($b.tags) -join ',') | Should Be 'x,y'
    $b.connectTimeout | Should Be 30
    $b.autoConnect | Should Be $false
    $global:BmAnswers.Count | Should Be 0
    Remove-Item $f
  }

  It 'wizard re-prompts on an invalid value' {
    $f = New-TestFile
    foreach ($a in @('Retry', 'bad host!', 'ok.example', 'ssh', '', 'seoul', '', '', '', '', '', 'y')) { $global:BmAnswers.Enqueue($a) }
    (Invoke-Bm @('add', '-File', $f)).Rc | Should Be 0
    @(Get-Bookmarks -File $f)[0].host | Should Be 'ok.example'
    Remove-Item $f
  }

  It 'edit changes only the given fields and keeps id and createdAt' {
    $f = New-TestFile
    [void](Invoke-Bm @('add', '-Name', 'Web', '-Host', 'h1', '-Proto', 'ssh', '-Vpn', 'seoul', '-File', $f))
    $before = @(Get-Bookmarks -File $f)[0]
    $r = Invoke-Bm @('edit', 'Web', '-Host', 'h2', '-Desc', 'moved', '-File', $f)
    $r.Rc | Should Be 0
    $after = @(Get-Bookmarks -File $f)[0]
    $after.host | Should Be 'h2'
    $after.description | Should Be 'moved'
    $after.id | Should Be $before.id
    $after.createdAt | Should Be $before.createdAt
    $after.port | Should Be 22
    Remove-Item $f
  }

  It 'edit can rename and refuses a rename that collides with another bookmark' {
    $f = New-TestFile
    [void](Invoke-Bm @('add', '-Name', 'One', '-Host', 'h1', '-Proto', 'ssh', '-Vpn', 'seoul', '-File', $f))
    [void](Invoke-Bm @('add', '-Name', 'Two', '-Host', 'h2', '-Proto', 'ssh', '-Vpn', 'seoul', '-File', $f))
    (Invoke-Bm @('edit', 'bm-one', '-Name', 'Uno', '-File', $f)).Rc | Should Be 0
    (Invoke-Bm @('edit', 'bm-two', '-Name', 'uno', '-File', $f)).Rc | Should Be 1
    (@(Get-Bookmarks -File $f) | ForEach-Object { $_.name }) -join ',' | Should Be 'Uno,Two'
    Remove-Item $f
  }

  It 'edit without options is interactive and Enter keeps the current values' {
    $f = New-TestFile
    [void](Invoke-Bm @('add', '-Name', 'Keep', '-Host', 'h1', '-Proto', 'ssh', '-Vpn', 'seoul', '-User', 'bob', '-File', $f))
    foreach ($a in @('', 'h9', '', '', '', '', '', '', '', '', '')) { $global:BmAnswers.Enqueue($a) }
    (Invoke-Bm @('edit', 'Keep', '-File', $f)).Rc | Should Be 0
    $b = @(Get-Bookmarks -File $f)[0]
    $b.host | Should Be 'h9'
    $b.user | Should Be 'bob'
    $b.name | Should Be 'Keep'
    Remove-Item $f
  }

  It 'remove asks for confirmation (N cancels, y deletes) and -Force skips the prompt' {
    $f = New-TestFile
    foreach ($n in 'A', 'B', 'C') { [void](Invoke-Bm @('add', '-Name', $n, '-Host', 'h', '-Proto', 'ssh', '-Vpn', 'seoul', '-File', $f)) }
    $global:BmAnswers.Enqueue('')
    (Invoke-Bm @('remove', 'A', '-File', $f)).Rc | Should Be 0
    @(Get-Bookmarks -File $f).Count | Should Be 3
    $global:BmAnswers.Enqueue('y')
    (Invoke-Bm @('remove', 'A', '-File', $f)).Rc | Should Be 0
    @(Get-Bookmarks -File $f).Count | Should Be 2
    (Invoke-Bm @('rm', 'B', '-Force', '-File', $f)).Rc | Should Be 0
    @(Get-Bookmarks -File $f).Count | Should Be 1
    (Invoke-Bm @('remove', 'nosuch', '-Force', '-File', $f)).Rc | Should Be 1
    Remove-Item $f
  }

  It 'show prints details including the VPN status' {
    $f = New-TestFile
    [void](Invoke-Bm @('add', '-Name', 'Wiki', '-Host', 'wiki.corp', '-Proto', 'https', '-Path', '/dash', '-Vpn', 'corp-vpn', '-Desc', 'KB', '-Tags', 'corp,wiki', '-File', $f))
    $r = Invoke-Bm @('show', 'wiki', '-File', $f)
    $r.Rc | Should Be 0
    $r.Text | Should Match 'wiki.corp:443'
    $r.Text | Should Match '\[Stopped\]'
    $r.Text | Should Match 'corp, wiki'
    $r.Text | Should Match 'open https://wiki.corp/dash'
    Remove-Item $f
  }

  It 'show marks a VPN that is no longer registered' {
    $f = New-TestFile
    [void](Invoke-Bm @('add', '-Name', 'Wiki', '-Host', 'wiki.corp', '-Proto', 'https', '-Vpn', 'corp-vpn', '-File', $f))
    $saved = $script:profs
    $script:profs = @($saved | Where-Object { $_.Name -ne 'corp-vpn' })
    try { (Invoke-Bm @('show', 'wiki', '-File', $f)).Text | Should Match 'NOT REGISTERED' } finally { $script:profs = $saved }
    Remove-Item $f
  }

  It 'list renders every row within 80 columns, including wide (Korean) names' {
    $f = New-TestFile
    $ko = -join [char[]](0xC6B4, 0xC601, 0xC6F9, 0xC11C, 0xBC84, 0xC6B4, 0xC601, 0xC6F9, 0xC11C, 0xBC84)
    [void](Invoke-Bm @('add', '-Name', $ko, '-Host', '10.20.30.40', '-Proto', 'ssh', '-Vpn', 'seoul', '-File', $f))
    [void](Invoke-Bm @('add', '-Name', 'Wiki', '-Host', 'a-very-long-host-name.internal.example.com', '-Proto', 'https', '-Vpn', 'corp-vpn', '-NoAutoConnect', '-File', $f))
    $r = Invoke-Bm @('ls', '-File', $f)
    $r.Rc | Should Be 0
    foreach ($line in (($r.Text -split "`r?`n") | Where-Object { $_ -notmatch 'Store:' })) { (Get-DisplayWidth $line) | Should BeLessThan 81 }
    $r.Text | Should Match 'seoul'
    (Invoke-Bm @('list', '-Tag', 'none', '-File', $f)).Text | Should Match 'No bookmarks'
    Remove-Item $f
  }

  It 'unknown sub-command is a usage error (exit 2); help exits 0' {
    (Invoke-Bm @('frobnicate')).Rc | Should Be 2
    (Invoke-Bm @('help')).Rc | Should Be 0
    (Invoke-Bm @('-h')).Rc | Should Be 0
  }

  It 'missing identifier is a usage error (exit 2)' {
    (Invoke-Bm @('show')).Rc | Should Be 2
    (Invoke-Bm @('edit')).Rc | Should Be 2
    (Invoke-Bm @('remove')).Rc | Should Be 2
    (Invoke-Bm @('open')).Rc | Should Be 2
  }
}

Describe 'open --dry-run' {
  It 'prints the plan for a disconnected and a connected VPN without starting anything' {
    $f = New-TestFile
    [void](Invoke-Bm @('add', '-Name', 'Web', '-Host', 'h.example', '-Proto', 'rdp', '-Vpn', 'corp-vpn', '-File', $f))
    [void](Invoke-Bm @('add', '-Name', 'Wiki', '-Host', 'wiki.corp', '-Proto', 'https', '-Vpn', 'seoul', '-File', $f))
    $r1 = Invoke-Bm @('open', 'Web', '--dry-run', '-File', $f)
    $r1.Rc | Should Be 0
    $r1.Text | Should Match '\[Disconnected\]'
    $r1.Text | Should Match 'Connect VPN'
    $r1.Text | Should Match 'mstsc.exe /v:h.example:3389'
    $r2 = Invoke-Bm @('open', 'Wiki', '--dry-run', '-File', $f)
    $r2.Rc | Should Be 0
    $r2.Text | Should Match '\[Connected\]'
    $r2.Text | Should Match 'already connected'
    $r2.Text | Should Match 'Dry run'
    Remove-Item $f
  }
  It 'fails (exit 1) when the mapped VPN is not registered' {
    $f = New-TestFile
    [void](Invoke-Bm @('add', '-Name', 'Web', '-Host', 'h.example', '-Proto', 'rdp', '-Vpn', 'corp-vpn', '-File', $f))
    $saved = $script:profs
    $script:profs = @($saved | Where-Object { $_.Name -ne 'corp-vpn' })
    try { (Invoke-Bm @('open', 'Web', '--dry-run', '-File', $f)).Rc | Should Be 1 } finally { $script:profs = $saved }
    Remove-Item $f
  }
}

Describe 'Dispatcher integration (child process, isolated store)' {
  # Profile registration cannot be faked for a child process, so these cases use a seeded store whose VPN is
  # (deliberately) not registered; the registered-VPN flows are covered above with stubbed profiles.
  $cli = Join-Path (Get-OcsRepoRoot) 'src\openconnectsg.ps1'
  $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('ocs-bmint-' + [guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Force $tmp | Out-Null
  $store = Join-Path $tmp 'bookmarks.json'
  $seed = '[{"id":"bm-jump","name":"jump","host":"10.1.1.1","port":22,"protocol":"ssh","vpnProfile":"no-such-vpn-xyz","user":"ops","autoConnect":true,"connectTimeout":30,"createdAt":"2026-12-08T00:00:00Z"}]'

  function Invoke-Child {
    param([string[]]$CliArgs)
    $old = $env:OCSG_BOOKMARKS_FILE
    $env:OCSG_BOOKMARKS_FILE = $store
    try {
      $psi = New-Object System.Diagnostics.ProcessStartInfo
      $psi.FileName = (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe')
      $psi.Arguments = (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $cli)) + $CliArgs) -join ' '
      $psi.UseShellExecute = $false
      $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
      $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
      $p = [System.Diagnostics.Process]::Start($psi)
      $out = $p.StandardOutput.ReadToEnd(); $err = $p.StandardError.ReadToEnd()
      [void]$p.WaitForExit(60000)
      return [pscustomobject]@{ ExitCode = $p.ExitCode; Output = ($out + $err) }
    } finally { if ($null -eq $old) { Remove-Item Env:OCSG_BOOKMARKS_FILE -ErrorAction SilentlyContinue } else { $env:OCSG_BOOKMARKS_FILE = $old } }
  }

  It 'bm (no args) lists an empty store' {
    Remove-Item $store -ErrorAction SilentlyContinue
    $r = Invoke-Child @('bm')
    $r.ExitCode | Should Be 0
    $r.Output | Should Match 'No bookmarks'
  }
  It 'bookmark list / bm ls / bm show read the seeded store' {
    [System.IO.File]::WriteAllText($store, $seed, (New-Object System.Text.UTF8Encoding($false)))
    $l = Invoke-Child @('bookmark', 'list')
    $l.ExitCode | Should Be 0
    $l.Output | Should Match 'jump'
    $l.Output | Should Match '10.1.1.1:22'
    (Invoke-Child @('bm', 'ls')).Output | Should Match 'bm-jump'
    $s = Invoke-Child @('bm', 'show', 'jump')
    $s.ExitCode | Should Be 0
    $s.Output | Should Match 'NOT REGISTERED'
    $s.Output | Should Match 'ops@10.1.1.1'
  }
  It 'open fails with exit 1 when the mapped VPN is not registered' {
    [System.IO.File]::WriteAllText($store, $seed, (New-Object System.Text.UTF8Encoding($false)))
    $o = Invoke-Child @('open', 'jump', '--dry-run')
    $o.ExitCode | Should Be 1
    $o.Output | Should Match 'not registered'
  }
  It 'unknown bookmark sub-command exits 2, open without a name exits 2, unknown bookmark exits 1' {
    (Invoke-Child @('bm', 'frobnicate')).ExitCode | Should Be 2
    (Invoke-Child @('open')).ExitCode | Should Be 2
    (Invoke-Child @('bm', 'show', 'nope')).ExitCode | Should Be 1
  }
  It 'add with an unregistered VPN exits 1 and does not modify the store' {
    Remove-Item $store -ErrorAction SilentlyContinue
    $r = Invoke-Child @('bm', 'add', '-Name', 'x', '-Host', 'h', '-Proto', 'ssh', '-Vpn', 'nosuch')
    $r.ExitCode | Should Be 1
    $r.Output | Should Match 'not a registered profile'
    Test-Path $store | Should Be $false
  }
  It 'help text documents the bookmark commands' {
    (Invoke-Child @('help')).Output | Should Match 'openconnectsg open <bookmark>'
  }
}
