#Requires -Version 5.1
# Unit tests for pure CLI helper functions extracted from src\openconnectsg.ps1.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'helpers\OcsTestHelper.ps1')

$script:srcPath = Join-Path (Get-OcsRepoRoot) 'src\openconnectsg.ps1'
. ([scriptblock]::Create((Get-OcsFunctionText -Path $script:srcPath -Name 'Get-ConnectArgs')))
. ([scriptblock]::Create((Get-OcsFunctionText -Path $script:srcPath -Name 'Resolve-Profile')))
. ([scriptblock]::Create((Get-OcsFunctionText -Path $script:srcPath -Name 'Format-WrappedText')))
. ([scriptblock]::Create((Get-OcsFunctionText -Path $script:srcPath -Name 'Format-UsageRow')))
. ([scriptblock]::Create((Get-OcsFunctionText -Path $script:srcPath -Name 'Get-InstallIssues')))

Describe 'Get-ConnectArgs' {
  It 'returns the profile token and Debug=false by default' {
    $r = Get-ConnectArgs 'office' $null
    $r.Token | Should Be 'office'
    $r.Debug | Should Be $false
  }

  It 'detects --debug in either position' {
    (Get-ConnectArgs '--debug' 'office').Debug | Should Be $true
    (Get-ConnectArgs '--debug' 'office').Token | Should Be 'office'
    (Get-ConnectArgs 'office' '-debug').Debug | Should Be $true
  }

  It 'returns a null token when only --debug is given' {
    $r = Get-ConnectArgs '--debug' $null
    $r.Token | Should BeNullOrEmpty
    $r.Debug | Should Be $true
  }

  It 'ignores empty arguments' {
    $r = Get-ConnectArgs '' '  '
    $r.Token | Should BeNullOrEmpty
    $r.Debug | Should Be $false
  }
}

Describe 'Resolve-Profile' {
  # Resolve-Profile reads $defaultFile from the caller scope.
  $defaultFile = Join-Path ([System.IO.Path]::GetTempPath()) ('ocs-test-default-' + [guid]::NewGuid().ToString('N') + '.txt')

  $profiles = @(
    [pscustomobject]@{ Index = 1; Name = 'openconnect_alice_vpn1'; Alias = 'office'; User = 'alice'; Server = 'vpn1.example.com' },
    [pscustomobject]@{ Index = 2; Name = 'openconnect_bob_vpn2';   Alias = 'lab';    User = 'bob';   Server = 'vpn2.example.net' },
    [pscustomobject]@{ Index = 3; Name = 'openconnect_carol_vpn1'; Alias = $null;    User = 'carol'; Server = 'vpn1.example.com' }
  )

  It 'resolves by numeric index' {
    (Resolve-Profile $profiles '2').Name | Should Be 'openconnect_bob_vpn2'
  }

  It 'throws for an out-of-range index' {
    { Resolve-Profile $profiles '9' } | Should Throw 'out of range'
  }

  It 'resolves by exact alias' {
    (Resolve-Profile $profiles 'lab').Index | Should Be 2
  }

  It 'resolves by exact user name' {
    (Resolve-Profile $profiles 'carol').Index | Should Be 3
  }

  It 'resolves by unique substring of the server' {
    (Resolve-Profile $profiles 'vpn2.example').Index | Should Be 2
  }

  It 'throws when a substring matches several profiles' {
    { Resolve-Profile $profiles 'vpn1' } | Should Throw 'Multiple profiles'
  }

  It 'throws when nothing matches' {
    { Resolve-Profile $profiles 'nomatch' } | Should Throw 'No matching profile'
  }

  It 'throws asking for a profile when no token and no default exist' {
    { Resolve-Profile $profiles $null } | Should Throw 'specify a profile'
  }

  It 'uses the default profile file when no token is given' {
    Set-Content -Path $defaultFile -Value 'openconnect_bob_vpn2' -Encoding ASCII
    try { (Resolve-Profile $profiles $null).Index | Should Be 2 }
    finally { Remove-Item $defaultFile -ErrorAction SilentlyContinue }
  }

  It 'treats wildcard characters in the token literally' {
    { Resolve-Profile $profiles '*' } | Should Throw 'No matching profile'
  }
}

Describe 'Format-WrappedText' {
  It 'keeps short text on one line with the first indent' {
    @(Format-WrappedText -Text 'a b c' -Width 20 -FirstIndent '  ') | Should Be @('  a b c')
  }
  It 'wraps at word boundaries and uses the next indent' {
    $l = @(Format-WrappedText -Text 'aaa bbb ccc ddd' -Width 9 -FirstIndent '' -NextIndent '  ')
    ($l -join '|') | Should Be 'aaa bbb|  ccc ddd'
  }
  It 'never cuts a word that is longer than the width' {
    $l = @(Format-WrappedText -Text 'x supercalifragilistic y' -Width 8)
    $l[1] | Should Be 'supercalifragilistic'
    ($l -join ' ') | Should Be 'x supercalifragilistic y'
  }
}

Describe 'Format-UsageRow (command / description columns)' {
  It 'puts a short command and its description on one line, description from column 42' {
    $l = @(Format-UsageRow -Command 'openconnectsg list' -Description 'List all profiles' -DescCol 42 -Width 120)
    $l.Count | Should Be 1
    $l[0].IndexOf('List all profiles') | Should Be 42
  }
  It 'moves the description to the next line when the command reaches the description column' {
    $cmd = 'openconnectsg connect [<profile>] [--debug]'     # 44 characters + indent: overlaps column 42
    $l = @(Format-UsageRow -Command $cmd -Description 'Connect to profile' -DescCol 42 -Width 120)
    $l.Count | Should Be 2
    $l[0] | Should Be ('  ' + $cmd)
    $l[1] | Should Be ((' ' * 42) + 'Connect to profile')
  }
  It 'treats a command that ends right at the gap as too long (keeps at least two spaces)' {
    $cmd = 'x' * 39                                           # '  ' + 39 = 41 characters > 40
    @(Format-UsageRow -Command $cmd -Description 'd' -DescCol 42 -Width 120).Count | Should Be 2
    $cmd = 'x' * 38                                           # 40 characters: fits
    @(Format-UsageRow -Command $cmd -Description 'd' -DescCol 42 -Width 120).Count | Should Be 1
  }
  It 'wraps a long description and keeps continuation lines aligned to the description column' {
    $l = @(Format-UsageRow -Command 'openconnectsg list' -Description ('word ' * 30).Trim() -DescCol 42 -Width 70)
    $l.Count | Should BeGreaterThan 1
    foreach ($x in $l) { $x.Length | Should Not BeGreaterThan 70 }
    foreach ($x in ($l | Select-Object -Skip 1)) { $x.Substring(0, 42).Trim() | Should BeNullOrEmpty }
  }
  It 'wraps an over-wide command itself (continuation indent) and then lists the description' {
    $cmd = 'openconnectsg logs [<profile>] [--tail n] [--level error|warn] [--gui] [--raw]'
    $l = @(Format-UsageRow -Command $cmd -Description 'Show logs' -DescCol 42 -Width 60)
    foreach ($x in $l) { $x.Length | Should Not BeGreaterThan 60 }
    $l[-1].Trim() | Should Be 'Show logs'
  }
}

Describe 'Get-InstallIssues (self-check for files an old-version upgrade did not install, #27)' {
  $all = @('openconnectsg.ps1', 'openconnectsg.cmd', 'init-openconnectsg.ps1', 'openconnectsg-tray.ps1', 'openconnectsg-bookmarks.ps1',
           'icons\ocsg-connected.ico', 'icons\ocsg-connecting.ico', 'icons\ocsg-disconnected.ico', 'icons\ocsg-error.ico')
  $mk = {
    param($skip)
    $d = Join-Path ([System.IO.Path]::GetTempPath()) ('ocs-inst-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path (Join-Path $d 'icons') -Force | Out-Null
    foreach ($f in $all) { if ($f -ne $skip) { Set-Content -LiteralPath (Join-Path $d $f) -Value 'x' } }
    return $d
  }
  It 'reports nothing for a complete installation' {
    $d = & $mk ''
    try { @(Get-InstallIssues $d).Count | Should Be 0 } finally { Remove-Item -LiteralPath $d -Recurse -Force }
  }
  It 'reports the bookmarks module when it is missing (v1.0.5 -> v1.2.0 upgrade case)' {
    $d = & $mk 'openconnectsg-bookmarks.ps1'
    try { (@(Get-InstallIssues $d) -join '|') | Should Be 'openconnectsg-bookmarks.ps1' } finally { Remove-Item -LiteralPath $d -Recurse -Force }
  }
  It 'reports a missing icon' {
    $d = & $mk 'icons\ocsg-error.ico'
    try { (@(Get-InstallIssues $d) -join '|') | Should Be 'icons\ocsg-error.ico' } finally { Remove-Item -LiteralPath $d -Recurse -Force }
  }
  It 'reports everything for an empty folder' {
    $d = Join-Path ([System.IO.Path]::GetTempPath()) ('ocs-inst-' + [guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $d | Out-Null
    try { @(Get-InstallIssues $d).Count | Should Be $all.Count } finally { Remove-Item -LiteralPath $d -Recurse -Force }
  }
  It 'the repository src folder itself is complete' {
    @(Get-InstallIssues (Join-Path (Get-OcsRepoRoot) 'src')).Count | Should Be 0
  }
  It 'every file the check expects is copied by the installer and by upgrade' {
    $inst = Get-Content -Raw (Join-Path (Get-OcsRepoRoot) 'install\install-openconnectsg.ps1')
    $up = Get-Content -Raw $script:srcPath
    foreach ($f in @('openconnectsg-bookmarks.ps1', 'openconnectsg-tray.ps1', 'init-openconnectsg.ps1')) {
      $inst | Should Match ([regex]::Escape($f)); $up | Should Match ([regex]::Escape($f))
    }
    $inst | Should Match 'icons'; $up | Should Match 'icons'
  }
}

Describe 'Bookmark commands without the bookmarks module (#27)' {
  It 'print a clear fix and exit code 1 instead of "term not recognized"' {
    $fn = Get-OcsFunctionText -Path $script:srcPath -Name 'Invoke-BookmarkCommand'
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('ocs-bm-' + [guid]::NewGuid().ToString('N') + '.ps1')
    Set-Content -LiteralPath $tmp -Value ($fn + "`r`n`$rc = Invoke-BookmarkCommand @('list'); exit `$rc") -Encoding UTF8
    try {
      $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $tmp 2>&1 | Out-String
      $LASTEXITCODE | Should Be 1
      $out | Should Match 'openconnectsg-bookmarks\.ps1'
      $out | Should Match 'upgrade --force'
      $out | Should Not Match 'not recognized|인식되지'
    } finally { Remove-Item -LiteralPath $tmp -Force }
  }
}
