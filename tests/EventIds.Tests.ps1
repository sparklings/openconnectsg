#Requires -Version 5.1
# EventID taxonomy (docs/evtx-technical-guide.md):
#   1000-1002 service, 2000-2002 tunnel, 3000-3002 warning, 4000-4003 error, 5000-5001 admin
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'helpers\OcsTestHelper.ps1')

$script:allowedIds = @(1000, 1001, 1002, 2000, 2001, 2002, 3000, 3001, 3002, 4000, 4001, 4002, 4003, 5000, 5001)

Describe 'EventID taxonomy' {
  $root = Get-OcsRepoRoot
  $files = @(Get-OcsProductScripts)
  $used = @()
  foreach ($f in $files) {
    $text = Get-Content -Raw $f.FullName
    foreach ($m in [regex]::Matches($text, 'Write-OcsEvent\s+-Id\s+(\d+)')) { $used += [int]$m.Groups[1].Value }
    foreach ($m in [regex]::Matches($text, '-EventId\s+(\d+)')) { $used += [int]$m.Groups[1].Value }
  }
  $used = @($used | Sort-Object -Unique)

  It 'at least one literal EventID is emitted by the product scripts' {
    $used.Count | Should BeGreaterThan 0
  }

  It 'every literal EventID is part of the documented taxonomy' {
    $unknown = @($used | Where-Object { $script:allowedIds -notcontains $_ })
    $unknown.Count | Should Be 0
  }

  It 'every taxonomy EventID is documented in docs\evtx-technical-guide.md' {
    $guide = Get-Content -Raw (Join-Path $root 'docs\evtx-technical-guide.md')
    $missing = @($script:allowedIds | Where-Object { $guide -notmatch [string]$_ })
    $missing.Count | Should Be 0
  }
}

Describe 'Logging policy (Windows Event Log only)' {
  It 'Write-OcsEvent never lets a logging failure propagate (wrapped in try/catch)' {
    $root = Get-OcsRepoRoot
    $text = Get-OcsFunctionText -Path (Join-Path $root 'src\openconnectsg.ps1') -Name 'Write-OcsEvent'
    $text | Should Match 'try\s*\{'
    $text | Should Match 'catch\s*\{'
  }

  It 'Write-OcsEvent prefixes the body with the Profile line' {
    $root = Get-OcsRepoRoot
    $text = Get-OcsFunctionText -Path (Join-Path $root 'src\openconnectsg.ps1') -Name 'Write-OcsEvent'
    $text | Should Match 'Profile: '
  }
}
