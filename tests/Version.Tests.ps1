#Requires -Version 5.1
# Version consistency across source, CHANGELOG, README and sibling scripts.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'helpers\OcsTestHelper.ps1')

Describe 'Version consistency' {
  $root = Get-OcsRepoRoot
  $srcVersion = $null
  $line = Get-Content (Join-Path $root 'src\openconnectsg.ps1') | Where-Object { $_ -match '^\$script:Version\s*=\s*[''"]([^''"]+)[''"]' } | Select-Object -First 1
  if ($line -match '^\$script:Version\s*=\s*[''"]([^''"]+)[''"]') { $srcVersion = $Matches[1] }

  It 'src\openconnectsg.ps1 defines $script:Version' {
    $srcVersion | Should Not BeNullOrEmpty
  }

  It 'the version is a valid release string (SemVer with optional letter suffix)' {
    $srcVersion | Should Match '^\d+\.\d+\.\d+[a-z]?$'
  }

  It 'CHANGELOG.md latest release heading matches the source version' {
    $heading = Get-Content (Join-Path $root 'CHANGELOG.md') | Where-Object { $_ -match '^## \[(\d[^\]]*)\]' } | Select-Object -First 1
    $null = $heading -match '^## \[([^\]]+)\]'
    $Matches[1] | Should Be $srcVersion
  }

  It 'README.md version badge matches the source version' {
    $readme = Get-Content -Raw (Join-Path $root 'README.md')
    $readme | Should Match ([regex]::Escape("Version-v$srcVersion-"))
  }

  It 'install-openconnectsg.ps1 stamps the same version' {
    $inst = Get-Content -Raw (Join-Path $root 'install\install-openconnectsg.ps1')
    $inst | Should Match ([regex]::Escape("`$ver = '$srcVersion'"))
  }

  It 'init-openconnectsg.ps1 reports the same version' {
    $init = Get-Content -Raw (Join-Path $root 'src\init-openconnectsg.ps1')
    $init | Should Match ([regex]::Escape("`$version = '$srcVersion'"))
  }

  It 'CITATION.cff and SECURITY.md name the same version' {
    (Get-Content -Raw (Join-Path $root 'CITATION.cff')) | Should Match ([regex]::Escape("version: $srcVersion"))
    (Get-Content -Raw (Join-Path $root 'SECURITY.md')) | Should Match ([regex]::Escape("latest: $srcVersion"))
  }

  It 'init-openconnectsg.ps1 does not hardcode a different version' {
    $init = Get-Content -Raw (Join-Path $root 'src\init-openconnectsg.ps1')
    $m = [regex]::Matches($init, '\$script:Version\s*=\s*[''"]([^''"]+)[''"]')
    foreach ($x in $m) { $x.Groups[1].Value | Should Be $srcVersion }
  }
}
