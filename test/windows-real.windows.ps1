#Requires -Version 7.3
<#
.SYNOPSIS
    The native Windows scripts doing their real jobs on a real, elevated
    Windows machine -- the half no stub can answer.

.DESCRIPTION
    Every other native test runs the scripts against sandboxes and stubs.
    This one changes the machine: it installs and starts the OpenSSH server,
    writes the real registry Path, installs a real winget package, and
    broadcasts a real WM_SETTINGCHANGE. It is meant for a DISPOSABLE
    machine -- a GitHub Actions Windows runner, which is elevated -- and
    refuses to run anywhere else: test/run-pwsh-tests.ps1 runs it only with
    JB_REAL_WINDOWS_RUNS=1, which the CI job sets, and fails the CI run if
    the variable is missing there, so the job cannot go green by skipping it.

    Proven here, each by looking at the machine afterwards:

      windows-sshd.ps1   run for real with a throwaway key: the sshd service
                         is Running and Automatic, port 22 listens and
                         answers an SSH banner, sshd_config is key-only, the
                         key is in the authorized-keys file sshd reads, a
                         login with the key works (the login shell is
                         pwsh) and a password-only login is refused. Then
                         everything the script created is stopped and
                         removed, and the machine is looked at again:
                         service Stopped, nothing listening, the key gone.

      install-deps.ps1   with msstore's source agreement never accepted
                         (the runner's state, a fresh box's): Git from the
                         runner image and age from winget both read as
                         already installed, nothing is installed or
                         upgraded, and the run exits 0 (#312).

      setup-system.ps1  `-Steps tools` installs uv with real winget: the
                         step reports ok (it checks uv on ITS OWN process
                         PATH after the install, so that is the process-PATH
                         proof), the reload marker names the Links directory,
                         the User Path in the registry holds it, and uv runs.
                         Add-JbNewPathEntry, lifted out of the script, is
                         then driven against the real registry: a directory
                         added to the User Path afterwards reaches this
                         process's PATH and the marker.

      update-path.ps1    run against the real HKCU\Environment: the
                         directory is in the registry Path once (a second
                         run changes nothing), and a window in this process
                         RECEIVES the WM_SETTINGCHANGE "Environment"
                         broadcast -- the signal that makes new windows see
                         the Path.

    Each is proven by sabotage: remove the product behaviour (stop the
    service, drop the Path line, skip the broadcast) and the check named
    above goes red. The sabotage runs are in the PR that added this file.

    The service, config, authorized keys, login-shell value, firewall rules,
    scheduled tasks, User Path and winget's uv are put back, pass or fail.
    NOT undone, because the runner is disposable: the OpenSSH.Server Windows
    capability when this run installed it, an sshd_config written when none
    existed before (sshd writes its default on first start), and the
    %ProgramData%\ssh ACL changes windows-sshd.ps1 makes (its icacls
    inheritance strip). Do not run this on a machine you care about. What a
    hosted runner cannot do is named in the PR: a UAC prompt cannot be clicked, so the
    unelevated-to-elevated hop in setup-system's sshd step stays covered by
    its dry-run test only.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$PSNativeCommandArgumentPassing = 'Standard'
$InformationPreference = 'Continue'

$pass = 0; $fail = 0
function Check($name, $cond) {
    if ($cond) { $script:pass++; "  ok    $name" } else { $script:fail++; "  FAIL  $name" }
}

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if ($env:JB_REAL_WINDOWS_RUNS -ne '1') {
    throw 'windows-real: set JB_REAL_WINDOWS_RUNS=1 to run this; it changes the machine'
}
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'windows-real: must run elevated (a disposable CI runner is)'
}

$Src = Join-Path (Split-Path -Parent $PSScriptRoot) 'src\just_bashit'
$Pwsh = (Get-Process -Id $PID).Path
$Work = Join-Path ([IO.Path]::GetTempPath()) "jb-real-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
New-Item -ItemType Directory -Path $Work -Force | Out-Null
$sshBin = Join-Path $env:SystemRoot 'System32\OpenSSH'

function Get-RegPath {
    # The raw Path value and its kind, so it can be put back exactly.
    param([string]$Key)
    $k = Get-Item -LiteralPath $Key
    $has = $k.GetValueNames() -contains 'Path'
    [pscustomobject]@{
        Has  = $has
        Raw  = if ($has) { [string]$k.GetValue('Path', '', 'DoNotExpandEnvironmentNames') } else { '' }
        Kind = if ($has) { [string]$k.GetValueKind('Path') } else { 'ExpandString' }
    }
}
function Write-RegPath {
    param([string]$Key, $State)
    if ($State.Has) {
        New-ItemProperty -LiteralPath $Key -Name Path -Value $State.Raw -PropertyType $State.Kind -Force | Out-Null
    } else {
        Remove-ItemProperty -LiteralPath $Key -Name Path -ErrorAction SilentlyContinue
    }
}
$UserEnvKey = 'HKCU:\Environment'

# ===========================================================================
# 1. windows-sshd.ps1, for real
# ===========================================================================
"== windows-sshd.ps1: install, start, listen, key login, stop, remove"
$sshdDir = Join-Path $env:ProgramData 'ssh'
$config = Join-Path $sshdDir 'sshd_config'
$adminKeys = Join-Path $sshdDir 'administrators_authorized_keys'
$userKeys = Join-Path $HOME '.ssh\authorized_keys'
$regShellKey = 'HKLM:\SOFTWARE\OpenSSH'

# What is there before, so "remove" can be checked against it.
$svc0 = Get-Service sshd -ErrorAction SilentlyContinue
$svcType0 = if ($svc0) { [string](Get-CimInstance Win32_Service -Filter "Name='sshd'").StartMode } else { $null }
$svcRun0 = $svc0 -and $svc0.Status -eq 'Running'
$cfg0 = if (Test-Path -LiteralPath $config) { [IO.File]::ReadAllBytes($config) } else { $null }
$adm0 = if (Test-Path -LiteralPath $adminKeys) { [IO.File]::ReadAllBytes($adminKeys) } else { $null }
$usr0 = if (Test-Path -LiteralPath $userKeys) { [IO.File]::ReadAllBytes($userKeys) } else { $null }
$shell0 = (Get-ItemProperty -LiteralPath $regShellKey -ErrorAction SilentlyContinue |
        Select-Object -ExpandProperty DefaultShell -ErrorAction SilentlyContinue)
$rule0 = [bool](Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue)
$wslRule0 = [bool](Get-NetFirewallRule -Name 'jb-sshd-wsl' -ErrorAction SilentlyContinue)

# The WSL rule is only written when a WSL adapter exists, and a hosted runner
# has none. Give it one when Hyper-V allows: an internal switch named WSL
# makes the adapter `vEthernet (WSL)` that windows-sshd.ps1 scopes the rule
# to. Where that is impossible the rule is asserted ABSENT instead (below)
# -- on a local run only: on CI (GITHUB_ACTIONS=true) a missing switch fails
# the run, so the rule-creation path cannot go untested without anyone
# noticing.
$madeSwitch = $false
if ((Get-Command New-VMSwitch -ErrorAction SilentlyContinue) -and -not (Get-VMSwitch -Name WSL -ErrorAction SilentlyContinue)) {
    try { New-VMSwitch -Name WSL -SwitchType Internal -ErrorAction Stop | Out-Null; $madeSwitch = $true }
    catch { "    | no WSL switch: $($_.Exception.Message)" }
}
$wslAdapter = [bool](Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'vEthernet (WSL*' })
if ($env:GITHUB_ACTIONS -eq 'true') {
    Check 'on CI a WSL adapter exists, so the jb-sshd-wsl rule-creation path is exercised (no silent degrade)' $wslAdapter
}
"    | WSL adapter present for the rule: $wslAdapter"

$key = Join-Path $Work 'k'
& (Join-Path $sshBin 'ssh-keygen.exe') -q -t ed25519 -N '' -C 'jb-real-test' -f $key
Check 'a throwaway ed25519 key was generated' ((Test-Path $key) -and (Test-Path "$key.pub"))
$blob = ((Get-Content -LiteralPath "$key.pub" -Raw).Trim() -split ' ')[1]

try {
    # A clean start: stopped and NOT automatic, so Running and Automatic after
    # the run are windows-sshd.ps1's doing (a sabotage run found the
    # Automatic check passing with the script's Set-Service removed, because
    # the image already had it Automatic).
    if ($svc0) {
        Stop-Service sshd -Force -ErrorAction SilentlyContinue
        Set-Service sshd -StartupType Manual
    }
    $out = & $Pwsh -NoProfile -File (Join-Path $Src 'windows-sshd.ps1') -KeysFile "$key.pub" -User $env:USERNAME 2>&1 |
        ForEach-Object { "$_" }
    $code = $LASTEXITCODE
    $out | ForEach-Object { "    | $_" }
    Check 'windows-sshd.ps1 exits 0' ($code -eq 0)

    $svc = Get-Service sshd -ErrorAction SilentlyContinue
    Check 'the sshd service is Running' ($svc -and $svc.Status -eq 'Running')
    Check 'the sshd service starts automatically' (
        [string](Get-CimInstance Win32_Service -Filter "Name='sshd'").StartMode -eq 'Auto')
    Check 'something listens on port 22' (
        [bool](Get-NetTCPConnection -State Listen -LocalPort 22 -ErrorAction SilentlyContinue))

    $banner = ''
    try {
        $c = [Net.Sockets.TcpClient]::new()
        $c.Connect('127.0.0.1', 22)
        $reader = [IO.StreamReader]::new($c.GetStream())
        $c.ReceiveTimeout = 5000
        $banner = $reader.ReadLine()
        $c.Close()
    } catch { $banner = "error: $($_.Exception.Message)" }
    Check "port 22 answers an SSH banner ($banner)" ($banner -like 'SSH-2.0-OpenSSH*')

    $cfg = Get-Content -LiteralPath $config -Raw
    Check 'sshd_config turns passwords off' ($cfg -match '(?m)^\s*PasswordAuthentication\s+no\b')
    Check 'sshd_config turns public keys on' ($cfg -match '(?m)^\s*PubkeyAuthentication\s+yes\b')
    $isAdmin = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    $authFile = if ($isAdmin) { $adminKeys } else { $userKeys }
    Check "the key is in the authorized-keys file sshd reads ($authFile)" (
        (Test-Path -LiteralPath $authFile) -and ((Get-Content -LiteralPath $authFile -Raw) -match [regex]::Escape($blob)))
    Check 'the rescope task was registered' (
        [bool](Get-ScheduledTask -TaskPath '\just-bashit\' -TaskName 'jb-sshd-wsl-rescope' -ErrorAction SilentlyContinue))
    $ruleNow = [bool](Get-NetFirewallRule -Name 'jb-sshd-wsl' -ErrorAction SilentlyContinue)
    Check "the jb-sshd-wsl firewall rule exists exactly when a WSL adapter does (adapter=$wslAdapter, rule=$ruleNow)" (
        $ruleNow -eq $wslAdapter)
    Check 'the login shell is pwsh.exe' (
        (Get-ItemProperty -LiteralPath $regShellKey).DefaultShell -like '*\PowerShell\7\pwsh.exe')

    $sshArgs = @('-o', 'BatchMode=yes', '-o', 'StrictHostKeyChecking=no', '-o', 'UserKnownHostsFile=NUL',
        '-o', 'ConnectTimeout=15', '-p', '22')
    $login = & (Join-Path $sshBin 'ssh.exe') @sshArgs -i $key "$env:USERNAME@127.0.0.1" 'echo jb-real-login-ok' 2>&1 |
        ForEach-Object { "$_" }
    Check "a login with the key works ($($login -join ' | '))" ($login -match 'jb-real-login-ok')

    # Ask the SERVER what it offers. BatchMode alone would fail this login
    # whatever the config says (it forbids the password prompt), so the
    # assertion is on the list sshd sends back: publickey yes, password no.
    $pw = & (Join-Path $sshBin 'ssh.exe') -v @sshArgs -o PubkeyAuthentication=no -o PreferredAuthentications=password `
        "$env:USERNAME@127.0.0.1" 'echo should-not-run' 2>&1 | ForEach-Object { "$_" }
    $offered = @($pw | Where-Object { $_ -match 'Authentications that can continue:' }) -join ' '
    # Exactly publickey: password AND keyboard-interactive (a password prompt
    # on Windows OpenSSH) are both refused.
    Check "the server offers exactly publickey ($offered)" (
        ($offered -match 'continue:\s*publickey\s*$') -and -not ($pw -match 'should-not-run'))

    # The config this script wrote must also pass sshd -t on the OLDER
    # Windows OpenSSH builds still in the field (in-box 7.7p1, 8.1p1, 8.6p1;
    # run here: 7.7, 7.9, 8.1 and 8.6;
    # KbdInteractiveAuthentication has been a keyword since well before
    # 8.7, but that is read from the source, so it is run here against real
    # binaries). Each zip is pinned by SHA-256; a hash mismatch fails.
    $old = @(
        @{ Tag = 'v7.7.2.0p1-Beta'; Sha = '8631f00013116388362cb06f3e6fd2c44c8e57d8f857033111f98feb34fa5bce' },
        @{ Tag = 'v7.9.0.0p1-Beta'; Sha = 'fe297667f80f9021e374dd64ce286dcdc50fbf68311765c0336f1ea5fbcb5893' },
        @{ Tag = 'v8.1.0.0p1-Beta'; Sha = 'c99240af89452610f66b7ce54c4fa3180b66aae2bc326afc2aac8fc1dd48f488' },
        @{ Tag = 'V8.6.0.0p1-Beta'; Sha = '9f9215dc0b823264d52603f4767d8531880ddfa9aedf16404923814c0ab086b7' })
    foreach ($o in $old) {
        $zip = Join-Path $Work "$($o.Tag).zip"
        Invoke-WebRequest -UseBasicParsing -Uri "https://github.com/PowerShell/Win32-OpenSSH/releases/download/$($o.Tag)/OpenSSH-Win64.zip" -OutFile $zip
        $sha = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
        Check "the pinned $($o.Tag) zip matches its SHA-256 ($sha)" ($sha -eq $o.Sha)
        if ($sha -ne $o.Sha) { continue }
        $dir = Join-Path $Work "old-$($o.Tag)"
        Expand-Archive -LiteralPath $zip -DestinationPath $dir -Force
        $oldSshd = Get-ChildItem -LiteralPath $dir -Recurse -Filter sshd.exe | Select-Object -First 1
        $oldCfg = Join-Path $Work "sshd_config.$($o.Tag)"
        Copy-Item -LiteralPath $config -Destination $oldCfg
        $good = & $oldSshd.FullName -t -f $oldCfg 2>&1 | ForEach-Object { "$_" }
        Check "$($o.Tag) sshd -t accepts the config windows-sshd.ps1 wrote ($($good -join ' | '))" ($LASTEXITCODE -eq 0)
        # A control, so the check above cannot be a binary that accepts anything.
        Add-Content -LiteralPath $oldCfg -Value 'NoSuchKeyword yes'
        $null = & $oldSshd.FullName -t -f $oldCfg 2>&1
        Check "$($o.Tag) sshd -t rejects a config with an unknown keyword" ($LASTEXITCODE -ne 0)
    }
} finally {
    # Everything the script made, undone, whatever failed above.
    Stop-Service sshd -Force -ErrorAction SilentlyContinue
    if ($svc0) { Set-Service sshd -StartupType $(if ($svcType0 -eq 'Auto') { 'Automatic' } else { $svcType0 }) }
    if ($svcRun0) { Start-Service sshd -ErrorAction SilentlyContinue }
    if ($null -ne $cfg0) { [IO.File]::WriteAllBytes($config, $cfg0) }
    foreach ($pair in @(@($adminKeys, $adm0), @($userKeys, $usr0))) {
        if ($null -ne $pair[1]) { [IO.File]::WriteAllBytes($pair[0], $pair[1]) }
        elseif (Test-Path -LiteralPath $pair[0]) { Remove-Item -LiteralPath $pair[0] -Force }
    }
    if ($null -ne $shell0) { Set-ItemProperty -LiteralPath $regShellKey -Name DefaultShell -Value $shell0 }
    else { Remove-ItemProperty -LiteralPath $regShellKey -Name DefaultShell -ErrorAction SilentlyContinue }
    if (-not $rule0) { Remove-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue }
    if (-not $wslRule0) { Remove-NetFirewallRule -Name 'jb-sshd-wsl' -ErrorAction SilentlyContinue }
    if ($madeSwitch) { Remove-VMSwitch -Name WSL -Force -ErrorAction SilentlyContinue }
    Get-ScheduledTask -TaskPath '\just-bashit\' -ErrorAction SilentlyContinue |
        Unregister-ScheduledTask -Confirm:$false -ErrorAction SilentlyContinue
}

if (-not $svcRun0) {
    Check 'after removal the sshd service is stopped' (
        (Get-Service sshd -ErrorAction SilentlyContinue).Status -ne 'Running')
    Check 'after removal nothing listens on port 22' (
        -not (Get-NetTCPConnection -State Listen -LocalPort 22 -ErrorAction SilentlyContinue))
}
Check 'after removal the key is gone from the authorized-keys files' (
    -not ((Test-Path -LiteralPath $adminKeys) -and ((Get-Content -LiteralPath $adminKeys -Raw) -match [regex]::Escape($blob))) -and
    -not ((Test-Path -LiteralPath $userKeys) -and ((Get-Content -LiteralPath $userKeys -Raw) -match [regex]::Escape($blob))))
foreach ($t in 'jb-sshd-wsl-rescope', 'jb-sshd-key-refresh', 'jb-wsl-keepalive') {
    Check "after removal the $t task is gone" (
        -not (Get-ScheduledTask -TaskPath '\just-bashit\' -TaskName $t -ErrorAction SilentlyContinue))
}
Check 'after removal no just-bashit scheduled task is left' (
    -not (Get-ScheduledTask -TaskPath '\just-bashit\' -ErrorAction SilentlyContinue))
Check 'after removal the jb-sshd-wsl firewall rule is gone' (
    $wslRule0 -or -not (Get-NetFirewallRule -Name 'jb-sshd-wsl' -ErrorAction SilentlyContinue))

# ===========================================================================
# 1b. install-deps.ps1: the winget list probe on a machine whose msstore
#     source agreement was never accepted (just-buildit/just-bashit#312)
# ===========================================================================
"== install-deps.ps1: real winget probe, msstore agreement not accepted"
$wg = (Get-Command winget -ErrorAction SilentlyContinue).Source
if ($wg) {
    # The condition itself: a list over every source fails here. If a runner
    # image ever accepts msstore's agreement, this goes red rather than the
    # checks below passing without testing anything.
    & $wg list --id Git.Git --exact --disable-interactivity *> $null
    Check "this runner has not accepted msstore's agreement (list over every source fails)" ($LASTEXITCODE -ne 0)
    # Git came with the runner image, not from winget; age came from the
    # job's winget step. Both must read as installed, and neither may be
    # reinstalled or upgraded.
    $toml = Join-Path $Work 'probe.toml'
    '[dev.winget]' + "`n" + 'packages = ["Git.Git", "FiloSottile.age"]' | Set-Content -LiteralPath $toml
    $out = & $Pwsh -NoProfile -File (Join-Path $Src 'install-deps.ps1') -File $toml -Group dev -Yes 2>&1 |
        ForEach-Object { "$_" }
    $code = $LASTEXITCODE
    $out | ForEach-Object { "    | $_" }
    Check 'install-deps.ps1 -Group dev -Yes exits 0' ($code -eq 0)
    Check 'a Git installed by the runner image reads as already installed' ($out -match 'Git\.Git already installed')
    Check 'an age winget installed reads as already installed' ($out -match 'FiloSottile\.age already installed')
    Check 'nothing is installed or upgraded' (-not ($out -match 'installing '))
}

# ===========================================================================
# 2. setup-system.ps1: real winget, and the registry Path diff
# ===========================================================================
"== setup-system.ps1: real winget install, registry Path into the process and marker"
$links = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links'
$userPath0 = Get-RegPath $UserEnvKey
$winget = (Get-Command winget -ErrorAction SilentlyContinue).Source
$env0 = $env:PATH
Check 'winget is on this machine' ([bool]$winget)
if ($winget) {
    try {
        # A clean start: no uv, and winget's Links directory not on the User
        # Path, so the install has something to add.
        & $winget uninstall --id astral-sh.uv --exact --silent --disable-interactivity 2>&1 | Out-Null
        $kept = @(($userPath0.Raw -split ';') | Where-Object { $_ -and $_.TrimEnd('\') -ne $links.TrimEnd('\') })
        Write-RegPath $UserEnvKey ([pscustomobject]@{ Has = $true; Raw = ($kept -join ';'); Kind = $userPath0.Kind })

        $marker = Join-Path $Work 'reload-marker'
        $env:PATH = (($env:PATH -split ';') | Where-Object { $_ -and $_.TrimEnd('\') -ne $links.TrimEnd('\') }) -join ';'
        Check 'before: uv is not on this PATH' (-not (Get-Command uv -ErrorAction SilentlyContinue))
        # The marker is the child's to write: JB_RELOAD_MARKER in ITS env.
        $env:JB_RELOAD_MARKER = $marker
        Push-Location $Work
        $out = & $Pwsh -NoProfile -File (Join-Path $Src 'setup-system.ps1') -Steps tools -Yes 2>&1 |
            ForEach-Object { "$_" }
        $code = $LASTEXITCODE
        Pop-Location
        Remove-Item Env:\JB_RELOAD_MARKER -ErrorAction SilentlyContinue
        $env:PATH = $env0
        $out | ForEach-Object { "    | $_" }
        Check 'setup-system.ps1 -Steps tools exits 0' ($code -eq 0)
        # The step checks `Get-Command uv` on the script's own PATH after the
        # winget install and reports failed otherwise: ok IS the proof that
        # the install reached the process PATH.
        Check 'the tools step reports ok (uv found on the process PATH)' ($out -match '^\s*tools:\s+ok')
        $marked = if (Test-Path $marker) { @(Get-Content -LiteralPath $marker) } else { @() }
        Check "the reload marker names winget's Links directory" ($marked -contains "path $links")
        $userNow = ([Environment]::GetEnvironmentVariable('Path', 'User') -split ';') | ForEach-Object { $_.TrimEnd('\') }
        Check "the User Path in the registry holds winget's Links directory" ($userNow -contains $links.TrimEnd('\'))
        Check 'uv runs from the Links directory' (
            ((& (Join-Path $links 'uv.exe') --version 2>&1) -join ' ') -match '^uv \d')
    } finally {
        $env:PATH = $env0
        Remove-Item Env:\JB_RELOAD_MARKER -ErrorAction SilentlyContinue
        & $winget uninstall --id astral-sh.uv --exact --silent --disable-interactivity 2>&1 | Out-Null
        Write-RegPath $UserEnvKey $userPath0
    }
}

# Add-JbNewPathEntry itself, lifted from the script by its syntax tree (the
# script runs on load, so it cannot be dot-sourced), against the real
# registry: a directory added to the User Path after Before was taken must
# reach this process's PATH and the marker.
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $Src 'setup-system.ps1'), [ref]$null, [ref]$null)
$want = 'Get-JbRegistryPathEntry', 'Add-JbNewPathEntry'
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in $want }, $true)) {
    . ([scriptblock]::Create($f.Extent.Text))
}
$scratch = Join-Path $Work 'newpath'
New-Item -ItemType Directory -Path $scratch -Force | Out-Null
$userBefore = Get-RegPath $UserEnvKey
$env0 = $env:PATH
try {
    $before = @(Get-JbRegistryPathEntry)
    Write-RegPath $UserEnvKey ([pscustomobject]@{
            Has = $true; Kind = $userBefore.Kind
            Raw = (($userBefore.Raw.TrimEnd(';'), $scratch) | Where-Object { $_ }) -join ';'
        })
    $marker2 = Join-Path $Work 'marker2'
    $env:JB_RELOAD_MARKER = $marker2
    Check 'before: the new directory is not on this process PATH' (($env:PATH -split ';') -notcontains $scratch)
    Add-JbNewPathEntry -Before $before
    Check 'a directory added to the registry Path reaches this process PATH' (($env:PATH -split ';') -contains $scratch)
    Check 'and the reload marker' ((Test-Path $marker2) -and (@(Get-Content $marker2) -contains "path $scratch"))
} finally {
    $env:PATH = $env0
    Remove-Item Env:\JB_RELOAD_MARKER -ErrorAction SilentlyContinue
    Write-RegPath $UserEnvKey $userBefore
}

# ===========================================================================
# 3. update-path.ps1: the real User Path and the real broadcast
# ===========================================================================
"== update-path.ps1: real HKCU Path and WM_SETTINGCHANGE"
# Message lives in System.Windows.Forms.Primitives and Thread, Interlocked and
# ManualResetEvent behind the System.Threading / System.Runtime facades, so
# the compiler needs each facade named (CS1069 and CS0246 on the first two CI
# runs). This exact set compiled on pwsh 7 locally.
Add-Type -AssemblyName System.Windows.Forms
$refs = 'System.Windows.Forms', 'System.Windows.Forms.Primitives', 'System.Drawing',
'System.Threading.Thread', 'System.Threading', 'System.Runtime', 'System.Runtime.InteropServices'
Add-Type -ReferencedAssemblies $refs -TypeDefinition @'
using System;
using System.Threading;
using System.Windows.Forms;
using System.Runtime.InteropServices;
public class JbEnvListener : NativeWindow {
    public static int Count;
    Thread t;
    ManualResetEvent ready = new ManualResetEvent(false);
    public void Start() {
        t = new Thread(() => { CreateHandle(new CreateParams()); ready.Set(); Application.Run(); });
        t.SetApartmentState(ApartmentState.STA);
        t.IsBackground = true;
        t.Start();
        ready.WaitOne();
    }
    protected override void WndProc(ref Message m) {
        if (m.Msg == 0x1A && Marshal.PtrToStringAuto(m.LParam) == "Environment") Interlocked.Increment(ref Count);
        base.WndProc(ref m);
    }
    public void Stop() { Application.Exit(); }
}
'@
$dir = Join-Path $Work 'upd-bin'
$userBefore = Get-RegPath $UserEnvKey
$listener = [JbEnvListener]::new()
try {
    $listener.Start()
    [JbEnvListener]::Count = 0
    $r1 = & $Pwsh -NoProfile -File (Join-Path $Src 'update-path.ps1') -Dir $dir 2>&1 | ForEach-Object { "$_" }
    $c1 = $LASTEXITCODE
    $r1 | ForEach-Object { "    | $_" }
    Check 'update-path.ps1 exits 0' ($c1 -eq 0)
    $entries = ([Environment]::GetEnvironmentVariable('Path', 'User') -split ';') | ForEach-Object { $_.TrimEnd('\') }
    Check 'the directory is on the User Path in the registry, once' (@($entries | Where-Object { $_ -eq $dir }).Count -eq 1)
    Start-Sleep -Milliseconds 500
    Check "a window received exactly one WM_SETTINGCHANGE 'Environment' broadcast ($([JbEnvListener]::Count))" (
        [JbEnvListener]::Count -eq 1)

    $r2 = & $Pwsh -NoProfile -File (Join-Path $Src 'update-path.ps1') -Dir $dir 2>&1 | ForEach-Object { "$_" }
    Start-Sleep -Milliseconds 500
    $entries2 = ([Environment]::GetEnvironmentVariable('Path', 'User') -split ';') | ForEach-Object { $_.TrimEnd('\') }
    Check 'a second run changes nothing and broadcasts nothing' (
        (@($entries2 | Where-Object { $_ -eq $dir }).Count -eq 1) -and ([JbEnvListener]::Count -eq 1) -and ($r2 -match 'already has'))
} finally {
    $listener.Stop()
    Write-RegPath $UserEnvKey $userBefore
}

Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue
"$pass passed, $fail failed"
exit $fail
