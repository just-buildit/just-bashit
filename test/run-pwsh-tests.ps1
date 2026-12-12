<#
.SYNOPSIS
    Run every native-Windows PowerShell test, in each edition it must pass in.

.DESCRIPTION
    The one declaration of which test runs where. CI's native-Windows job and
    `make test-pwsh` both call this, so a test cannot be added to one and
    forgotten in the other: a test/*.Tests.ps1 (or *.windows.ps1) that is
    not in the table below FAILS the run, and so does a table row whose file
    is gone.

    'both' tests run under pwsh 7 AND Windows PowerShell 5.1, because the
    script under test must work in both (get-jb.ps1 and just-runit.ps1
    bootstrap a bare machine from 5.1). '7' tests run under pwsh 7 only
    (their script says #Requires -Version 7.x).

    No bash, no MSYS2: this is the leg that proves they are not needed.

.PARAMETER Edition
    Run only the tests for one edition: '7' or '5.1'. Default: both.

.EXAMPLE
    pwsh -NoProfile -File test/run-pwsh-tests.ps1
#>
[CmdletBinding()]
param([ValidateSet('7', '5.1', 'all')][string]$Edition = 'all')

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$Editions = [ordered]@{
    'get-jb.Tests.ps1'           = 'both'
    'just-runit.Tests.ps1'       = 'both'
    'update-path.Tests.ps1'      = 'both'
    'windows-folders.windows.ps1' = 'both'
    'install-deps.Tests.ps1'     = '7'
    'setup-system.Tests.ps1'     = '7'
    'secret.Tests.ps1'           = '7'
    'windows-real.windows.ps1'   = '7'
}

# Tests that change the machine (a service, the real registry Path, winget):
# each runs only with its variable set to 1, which the CI job does on its
# disposable runner. Without it a local run says SKIPPED and does not count
# the test as run; ON CI (GITHUB_ACTIONS=true) a missing variable FAILS the
# run, so the job cannot go green by skipping the real runs.
$Gated = @{ 'windows-real.windows.ps1' = 'JB_REAL_WINDOWS_RUNS' }

$dir = $PSScriptRoot
$onDisk = @(Get-ChildItem -LiteralPath $dir -File |
        Where-Object { $_.Name -like '*.Tests.ps1' -or $_.Name -like '*.windows.ps1' } |
        ForEach-Object Name)
$bad = 0
foreach ($n in $onDisk) {
    if (-not $Editions.Contains($n)) {
        [Console]::Error.WriteLine("run-pwsh-tests: $n is not in the edition table; add it")
        $bad++
    }
}
foreach ($n in $Editions.Keys) {
    if ($n -notin $onDisk) {
        [Console]::Error.WriteLine("run-pwsh-tests: the table names $n, which does not exist")
        $bad++
    }
}
if ($bad) { exit 2 }

$pwsh7 = (Get-Process -Id $PID).Path
if ($PSVersionTable.PSVersion.Major -lt 7) {
    [Console]::Error.WriteLine('run-pwsh-tests: run this under pwsh 7')
    exit 2
}
$ps51 = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

$failed = @()
$ran = 0
foreach ($n in $Editions.Keys) {
    $file = Join-Path $dir $n
    if ($Gated.ContainsKey($n) -and [Environment]::GetEnvironmentVariable($Gated[$n]) -ne '1') {
        if ($env:GITHUB_ACTIONS -eq 'true') {
            $failed += "$n`: $($Gated[$n]) is not 1 on CI; the real runs must not be skipped there"
        } else {
            [Console]::Out.WriteLine("SKIPPED $n (set $($Gated[$n])=1 on an elevated, disposable machine to run it)")
        }
        continue
    }
    $runs = @()
    if ($Edition -in 'all', '7') { $runs += , @('pwsh 7', $pwsh7, @('-NoProfile', '-File', $file)) }
    if ($Editions[$n] -eq 'both' -and $Edition -in 'all', '5.1') {
        $runs += , @('powershell 5.1', $ps51, @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $file))
    }
    foreach ($r in $runs) {
        [Console]::Out.WriteLine("::group::$n ($($r[0]))")
        $lines = @(& $r[1] @($r[2]) 2>&1 | ForEach-Object { "$_"; [Console]::Out.WriteLine("$_") })
        $code = $LASTEXITCODE
        [Console]::Out.WriteLine('::endgroup::')
        $ran++
        # Every test ends "N passed, M failed". A script that exits 0 having
        # run no checks (an early exit, everything skipped) must not pass.
        $summary = $lines | Where-Object { $_ -match '^(\d+) passed, (\d+) failed' } | Select-Object -Last 1
        if ($code -ne 0) { $failed += "$n ($($r[0])): exit $code" }
        elseif (-not $summary -or [int]($summary -replace '^(\d+) passed.*', '$1') -lt 1) {
            $failed += "$n ($($r[0])): exit 0 but no 'N passed' line with N>0 (ran no checks?)"
        }
    }
}
if ($ran -eq 0) { [Console]::Error.WriteLine('run-pwsh-tests: nothing ran'); exit 2 }
[Console]::Out.WriteLine("`n$ran run(s), $($failed.Count) failed")
$failed | ForEach-Object { [Console]::Out.WriteLine("  FAILED $_") }
exit $failed.Count
