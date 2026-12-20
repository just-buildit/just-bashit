# Behaviour tests for update-path.ps1, the native Windows user-Path writer.
#
#   pwsh -NoProfile -File test/update-path.Tests.ps1
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File test/update-path.Tests.ps1
#
# Every run points JB_WIN_ENV_KEY at a scratch HKCU key it deletes again, so
# the real user Path is never read or written (and the environment-change
# broadcast is skipped, as the script does for any non-default key). This
# replaces the Windows half of the removed get-jb-ps1.windows.ps1.
#
# Exit status is the number of failed checks.
param()

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$Script = Join-Path (Split-Path -Parent $PSScriptRoot) 'src\just_bashit\update-path.ps1'
$pass = 0; $fail = 0
function Check($name, $cond) {
    if ($cond) { $script:pass++; "  ok    $name" } else { $script:fail++; "  FAIL  $name" }
}
"edition: $($PSVersionTable.PSEdition) $($PSVersionTable.PSVersion)"

$key = "HKCU:\Software\just-bashit-test\update-path-$PID"
$dir = Join-Path ([IO.Path]::GetTempPath()) "jb-up-$PID\.local\bin"
$exe = (Get-Process -Id $PID).Path
$env:JB_WIN_ENV_KEY = $key
Remove-Item Env:JB_RELOAD_MARKER -ErrorAction SilentlyContinue

function Invoke-Up {
    $out = & $exe -NoProfile -ExecutionPolicy Bypass -File $Script @args 2>&1 | Out-String
    [pscustomobject]@{ Out = $out; Code = $LASTEXITCODE }
}
function Get-RawPath {
    $k = Get-Item -LiteralPath $key
    [pscustomobject]@{
        Raw  = [string]$k.GetValue('Path', '', 'DoNotExpandEnvironmentNames')
        Kind = [string]$k.GetValueKind('Path')
    }
}

try {
    New-Item -Path $key -Force | Out-Null
    # A user Path the way Windows keeps it: REG_EXPAND_SZ with an unexpanded
    # %VAR%, which a naive rewrite would expand for good.
    New-ItemProperty -LiteralPath $key -Name Path -PropertyType ExpandString `
        -Value '%USERPROFILE%\bin;C:\Tools' | Out-Null

    $r = Invoke-Up -Dir $dir -DryRun
    Check 'dry run: says it would append, exit 0' ($r.Code -eq 0 -and $r.Out -match 'would append')
    Check '... and writes nothing' ((Get-RawPath).Raw -eq '%USERPROFILE%\bin;C:\Tools')

    $r = Invoke-Up -Dir $dir
    $p = Get-RawPath
    Check 'appends the directory, exit 0' ($r.Code -eq 0 -and $r.Out -match 'appended')
    Check '... after every existing entry' ($p.Raw -eq "%USERPROFILE%\bin;C:\Tools;$dir")
    Check '... keeping %VAR% unexpanded' ($p.Raw -like '%USERPROFILE%\bin;*')
    Check '... and the value type' ($p.Kind -eq 'ExpandString')

    $r = Invoke-Up -Dir $dir
    Check 'a second run changes nothing' (
        $r.Out -match 'already has' -and (Get-RawPath).Raw -eq "%USERPROFILE%\bin;C:\Tools;$dir")

    # An entry that only EXPANDS to the directory counts as present.
    $env:JB_UP_TEST_ROOT = Split-Path -Parent (Split-Path -Parent $dir)
    Set-ItemProperty -LiteralPath $key -Name Path -Value '%JB_UP_TEST_ROOT%\.local\bin\'
    $r = Invoke-Up -Dir $dir
    Check 'an entry that expands to the directory (trailing slash too) is found' (
        $r.Out -match 'already has' -and (Get-RawPath).Raw -eq '%JB_UP_TEST_ROOT%\.local\bin\')
    Remove-Item Env:JB_UP_TEST_ROOT

    # No Path value yet, and no key at all.
    Remove-ItemProperty -LiteralPath $key -Name Path
    $r = Invoke-Up -Dir $dir
    Check 'a key with no Path value gets one' ((Get-RawPath).Raw -eq $dir)
    Remove-Item -LiteralPath $key -Recurse
    $r = Invoke-Up -Dir $dir
    Check 'a missing key is created' ($r.Code -eq 0 -and (Get-RawPath).Raw -eq $dir)

    # -Front: first on the user Path, moved there if it is further down.
    function Write-RawPath($v) {
        New-ItemProperty -LiteralPath $key -Name Path -PropertyType ExpandString -Value $v -Force | Out-Null
    }
    Write-RawPath '%USERPROFILE%\bin;C:\Tools'
    $r = Invoke-Up -Dir $dir -Front -DryRun
    Check '-Front dry run: says it would put it first, writes nothing' (
        $r.Out -match 'would put .* first' -and (Get-RawPath).Raw -eq '%USERPROFILE%\bin;C:\Tools')
    $r = Invoke-Up -Dir $dir -Front
    $p = Get-RawPath
    Check '-Front: a new directory goes first, the rest keep order and %VARS%' (
        $r.Code -eq 0 -and $p.Raw -eq "$dir;%USERPROFILE%\bin;C:\Tools" -and $p.Kind -eq 'ExpandString')
    $r = Invoke-Up -Dir $dir -Front
    Check '-Front: already first changes nothing' ($r.Out -match 'already first' -and (Get-RawPath).Raw -eq "$dir;%USERPROFILE%\bin;C:\Tools")
    Write-RawPath "%USERPROFILE%\bin;$dir\;C:\Tools"
    $r = Invoke-Up -Dir $dir -Front -DryRun
    Check '-Front dry run: one further down would be moved, nothing written' (
        $r.Out -match 'would move' -and (Get-RawPath).Raw -eq "%USERPROFILE%\bin;$dir\;C:\Tools")
    $r = Invoke-Up -Dir $dir -Front
    Check '-Front: one further down (trailing slash too) is moved first, not duplicated' (
        $r.Out -match 'moved first' -and (Get-RawPath).Raw -eq "$dir;%USERPROFILE%\bin;C:\Tools")
    $r = Invoke-Up -Dir $dir
    Check 'without -Front, present anywhere is still unchanged' ($r.Out -match 'unchanged' -and (Get-RawPath).Raw -eq "$dir;%USERPROFILE%\bin;C:\Tools")

    # The calling session is told through the reload marker.
    $marker = Join-Path ([IO.Path]::GetTempPath()) "jb-up-marker-$PID"
    Remove-Item $marker -ErrorAction SilentlyContinue
    $env:JB_RELOAD_MARKER = $marker
    $r = Invoke-Up -Dir $dir
    Check 'run through jbx: a path line reaches the reload marker' (
        (Test-Path $marker) -and (Get-Content $marker) -contains "path $dir")
    Remove-Item $marker -ErrorAction SilentlyContinue
    $r = Invoke-Up -Dir $dir -DryRun
    Check 'a dry run writes no marker line' (-not (Test-Path $marker))
    Remove-Item Env:JB_RELOAD_MARKER
} finally {
    Remove-Item -LiteralPath $key -Recurse -ErrorAction SilentlyContinue
    Remove-Item Env:JB_WIN_ENV_KEY, Env:JB_UP_TEST_ROOT -ErrorAction SilentlyContinue
}
"`n$pass passed, $fail failed"
exit $fail
