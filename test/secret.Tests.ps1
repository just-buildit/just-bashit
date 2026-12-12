#Requires -Version 7.0
# Behaviour tests for secret.ps1, the native Windows `jbx secret`.
#
# Real age and (when present) real gpg run, in a sandbox: JB_SECRETS_DIR and
# JB_SECRETS_CONFIG point inside it, GNUPGHOME is its own, and every case that
# runs the script does so in a CHILD pwsh, because it calls `exit`.
#
#   pwsh -NoProfile -File test/secret.Tests.ps1
#
# Exit status is the number of failed checks, so CI reads it directly.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

$Src = Join-Path (Split-Path -Parent $PSScriptRoot) 'src/just_bashit'
$Script = Join-Path $Src 'secret.ps1'
$pass = 0; $fail = 0
function Check($name, $cond) {
    if ($cond) { $script:pass++; "  ok    $name" } else { $script:fail++; "  FAIL  $name" }
}

$age = (Get-Command age -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1)
$ageKeygen = (Get-Command age-keygen -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1)
$gpg = (Get-Command gpg -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1)
if (-not $gpg) {
    $g = Join-Path $env:ProgramFiles 'Git\usr\bin\gpg.exe'
    if (Test-Path -LiteralPath $g) { $gpg = [pscustomobject]@{ Source = $g } }
}
if (-not $age -or -not $ageKeygen) {
    # winget links age into this directory; a shell started before the
    # install does not have it on PATH.
    $links = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links'
    foreach ($n in 'age', 'age-keygen') {
        $f = Join-Path $links "$n.exe"
        if (Test-Path -LiteralPath $f) {
            $o = [pscustomobject]@{ Source = $f }
            if ($n -eq 'age') { $age = $o } else { $ageKeygen = $o }
        }
    }
}
if (-not $age -or -not $ageKeygen) {
    # On CI a missing age FAILS: a skipped suite is not a pass.
    if ($env:GITHUB_ACTIONS -eq 'true') { "FAIL  age and age-keygen are not installed on this runner"; exit 1 }
    "SKIP: age and age-keygen are not installed (winget install FiloSottile.age)"
    exit 0
}

$root = Join-Path ([IO.Path]::GetTempPath()) "secret-test-$PID"
if (Test-Path $root) { Remove-Item -Recurse -Force $root }
New-Item -ItemType Directory -Path $root -Force | Out-Null
$store = Join-Path $root 'store'
$cfgDir = Join-Path $root 'cfg'
$cfg = Join-Path $cfgDir 'recipients'
New-Item -ItemType Directory -Path $cfgDir -Force | Out-Null
$ident = Join-Path $root 'age.key'
& $ageKeygen.Source -o $ident 2>$null
$pub = @((Get-Content $ident) | Where-Object { $_ -match '^# public key: (.+)$' } |
    ForEach-Object { $Matches[1] })[0]

function Write-Cfg([string[]]$Lines) { Set-Content -LiteralPath $cfg -Value $Lines }
Write-Cfg @("age $pub", "identity $ident", 'default_backend age')

function Invoke-Secret {
    param([string[]]$Arguments, [string]$InputText, [byte[]]$InputBytes, [hashtable]$Environment = @{})
    $psi = [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
    foreach ($a in @('-NoProfile', '-File', $Script) + $Arguments) { $psi.ArgumentList.Add($a) }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.Environment['JB_SECRETS_DIR'] = $store
    $psi.Environment['JB_SECRETS_CONFIG'] = $cfg
    foreach ($k in $Environment.Keys) { $psi.Environment[$k] = $Environment[$k] }
    $p = [Diagnostics.Process]::Start($psi)
    $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync()
    if ($null -ne $InputBytes) { $p.StandardInput.BaseStream.Write($InputBytes, 0, $InputBytes.Length); $p.StandardInput.BaseStream.Flush() }
    elseif ($null -ne $InputText) { $p.StandardInput.Write($InputText) }
    $p.StandardInput.Close()
    # A hang becomes a named failure: kill the child after 60 s and show
    # whatever it printed; the code is one no real run produces.
    if (-not $p.WaitForExit(60000)) {
        $p.Kill($true)
        $null = $o.Wait(2000); $null = $e.Wait(2000)
        $so = if ($o.IsCompleted) { $o.Result } else { '' }
        $se = if ($e.IsCompleted) { $e.Result } else { '' }
        "  HANG  secret.ps1 $($Arguments -join ' ') did not exit in 60 s; stdout: [$so] stderr: [$se]"
        return @{ Code = -999; Out = ''; Err = 'timed out' }
    }
    @{ Code = $p.ExitCode; Out = $o.Result; Err = $e.Result }
}

function Invoke-Pwsh {
    # A child pwsh running Command, killed after 60 s so a hang fails one
    # Check instead of cancelling the job. Returns its trimmed stdout.
    param([string]$Command, [hashtable]$Environment = @{})
    $psi = [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
    foreach ($a in @('-NoProfile', '-Command', $Command)) { $psi.ArgumentList.Add($a) }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.Environment['JB_SECRETS_DIR'] = $store
    $psi.Environment['JB_SECRETS_CONFIG'] = $cfg
    foreach ($k in $Environment.Keys) { $psi.Environment[$k] = $Environment[$k] }
    $p = [Diagnostics.Process]::Start($psi)
    $o = $p.StandardOutput.ReadToEndAsync(); $null = $p.StandardError.ReadToEndAsync()
    $p.StandardInput.Close()
    if (-not $p.WaitForExit(60000)) {
        $p.Kill($true)
        "  HANG  pwsh -Command '$Command' did not exit in 60 s"
        return 'HANG'
    }
    $o.Result.Trim()
}

"secret.ps1: age"
$pw0 = (Get-Process -Id $PID).Path
$r = Invoke-Secret @('set', 'GH_TOKEN') -InputText "s3cret-value`r`n"
Check 'set from the pipeline stores it' ($r.Code -eq 0 -and $r.Err -match 'stored GH_TOKEN \(age\)')
$file = Join-Path $store 'GH_TOKEN.age'
Check 'the file is the backend' (Test-Path -LiteralPath $file)
Check 'the ciphertext holds no plaintext' (-not ([IO.File]::ReadAllText($file) -match 's3cret-value'))
$acl = Get-Acl -LiteralPath $file
$me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$others = @($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) |
    Where-Object { $_.IdentityReference.Value -ne $me })
Check 'the stored file names only you in its ACL' ($others.Count -eq 0 -and $acl.AreAccessRulesProtected)
$dacl = Get-Acl -LiteralPath $store
Check 'the store directory is private too' (
    @($dacl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) |
        Where-Object { $_.IdentityReference.Value -ne $me }).Count -eq 0)

$r = Invoke-Secret @('get', 'GH_TOKEN')
Check 'get without --show or --clip refuses, naming both' ($r.Code -eq 1 -and $r.Err -match '--show' -and $r.Err -match '--clip' -and $r.Out -notmatch 's3cret')
$r = Invoke-Secret @('get', 'GH_TOKEN', '--show')
Check 'get --show prints the value, trailing CRLF of the pipeline dropped' ($r.Code -eq 0 -and $r.Out.TrimEnd() -eq 's3cret-value')
$r = Invoke-Secret @('get', '-Show', 'GH_TOKEN')
Check 'the PowerShell spelling -Show works' ($r.Code -eq 0 -and $r.Out.TrimEnd() -eq 's3cret-value')
$r = Invoke-Secret @('list')
Check 'list names the secret and its backend, no value' ($r.Out.Trim() -eq 'GH_TOKEN age')

$r = Invoke-Secret @('set', 'GH_TOKEN') -InputText ''
Check 'an empty value is refused' ($r.Code -eq 1 -and $r.Err -match 'empty value')
$r = Invoke-Secret @('get', 'GH_TOKEN', '--show')
Check 'and the stored secret survives it' ($r.Out.TrimEnd() -eq 's3cret-value')
$r = Invoke-Secret @('set', 'a b')
Check 'a bad name is refused' ($r.Code -eq 1 -and $r.Err -match 'bad secret name')
$r = Invoke-Secret @('set', 'X', 'extra') -InputText 'v'
Check 'a value as an argument is refused' ($r.Code -eq 1 -and $r.Err -match 'never an argument')
$r = Invoke-Secret @('get', 'NOPE', '--show')
Check 'an unknown secret names the list command' ($r.Code -eq 1 -and $r.Err -match "no secret 'NOPE'")

# A UTF-8 byte-order mark in front of piped input (Windows PowerShell 5.1 adds
# one under a UTF-8 console) is not part of the value.
$bomIn = [byte[]](0xEF, 0xBB, 0xBF) + [Text.Encoding]::ASCII.GetBytes('tok123')
$r = Invoke-Secret @('set', 'BOMT', '--backend', 'age') -InputBytes $bomIn
$r2 = Invoke-Secret @('run', 'BOMT=V', '--', $pw0, '-NoProfile', '-Command', '[Console]::Out.Write([BitConverter]::ToString([Text.Encoding]::UTF8.GetBytes($env:V)))')
Check 'a BOM at the front of the piped value is dropped before it is stored' ($r.Code -eq 0 -and $r2.Out -eq '74-6F-6B-31-32-33')
$null = Invoke-Secret @('rm', 'BOMT')
$r = Invoke-Secret @('set', 'BOMONLY', '--backend', 'age') -InputBytes ([byte[]](0xEF, 0xBB, 0xBF))
Check 'a stdin of only a BOM is the clean empty-value error' ($r.Code -eq 1 -and $r.Err -match 'empty value' -and $r.Err -notmatch 'OperationStopped|outside the bounds')

"secret.ps1: run"
$pw = (Get-Process -Id $PID).Path
$r = Invoke-Secret @('run', 'GH_TOKEN=MYVAR', '--', $pw, '-NoProfile', '-Command', '[Console]::Out.Write($env:MYVAR)')
Check 'run hands the value to CMD as VAR' ($r.Code -eq 0 -and $r.Out -eq 's3cret-value')
$r = Invoke-Secret @('run', 'GH_TOKEN', '--', $pw, '-NoProfile', '-Command', '[Console]::Out.Write($env:GH_TOKEN)')
Check 'VAR defaults to NAME' ($r.Out -eq 's3cret-value')
$r = Invoke-Secret @('run', 'GH_TOKEN=Z', '-Exec', $pw, '-NoProfile', '-Command', '[Console]::Out.Write($env:Z)')
Check '-Exec separates the secrets from CMD, as -- does (PowerShell eats a bare --)' ($r.Out -eq 's3cret-value')
$r = Invoke-Secret @('run', 'GH_TOKEN=X', '--', $pw, '-NoProfile', '-Command', 'exit 7')
Check "run exits with CMD's status" ($r.Code -eq 7)
$r = Invoke-Secret @('run', 'GH_TOKEN=path', '--', $pw, '-NoProfile', '-Command', 'exit 0')
Check 'run refuses PATH (any case) as a VAR' ($r.Code -eq 1 -and $r.Err -match 'changes how CMD runs')
$r = Invoke-Secret @('run', 'GH_TOKEN=1X', '--', $pw)
Check 'run refuses a VAR that is not a name' ($r.Code -eq 1 -and $r.Err -match 'not an environment variable name')
$r = Invoke-Secret @('run', 'NOPE', '--', $pw, '-NoProfile', '-Command', 'exit 0')
Check 'run with an unknown secret runs nothing' ($r.Code -eq 1 -and $r.Err -match "no secret 'NOPE'")
$r = Invoke-Secret @('run', 'GH_TOKEN')
Check 'run needs -- and a command' ($r.Code -eq 1 -and $r.Err -match 'usage')
$bat = Join-Path $root 'x.cmd'
Set-Content -LiteralPath $bat -Value '@echo off'
$r = Invoke-Secret @('run', 'GH_TOKEN', '--', $bat, 'a&b')
Check 'a .cmd with a cmd metacharacter in an argument is refused' ($r.Code -eq 1 -and $r.Err -match 'metacharacter')

"secret.ps1: config"
Write-Cfg @("age $pub", "identity $ident", 'bogus 1')
$r = Invoke-Secret @('set', 'Y') -InputText 'v'
Check 'an unknown config key is an error, not a skipped line' ($r.Code -eq 1 -and $r.Err -match "unknown key 'bogus'")
Write-Cfg @('age notarecipient', "identity $ident")
$r = Invoke-Secret @('set', 'Y', '--backend', 'age') -InputText 'v'
Check 'a bare word that is not an age1 recipient is refused' ($r.Code -eq 1 -and $r.Err -match 'neither a recipient')
Write-Cfg @('age relative\key.pub', "identity $ident")
$r = Invoke-Secret @('set', 'Y', '--backend', 'age') -InputText 'v'
Check 'a relative path is never looked up' ($r.Code -eq 1 -and $r.Err -match 'neither a recipient')
Write-Cfg @('gpg 1234ABCD')
$r = Invoke-Secret @('set', 'Y', '--backend', 'gpg') -InputText 'v'
Check 'a short gpg key id is refused' ($r.Code -eq 1 -and $r.Err -match 'not a full fingerprint')
Write-Cfg @("age $pub")
$r = Invoke-Secret @('get', 'GH_TOKEN', '--show')
Check 'no identity is one error line naming what to add' ($r.Code -eq 1 -and $r.Err -match 'no age identity')
Write-Cfg @("age $pub", "identity $ident", 'default_backend age')

# The config's ACL: someone else who can write it chooses the recipients.
& icacls $cfg /grant '*S-1-1-0:(W)' *> $null
$r = Invoke-Secret @('set', 'Y', '--backend', 'age') -InputText 'v'
Check 'a config another principal can write is refused, with the icacls fix' (
    $r.Code -eq 1 -and $r.Err -match 'S-1-1-0' -and $r.Err -match 'icacls')
& icacls $cfg /remove '*S-1-1-0' *> $null
$r = Invoke-Secret @('set', 'Y', '--backend', 'age') -InputText 'v'
Check 'and works again once the entry is removed' ($r.Code -eq 0)
& icacls $ident /grant '*S-1-1-0:(R)' *> $null
$r = Invoke-Secret @('get', 'GH_TOKEN', '--show')
Check 'an age identity another principal can read is refused' ($r.Code -eq 1 -and $r.Err -match 'readable by others')
& icacls $ident /remove '*S-1-1-0' *> $null

"secret.ps1: rm, tools"
$r = Invoke-Secret @('rm', 'Y', 'GH_TOKEN')
Check 'rm removes and says so' ($r.Code -eq 0 -and -not (Test-Path (Join-Path $store 'GH_TOKEN.age')))
$r = Invoke-Secret @('rm', 'GH_TOKEN')
Check 'rm of a missing secret is an error' ($r.Code -eq 1)
$r = Invoke-Secret @('set', 'Z') -InputText 'v' -Environment @{ JB_AGE = '' }
Check 'a missing tool is one line naming the package' ($r.Code -eq 1 -and $r.Err -match 'age is not installed' -and $r.Err -match 'FiloSottile.age')
$r = Invoke-Secret @('frobnicate')
Check 'an unknown command is an error' ($r.Code -eq 1 -and $r.Err -match 'unknown command')

"secret.ps1: dpapi (no key file, no config)"
Set-Content -LiteralPath $cfg -Value '# nothing here'
# Diagnostics: is DPAPI or default-backend resolution (gpg.exe) the slow one?
$sw = [Diagnostics.Stopwatch]::StartNew()
$r = Invoke-Secret @('set', 'D1', '--backend', 'dpapi') -InputText 'dp-value'
"  time  set --backend dpapi: $($sw.ElapsedMilliseconds) ms"
# Which gpg does this machine have? Resolved the way the product does.
$gpgPath = Invoke-Pwsh ". '$Script'; Find-JbTool -Name gpg"
"  diag  Find-JbTool gpg -> [$gpgPath]"
if ($gpgPath) { "  diag  $(& $gpgPath --version 2>&1 | Select-Object -First 1)" }
# Default path with the real probe, in a child that is killed if it hangs.
$sw.Restart()
$gb = Invoke-Pwsh ". '$Script'; Get-JbDefaultBackend"
"  time  Get-JbDefaultBackend: $($sw.ElapsedMilliseconds) ms (-> $gb)"
Check 'the real default-backend probe finishes, and names a backend' ($gb -in 'dpapi', 'gpg')
# Default path with the gpg probe stubbed: no dependence on the host's gpg.
$gb = Invoke-Pwsh ". '$Script'; function Test-JbGpgKey { `$false }; Get-JbDefaultBackend"
Check 'with no gpg key and no default_backend, the default is dpapi' ($gb -eq 'dpapi')
# A gpg that never exits must not hang the probe: it times out to "no key".
$slow = Join-Path $root 'slow-gpg.cmd'
Set-Content -LiteralPath $slow -Value "@powershell -NoProfile -Command Start-Sleep 60"
$sw.Restart()
$gb = Invoke-Pwsh ". '$Script'; `$script:JbProbeTimeoutSec = 2; Test-JbGpgKey" @{ JB_GPG = $slow }
Check 'a gpg that never exits times out to no key' ($gb -eq 'False' -and $sw.ElapsedMilliseconds -lt 30000)
"  time  hung-gpg probe: $($sw.ElapsedMilliseconds) ms"
Check 'set --backend dpapi stores a .dpapi file' ($r.Code -eq 0 -and (Test-Path -LiteralPath (Join-Path $store 'D1.dpapi')))
Check 'the blob holds no plaintext' (-not ([Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes((Join-Path $store 'D1.dpapi'))) -match 'dp-value'))
$r = Invoke-Secret @('get', 'D1', '--show')
Check 'dpapi round-trips' ($r.Code -eq 0 -and $r.Out.TrimEnd() -eq 'dp-value')
$r = Invoke-Secret @('run', 'D1=V', '--', $pw, '-NoProfile', '-Command', '[Console]::Out.Write($env:V)')
Check 'run reads a dpapi secret' ($r.Out -eq 'dp-value')
$r = Invoke-Secret @('list')
Check 'list shows the dpapi backend' ($r.Out -match '(?m)^D1 dpapi\s*$')
[IO.File]::WriteAllBytes((Join-Path $store 'D1.dpapi'), [byte[]](1, 2, 3))
$r = Invoke-Secret @('get', 'D1', '--show')
Check 'a blob DPAPI cannot open is one line naming why' ($r.Code -eq 1 -and $r.Err -match 'another account or machine')
$null = Invoke-Secret @('set', 'D1', '--backend', 'dpapi') -InputText 'dp-value'
Write-Cfg @("age $pub", "identity $ident", 'default_backend age')
$r = Invoke-Secret @('migrate', 'D1', '--to', 'age')
Check 'migrate dpapi -> age' ($r.Code -eq 0 -and (Test-Path (Join-Path $store 'D1.age')) -and -not (Test-Path (Join-Path $store 'D1.dpapi')))
$r = Invoke-Secret @('get', 'D1', '--show')
Check 'the migrated value is the same' ($r.Out.TrimEnd() -eq 'dp-value')
$r = Invoke-Secret @('migrate', 'D1', '--to', 'dpapi')
Check 'migrate age -> dpapi' ($r.Code -eq 0 -and (Test-Path (Join-Path $store 'D1.dpapi')))
$r = Invoke-Secret @('rekey')
Check 'rekey re-protects a dpapi secret' ($r.Code -eq 0 -and $r.Err -match 'rekeyed D1 \(dpapi\)')
$r = Invoke-Secret @('get', 'D1', '--show')
Check 'and the value survives it' ($r.Out.TrimEnd() -eq 'dp-value')
$r = Invoke-Secret @('set', 'D1', '--backend', 'rot13') -InputText 'x'
Check 'an unknown backend names the three' ($r.Code -eq 1 -and $r.Err -match 'dpapi, gpg or age')
$r = Invoke-Secret @('rm', 'D1')
Check 'rm removes a dpapi secret' ($r.Code -eq 0 -and -not (Test-Path (Join-Path $store 'D1.dpapi')))
Write-Cfg @("age $pub", "identity $ident", 'default_backend age')

if ($gpg) {
    "secret.ps1: gpg, migrate, rekey"
    $gh = Join-Path $root 'gnupg'
    New-Item -ItemType Directory -Path $gh -Force | Out-Null
    # Forward slashes: the MSYS gpg Git ships misreads a C:\ GNUPGHOME.
    $ghHome = $gh -replace '\\', '/'
    $env:GNUPGHOME = $ghHome
    & $gpg.Source --batch --quiet --passphrase '' --quick-gen-key 'jb test <jb@example.com>' default default never *> $null
    $genv = @{ GNUPGHOME = $ghHome }
    $haveKey = [bool](& $gpg.Source --batch --list-secret-keys --with-colons 2>$null | Where-Object { $_ -match '^sec' })
    if ($haveKey) {
        Write-Cfg @("age $pub", "identity $ident")
        $null = Invoke-Secret @('set', 'T1', '--backend', 'age') -InputText 'tok-1' -Environment $genv
        $r = Invoke-Secret @('migrate', 'T1', '--to', 'gpg') -Environment $genv
        Check 'migrate age -> gpg' ($r.Code -eq 0 -and (Test-Path (Join-Path $store 'T1.gpg')) -and -not (Test-Path (Join-Path $store 'T1.age')))
        $r = Invoke-Secret @('get', 'T1', '--show') -Environment $genv
        Check 'the migrated value is the same' ($r.Out.TrimEnd() -eq 'tok-1')
        $r = Invoke-Secret @('migrate', 'T1', '--to', 'gpg') -Environment $genv
        Check 'migrate to the backend it has is a no-op' ($r.Code -eq 0 -and $r.Err -match 'already gpg')
        $r = Invoke-Secret @('rekey') -Environment $genv
        Check 'rekey re-encrypts every secret' ($r.Code -eq 0 -and $r.Err -match 'rekeyed T1 \(gpg\)')
        $r = Invoke-Secret @('get', 'T1', '--show') -Environment $genv
        Check 'and the value survives it' ($r.Out.TrimEnd() -eq 'tok-1')
        $r = Invoke-Secret @('set', 'T2') -InputText 'tok-2' -Environment $genv
        Check 'with a gpg secret key and no default_backend, set picks gpg' ($r.Err -match 'stored T2 \(gpg\)')
    } else { '  skip  gpg migrate/rekey: no gpg key could be generated here' }
    & (Join-Path (Split-Path -Parent $gpg.Source) 'gpgconf.exe') --kill gpg-agent 2>$null
    Remove-Item Env:GNUPGHOME
} else {
    "  skip  gpg cases: gpg not found"
}

Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
"$pass passed, $fail failed"
exit $fail
