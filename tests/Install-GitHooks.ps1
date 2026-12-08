#Requires -Version 5.1
<#
.SYNOPSIS
  Enables the repository's versioned git hooks (.githooks\) for this clone.
.DESCRIPTION
  Sets core.hooksPath so that `git push` runs the full test suite first (pre-push hook).
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
try {
  git config core.hooksPath .githooks
  if ($LASTEXITCODE -ne 0) { throw 'git config failed' }
  Write-Host "core.hooksPath = $(git config core.hooksPath)  (pre-push runs tests\Invoke-AllTests.ps1)"
} finally { Pop-Location }
