#Requires -Version 5.1
<#
.SYNOPSIS
  Runs the whole Pester suite and returns a non-zero exit code on any failure.
.DESCRIPTION
  Used manually and by the .githooks\pre-push hook. Must run under Windows PowerShell 5.1.
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Import-Module Pester -ErrorAction Stop
$r = Invoke-Pester -Path (Join-Path $root 'tests') -PassThru
Write-Host ''
Write-Host ("Tests: passed={0} failed={1} skipped={2} pending={3}" -f $r.PassedCount, $r.FailedCount, $r.SkippedCount, $r.PendingCount)
if ($r.FailedCount -gt 0 -or $r.TotalCount -eq 0) { exit 1 }
exit 0
