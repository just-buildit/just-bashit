#Requires -Version 7.0
# Behaviour tests for toml.ps1, pkg.ps1 and install-deps.ps1.
#
# Everything runs in a temp sandbox with JB_WINGET pointed at a stub and
# JB_VSWHERE at nothing, so no real package is ever installed and no real
# Visual Studio is consulted. Each case that runs the installer does so in a
# CHILD pwsh, because install-deps.ps1 calls `exit`, which would end this
# process.
#
#   pwsh -NoProfile -File test/install-deps.Tests.ps1
#
# Exit status is the number of failed checks, so CI reads it directly.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

$Src = Join-Path (Split-Path -Parent $PSScriptRoot) 'src/just_bashit'
$Installer = Join-Path $Src 'install-deps.ps1'
$pass = 0; $fail = 0
function Check($name, $cond) {
    if ($cond) { $script:pass++; "  ok    $name" } else { $script:fail++; "  FAIL  $name" }
}

$root = Join-Path ([IO.Path]::GetTempPath()) "install-deps-test-$PID"
if (Test-Path $root) { Remove-Item -Recurse -Force $root }
New-Item -ItemType Directory -Path $root -Force | Out-Null

. (Join-Path $Src 'toml.ps1')
. (Join-Path $Src 'pkg.ps1')

# --- toml.ps1 ---------------------------------------------------------------
"toml.ps1"
$text = @'
# a comment
[tools.install-deps]
groups = ["dev"]   # trailing comment

[dev.winget]
packages = [
    "Kitware.CMake",        # one per line, comment inside
    "Microsoft.VisualStudio.BuildTools",
]
label = "C# is fine"

[dev.winget."Microsoft.VisualStudio.BuildTools"]
vs_requires = ["A.Workload", "B.Component"]

[dev.apt]
packages = ["git"]
'@
$doc = Read-JbToml -Text $text
Check 'multi-line array with comments and trailing comma' (
    (Get-JbTomlArray -Document $doc -Section dev, winget -Key packages) -join ',' -eq
    'Kitware.CMake,Microsoft.VisualStudio.BuildTools')
Check 'quoted segment holding dots is ONE segment' (
    (Get-JbTomlArray -Document $doc -Section dev, winget, 'Microsoft.VisualStudio.BuildTools' `
        -Key vs_requires) -join ',' -eq 'A.Workload,B.Component')
Check 'the same dots read as separators find nothing' (
    @(Get-JbTomlArray -Document $doc -Section dev, winget, Microsoft, VisualStudio, BuildTools `
        -Key vs_requires).Count -eq 0)
Check '# inside a string is not a comment' ($doc[(ConvertTo-JbTomlKey dev, winget)]['label'] -eq 'C# is fine')
Check 'absent table is an empty array, not an error' (
    @(Get-JbTomlArray -Document $doc -Section dev, pacman -Key packages).Count -eq 0)
Check 'absent key is an empty array, not an error' (
    @(Get-JbTomlArray -Document $doc -Section dev, apt -Key nope).Count -eq 0)
Check 'a quoted bare string is read unescaped' (
    (Read-JbToml -Text 'k = "a\"b"')['']['k'] -eq 'a"b')

# The reader must agree with toml.sh on the files this org actually ships.
foreach ($repo in 'just-makeit', 'doppler') {
    $f = Join-Path $HOME "$repo/bootstrap.toml"
    if (-not (Test-Path $f)) { continue }
    $d = Read-JbToml -Path $f
    $w = @(Get-JbTomlArray -Document $d -Section dev, winget -Key packages)
    Check "$repo/bootstrap.toml parses, [dev.winget] read ($($w.Count) ids)" ($d.Count -gt 1)
}

# --- pkg.ps1 ----------------------------------------------------------------
"pkg.ps1"
# The flag list must equal pkg.sh's, and get-jb.ps1's copy: three spellings
# of one list, held equal here because get-jb.ps1 cannot source this file.
$sh = Get-Content -Raw (Join-Path $Src 'pkg.sh')
$shFlags = [regex]::Match($sh, '(?s)_WINGET_INSTALL_FLAGS=\((.*?)\)').Groups[1].Value
$shList = $shFlags -split '\s+' | Where-Object { $_ }
Check 'winget flags equal pkg.sh _WINGET_INSTALL_FLAGS' (
    ((Get-JbWingetFlag) -join ' ') -eq ($shList -join ' '))
$gj = Get-Content -Raw (Join-Path $Src 'get-jb.ps1')
$gjFlags = [regex]::Matches(
    [regex]::Match($gj, '(?s)function Get-JbWingetFlag.*?@\((.*?)\)\s*\}').Groups[1].Value,
    "'([^']+)'") | ForEach-Object { $_.Groups[1].Value }
Check 'winget flags equal get-jb.ps1 Get-JbWingetFlag' (
    ((Get-JbWingetFlag) -join ' ') -eq ($gjFlags -join ' '))
$env:JB_WINGET = ''
Check 'JB_WINGET set to empty means no winget' (-not (Get-JbWinget))
Remove-Item Env:JB_WINGET

# Install-JbWinget: the bootstrap. A stub installer stands in for the Store.
$fakeWinget = Join-Path $root 'fake-winget.exe'
Set-Content -LiteralPath $fakeWinget -Value 'x'
$script:ranInstaller = 0
$env:JB_WINGET = $fakeWinget
$r = Install-JbWinget -Installer { $script:ranInstaller++ }
Check 'Install-JbWinget: a machine that has winget is left alone' ($r -eq $fakeWinget -and $script:ranInstaller -eq 0)
$env:JB_WINGET = ''
$r = Install-JbWinget -Installer { $script:ranInstaller++; $env:JB_WINGET = $fakeWinget }
Check 'Install-JbWinget: none, so the installer runs and its winget is returned' ($r -eq $fakeWinget -and $script:ranInstaller -eq 1)
$env:JB_WINGET = ''
$r = Install-JbWinget -Installer { throw 'no store here' } 3>$null
Check 'Install-JbWinget: an installer that throws gives nothing, not an error' (-not $r)
# LOCALAPPDATA in the sandbox: a real machine's WindowsApps alias must not answer.
$realLad = $env:LOCALAPPDATA
$env:LOCALAPPDATA = Join-Path $root 'lad'
$env:JB_WINGET = ''
$r = Install-JbWinget -Installer { $script:ranInstaller++ } 3>$null
Check 'Install-JbWinget: an installer that installs nothing gives nothing' (-not $r)
$aliasDir = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps'
New-Item -ItemType Directory -Path $aliasDir -Force | Out-Null
Set-Content -LiteralPath (Join-Path $aliasDir 'winget.exe') -Value 'x'
$env:JB_WINGET = ''
$r = Install-JbWinget -Installer { $script:ranInstaller++ }
Check 'Install-JbWinget: a fresh registration is found at the WindowsApps alias' ($r -eq (Join-Path $aliasDir 'winget.exe'))
$env:LOCALAPPDATA = $realLad
function Install-JbWingetFromStore { $script:ranStore++ }
$script:ranStore = 0
$env:JB_WINGET = ''
$null = Install-JbWinget
Check 'Install-JbWinget: JB_WINGET set means the real installer is never run' ($script:ranStore -eq 0)
Remove-Item Function:\Install-JbWingetFromStore
Remove-Item Env:JB_WINGET
$gjStore = [regex]::Match($gj, '(?s)function Install-JbWingetFromStore \{.*?\r?\n\}\r?\n').Value
$pkgStore = [regex]::Match((Get-Content -Raw (Join-Path $Src 'pkg.ps1')), '(?s)function Install-JbWingetFromStore \{.*?\r?\n\}\r?\n').Value
Check 'Install-JbWingetFromStore in get-jb.ps1 equals pkg.ps1 (one body, two files)' (
    $gjStore.Length -gt 200 -and ($gjStore -replace '\r','') -eq ($pkgStore -replace '\r',''))

# --- install-deps.ps1 -------------------------------------------------------
"install-deps.ps1"
$deps = Join-Path $root 'bootstrap.toml'
@'
[dev.winget]
packages = ["Kitware.CMake", "Microsoft.VisualStudio.BuildTools"]

[dev.winget."Microsoft.VisualStudio.BuildTools"]
vs_requires = ["Microsoft.VisualStudio.Workload.VCTools",
               "Microsoft.VisualStudio.Component.VC.Llvm.Clang"]

[dev.apt]
packages = ["should-never-appear"]
'@ | Set-Content -LiteralPath $deps

function Invoke-Installer {
    # Run install-deps.ps1 in a child. Returns exit code and ALL output.
    param([string[]]$Arguments, [hashtable]$Environment = @{})
    $saved = @{}
    foreach ($k in $Environment.Keys) {
        $saved[$k] = [Environment]::GetEnvironmentVariable($k)
        [Environment]::SetEnvironmentVariable($k, $Environment[$k])
    }
    try {
        $out = & pwsh -NoProfile -File $Installer @Arguments 2>&1 | Out-String
        [pscustomobject]@{ Code = $LASTEXITCODE; Out = $out }
    } finally {
        foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) }
    }
}

$r = Invoke-Installer -Arguments '-File', $deps, '-DryRun' -Environment @{ JB_WINGET = ''; JB_VSWHERE = '' }
Check 'dry run: exit 0' ($r.Code -eq 0)
Check 'dry run: bare id line carries the pinned flags' (
    $r.Out -match 'install --id Kitware\.CMake --exact --source winget --silent')
Check 'dry run: vs package gets --override with every --add' (
    $r.Out -match '--override "--quiet --wait --norestart --add Microsoft\.VisualStudio\.Workload\.VCTools --add Microsoft\.VisualStudio\.Component\.VC\.Llvm\.Clang --includeRecommended"')
Check 'dry run: names the setup.exe modify path' ($r.Out -match 'setup\.exe modify')
Check 'dry run: other managers'' tables are never read' ($r.Out -notmatch 'should-never-appear')

$r = Invoke-Installer -Arguments '-File', (Join-Path $root 'nope.toml') -Environment @{}
Check 'missing file: exit 2' ($r.Code -eq 2)

$empty = Join-Path $root 'empty.toml'
'[dev.apt]' + "`n" + 'packages = ["git"]' | Set-Content -LiteralPath $empty
$r = Invoke-Installer -Arguments '-File', $empty, '-DryRun' -Environment @{ JB_WINGET = '' }
Check 'no winget packages: exit 2, says so' ($r.Code -eq 2 -and $r.Out -match 'no \[GROUP\.winget\] packages')

$r = Invoke-Installer -Arguments '-File', $deps -Environment @{ JB_WINGET = ''; JB_VSWHERE = '' }
Check 'no winget, real run: exit 1, names the fix' ($r.Code -eq 1 -and $r.Out -match 'winget not found')

# A stub winget: `list` says "installed" only once `install` has run for that
# id (a marker file per id), and every call is logged. It answers the way the
# real tool does on a FRESH machine, where msstore's source agreement was
# never accepted (just-buildit/just-bashit#312): a list that does not name
# --source winget with --accept-source-agreements fails with
# SOURCE_AGREEMENTS_NOT_ACCEPTED (0x8A150046); an absent id is
# NO_APPLICATIONS_FOUND (0x8A150014), not 1.
$stub = Join-Path $root 'winget.cmd'
$log = Join-Path $root 'winget.log'
@"
@echo off
echo %* >> "$log"
if "%1"=="install" (
    echo. > "$root\inst-%3"
    exit /b 0
)
if not "%1"=="list" exit /b 9
rem Plain `if errorlevel` lines: an `exit /b` reached through `||` hands
rem the caller 0, which would make this stub accept any list.
echo %* | findstr /c:"--source winget" >nul
if errorlevel 1 exit /b -1978335162
echo %* | findstr /c:"--accept-source-agreements" >nul
if errorlevel 1 exit /b -1978335162
if exist "$root\inst-%3" exit /b 0
exit /b -1978335212
"@ | Set-Content -LiteralPath $stub -Encoding ascii

$plain = Join-Path $root 'plain.toml'
'[dev.winget]' + "`n" + 'packages = ["Kitware.CMake", "Git.Git"]' | Set-Content -LiteralPath $plain
$envStub = @{ JB_WINGET = $stub; JB_VSWHERE = '' }
$r = Invoke-Installer -Arguments '-File', $plain -Environment $envStub
$calls = @(Get-Content -LiteralPath $log)
Check 'real run, absent ids: exit 0' ($r.Code -eq 0)
Check 'real run: one install per id' (@($calls | Where-Object { $_ -match '^install ' }).Count -eq 2)
Check 'real run: install carries --disable-interactivity' (
    @($calls | Where-Object { $_ -match '^install .*--disable-interactivity' }).Count -eq 2)

Remove-Item -LiteralPath $log
$r = Invoke-Installer -Arguments '-File', $plain -Environment $envStub
$calls = if (Test-Path $log) { @(Get-Content -LiteralPath $log) } else { @() }
Check 're-run: exit 0' ($r.Code -eq 0)
Check 're-run: nothing is installed twice (list probe, not install exit code)' (
    @($calls | Where-Object { $_ -match '^install ' }).Count -eq 0)

# An install that "succeeds" but leaves the id unlisted is a failure: the
# probe decides, not the exit code.
$liar = Join-Path $root 'liar.cmd'
"@echo off`r`nif `"%1`"==`"list`" exit /b -1978335212`r`nexit /b 0" | Set-Content -LiteralPath $liar -Encoding ascii
$r = Invoke-Installer -Arguments '-File', $plain -Environment @{ JB_WINGET = $liar; JB_VSWHERE = '' }
Check 'install exits 0 but id still unlisted: exit 1' ($r.Code -eq 1)

# A list that cannot answer (any exit but 0 and NO_APPLICATIONS_FOUND) is an
# error naming its exit code, and nothing is installed over the top: before
# #312 it read as "absent", so an installed uv was upgraded.
$mute = Join-Path $root 'mute.cmd'
$muteLog = Join-Path $root 'mute.log'
"@echo off`r`necho %* >> `"$muteLog`"`r`nif `"%1`"==`"list`" exit /b -1978335162`r`nexit /b 0" |
    Set-Content -LiteralPath $mute -Encoding ascii
$r = Invoke-Installer -Arguments '-File', $plain -Environment @{ JB_WINGET = $mute; JB_VSWHERE = '' }
$calls = @(Get-Content -LiteralPath $muteLog)
Check 'a probe that cannot answer: exit 1, names the exit code' (
    $r.Code -eq 1 -and $r.Out -match 'exit code -1978335162, 0x8A150046')
Check 'a probe that cannot answer: nothing is installed' (
    @($calls | Where-Object { $_ -match '^install ' }).Count -eq 0)

# A vs_requires id is placed on a command line: refuse anything not a plain
# dotted name rather than trying to quote it.
$evil = Join-Path $root 'evil.toml'
@'
[dev.winget]
packages = ["Microsoft.VisualStudio.BuildTools"]
[dev.winget."Microsoft.VisualStudio.BuildTools"]
vs_requires = ["ok.id", "bad id; calc"]
'@ | Set-Content -LiteralPath $evil
$r = Invoke-Installer -Arguments '-File', $evil, '-DryRun' -Environment @{ JB_WINGET = ''; JB_VSWHERE = '' }
Check 'vs_requires with shell metacharacters: refused, exit 1' (
    $r.Code -eq 1 -and $r.Out -match 'not a workload or component id')

Remove-Item -Recurse -Force $root
"`n$pass passed, $fail failed"
exit $fail
