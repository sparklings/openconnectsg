#Requires -Version 5.1
# Unit tests for Compare-VersionString (used by the upgrade command).
# Returns: 0 equal, 1 target newer, -1 target older.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'helpers\OcsTestHelper.ps1')

$script:srcPath = Join-Path (Get-OcsRepoRoot) 'src\openconnectsg.ps1'
. ([scriptblock]::Create((Get-OcsFunctionText -Path $script:srcPath -Name 'Compare-VersionString')))

Describe 'Compare-VersionString' {
  It 'returns 0 for identical versions' {
    Compare-VersionString '1.0.5' '1.0.5' | Should Be 0
  }

  It 'returns 1 when the target patch is newer' {
    Compare-VersionString '1.0.4' '1.0.5' | Should Be 1
  }

  It 'returns -1 when the target is older' {
    Compare-VersionString '1.0.5' '1.0.4' | Should Be -1
  }

  It 'compares numerically, not lexically (1.0.10 > 1.0.9)' {
    Compare-VersionString '1.0.9' '1.0.10' | Should Be 1
  }

  It 'minor version outranks patch' {
    Compare-VersionString '1.0.9' '1.1.0' | Should Be 1
  }

  It 'major version outranks minor' {
    Compare-VersionString '1.9.9' '2.0.0' | Should Be 1
  }

  It 'treats a letter suffix as newer than the bare version (1.0.4 < 1.0.4a)' {
    Compare-VersionString '1.0.4' '1.0.4a' | Should Be 1
  }

  It 'orders letter suffixes alphabetically (1.0.4b < 1.0.4c)' {
    Compare-VersionString '1.0.4b' '1.0.4c' | Should Be 1
    Compare-VersionString '1.0.4c' '1.0.4b' | Should Be -1
  }

  It 'accepts a leading v prefix' {
    Compare-VersionString 'v1.0.4' 'v1.0.5' | Should Be 1
  }

  It 'treats missing components as zero (1.0 equals 1.0.0)' {
    Compare-VersionString '1.0' '1.0.0' | Should Be 0
  }
}
