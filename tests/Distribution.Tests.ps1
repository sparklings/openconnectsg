#Requires -Version 5.1
# Install / upgrade path consistency: every file shipped from src\ must be copied by BOTH
# the installer and the in-product `upgrade` command (they use explicit copy lists).
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'helpers\OcsTestHelper.ps1')

Describe 'Distribution file lists' {
  $root = Get-OcsRepoRoot
  $installer = Get-Content -Raw (Join-Path $root 'install\install-openconnectsg.ps1')
  $upgrade = Get-OcsFunctionText -Path (Join-Path $root 'src\openconnectsg.ps1') -Name 'Do-Upgrade'
  $files = @(Get-ChildItem -Path (Join-Path $root 'src') -File)

  It 'src\ contains at least the four known files' {
    $files.Count | Should BeGreaterThan 3
  }

  foreach ($f in $files) {
    $name = $f.Name
    if ($name -eq 'openconnectsg.ps1') {
      # The upgrade command is itself openconnectsg.ps1; it references it through $srcPs1.
      It "$name is copied by the installer" { $installer | Should Match ([regex]::Escape($name)) }
      It "$name is copied by upgrade" { $upgrade | Should Match 'Copy-Item \$srcPs1' }
    } else {
      It "$name is copied by the installer" { $installer | Should Match ([regex]::Escape($name)) }
      It "$name is copied by upgrade" { $upgrade | Should Match ([regex]::Escape($name)) }
    }
  }
}

Describe 'Distribution of asset folders' {
  $root = Get-OcsRepoRoot
  $installer = Get-Content -Raw (Join-Path $root 'install\install-openconnectsg.ps1')
  $upgrade = Get-OcsFunctionText -Path (Join-Path $root 'src\openconnectsg.ps1') -Name 'Do-Upgrade'
  foreach ($d in @(Get-ChildItem -Path (Join-Path $root 'src') -Directory)) {
    It "folder $($d.Name)\ is copied by the installer" { $installer | Should Match ([regex]::Escape($d.Name)) }
    It "folder $($d.Name)\ is copied by upgrade" { $upgrade | Should Match ([regex]::Escape($d.Name)) }
  }
}

Describe 'Git attributes for binary assets' {
  $root = Get-OcsRepoRoot
  $attr = Get-Content -Raw (Join-Path $root '.gitattributes')

  It 'declares .ico files as binary so CRLF/BOM normalisation can never corrupt them' {
    $attr | Should Match '\*\.ico\s+binary'
  }

  It 'declares .png files as binary' {
    $attr | Should Match '\*\.png\s+binary'
  }

  It 'keeps PowerShell, cmd and markdown as CRLF text' {
    $attr | Should Match '\*\.ps1\s+text eol=crlf'
    $attr | Should Match '\*\.cmd\s+text eol=crlf'
    $attr | Should Match '\*\.md\s+text eol=crlf'
  }

  It 'keeps git hooks as LF so they run under the bundled shell' {
    $attr | Should Match '\.githooks/\*\s+text eol=lf'
  }
}

Describe 'Runtime compatibility (Windows PowerShell 5.1)' {
  It 'tests are executed on Windows PowerShell 5.1' {
    $PSVersionTable.PSVersion.Major | Should Be 5
  }
}
