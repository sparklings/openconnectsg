#Requires -Version 5.1
# Unit tests for pure CLI helper functions extracted from src\openconnectsg.ps1.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'helpers\OcsTestHelper.ps1')

$script:srcPath = Join-Path (Get-OcsRepoRoot) 'src\openconnectsg.ps1'
. ([scriptblock]::Create((Get-OcsFunctionText -Path $script:srcPath -Name 'Get-ConnectArgs')))
. ([scriptblock]::Create((Get-OcsFunctionText -Path $script:srcPath -Name 'Resolve-Profile')))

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
