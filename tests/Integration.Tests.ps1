#Requires -Version 5.1
# Integration tests: run the real CLI in a child Windows PowerShell 5.1 process.
# Only commands that need no administrator rights, services or network are exercised.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'helpers\OcsTestHelper.ps1')

$script:cli = Join-Path (Get-OcsRepoRoot) 'src\openconnectsg.ps1'

function Invoke-OcsCli {
  param([string[]]$CliArgs)
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe')
  $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $script:cli)) + $CliArgs
  $psi.Arguments = $argList -join ' '
  $psi.UseShellExecute = $false
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
  $p = [System.Diagnostics.Process]::Start($psi)
  $out = $p.StandardOutput.ReadToEnd()
  $err = $p.StandardError.ReadToEnd()
  [void]$p.WaitForExit(60000)
  return [pscustomobject]@{ ExitCode = $p.ExitCode; Output = ($out + $err) }
}

Describe 'CLI integration (child process)' {
  $expected = $null
  $line = Get-Content $script:cli | Where-Object { $_ -match '^\$script:Version\s*=\s*[''"]([^''"]+)[''"]' } | Select-Object -First 1
  if ($line -match '[''"]([^''"]+)[''"]') { $expected = $Matches[1] }

  It '-v prints the version and exits 0' {
    $r = Invoke-OcsCli @('-v')
    $r.ExitCode | Should Be 0
    $r.Output | Should Match ([regex]::Escape("openconnectsg $expected"))
  }

  It '--version prints the version and exits 0' {
    $r = Invoke-OcsCli @('--version')
    $r.ExitCode | Should Be 0
    $r.Output | Should Match ([regex]::Escape($expected))
  }

  It 'version shows the system information banner' {
    $r = Invoke-OcsCli @('version')
    $r.ExitCode | Should Be 0
    $r.Output | Should Match 'Version'
  }

  It 'help lists the main subcommands' {
    $r = Invoke-OcsCli @('help')
    $r.ExitCode | Should Be 0
    foreach ($c in 'connect', 'disconnect', 'status', 'upgrade', 'logs') { $r.Output | Should Match $c }
  }

  It 'help: no line is wider than 120 columns and long commands put their description on the next line' {
    $r = Invoke-OcsCli @('help')
    $lines = @($r.Output -split "`r?`n")
    foreach ($l in $lines) { $l.Length | Should Not BeGreaterThan 120 }
    $i = [array]::IndexOf(@($lines | ForEach-Object { $_.TrimEnd() }), '  openconnectsg connect [<profile>] [--debug]')
    $i | Should Not Be -1
    $lines[$i + 1].TrimStart() | Should Match '^Connect to profile'
    $lines[$i + 1].Length - $lines[$i + 1].TrimStart().Length | Should Be 42
  }

  It 'banner: the title line is never wider than the = rules (no sticking-out characters)' {
    foreach ($c in @('banner', 'help', 'version')) {
      $r = Invoke-OcsCli @($c)
      $lines = @($r.Output -split "`r?`n")
      $rules = @($lines | Where-Object { $_ -match '^ =+$' })
      $rules.Count | Should BeGreaterThan 1
      $title = @($lines | Where-Object { $_ -match '^  OpenConnectSg :: ' } | Select-Object -First 1)
      $title.Count | Should Be 1
      $title[0].Length | Should Not BeGreaterThan $rules[0].Length
      $rules[0].Length | Should Be $rules[1].Length
    }
  }

  It 'banner: the logo keeps its backtick' {
    (Invoke-OcsCli @('banner')).Output | Should Match '/ __ `/'
  }

  It 'an unknown command exits with code 2 and shows usage' {
    $r = Invoke-OcsCli @('definitely-not-a-command')
    $r.ExitCode | Should Be 2
    $r.Output | Should Match 'Unknown command'
  }
}
