#Requires -Version 5.1
<#
.SYNOPSIS
  Shared helpers for the OpenConnectSg Pester tests (Pester 3.4+ / Windows PowerShell 5.1).
.NOTES
  The product scripts execute their command dispatcher when loaded, so they must never be
  dot-sourced in tests. Use Get-OcsFunctionText to extract single function definitions instead.
  Save encoding: UTF-8 with BOM, CRLF line endings.
#>

function Get-OcsRepoRoot {
  # tests\helpers -> repository root
  return (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
}

function Get-OcsProductScripts {
  # Product PowerShell scripts under src\ and install\ (tests are excluded).
  $root = Get-OcsRepoRoot
  $files = @()
  foreach ($dir in 'src', 'install') {
    $files += Get-ChildItem -Path (Join-Path $root $dir) -Filter '*.ps1' -File
  }
  return $files
}

function Get-OcsAllPowerShellFiles {
  # Product scripts plus the test scripts themselves.
  $root = Get-OcsRepoRoot
  $files = @(Get-OcsProductScripts)
  $files += Get-ChildItem -Path (Join-Path $root 'tests') -Filter '*.ps1' -File -Recurse
  return $files
}

function Get-OcsFunctionText {
  # Return the source text of one function definition, parsed with the PowerShell AST.
  param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Name)
  $tokens = $null; $errors = $null
  $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
  $fn = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $Name }, $true) | Select-Object -First 1
  if (-not $fn) { throw "Function '$Name' not found in $Path" }
  return $fn.Extent.Text
}
