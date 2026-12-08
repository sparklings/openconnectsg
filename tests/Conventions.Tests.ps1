#Requires -Version 5.1
# Project convention tests (see .github/copilot-instructions.md and CLAUDE.md).
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'helpers\OcsTestHelper.ps1')

Describe 'PowerShell file encoding (UTF-8 with BOM, CRLF)' {
  foreach ($f in (Get-OcsAllPowerShellFiles)) {
    $bytes = [System.IO.File]::ReadAllBytes($f.FullName)

    It "$($f.Name) starts with a UTF-8 BOM" {
      ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) | Should Be $true
    }

    It "$($f.Name) uses CRLF line endings only" {
      $bareLf = 0
      for ($i = 0; $i -lt $bytes.Length; $i++) {
        if ($bytes[$i] -eq 10 -and ($i -eq 0 -or $bytes[$i - 1] -ne 13)) { $bareLf++ }
      }
      $bareLf | Should Be 0
    }
  }
}

Describe 'PowerShell syntax' {
  foreach ($f in (Get-OcsAllPowerShellFiles)) {
    It "$($f.Name) parses without errors" {
      $tokens = $null; $errors = $null
      [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errors)
      @($errors).Count | Should Be 0
    }
  }
}

Describe 'Naming policy' {
  It 'product script file names are lowercase' {
    $bad = @(Get-OcsProductScripts | Where-Object { $_.Name -cne $_.Name.ToLowerInvariant() })
    $bad.Count | Should Be 0
  }

  It 'the four required entry scripts exist' {
    $root = Get-OcsRepoRoot
    foreach ($p in 'src\openconnectsg.ps1', 'src\openconnectsg.cmd', 'src\init-openconnectsg.ps1', 'install\install-openconnectsg.ps1') {
      Test-Path (Join-Path $root $p) | Should Be $true
    }
  }
}

Describe 'Service architecture policy (no dynamic script generation)' {
  It 'does not create service.ps1 or deploy-profile.ps1' {
    $hits = @(Get-OcsProductScripts | Select-String -Pattern 'service\.ps1|deploy-profile\.ps1')
    $hits.Count | Should Be 0
  }

  It 'the NSSM service entry uses the unified service-run dispatcher' {
    $root = Get-OcsRepoRoot
    $text = Get-Content -Raw (Join-Path $root 'src\init-openconnectsg.ps1')
    $text | Should Match 'service-run'
  }
}

Describe 'Credential policy' {
  It 'uses DPAPI LocalMachine protection for stored passwords' {
    $root = Get-OcsRepoRoot
    $text = Get-Content -Raw (Join-Path $root 'src\init-openconnectsg.ps1')
    $text | Should Match 'ProtectedData'
    $text | Should Match 'LocalMachine'
  }
}
