#Requires -Version 7.3
# Behaviour tests for setup-system.ps1.
#
# Every case runs the script in a CHILD pwsh whose home, git config and
# GitHub probe are redirected into a temp sandbox, so no real key, git
# setting or profile is read or written:
#
#   USERPROFILE / HOME   -> sandbox      ($HOME, so ~/.ssh lands there)
#   GIT_CONFIG_GLOBAL    -> sandbox file (git's --global)
#   GIT_CONFIG_NOSYSTEM  -> 1
#   JB_SSH_GITHUB_CHECK  -> 0            (no network)
#
# The sshd step is NEVER run for real: it installs a Windows service. It is
# covered by -DryRun only, and the one real-run case that touches it is
# skipped on an elevated shell (a CI runner is one), where "not elevated"
# would not hold and the step would actually run.
#
#   pwsh -NoProfile -File test/setup-system.Tests.ps1
#
# Exit status is the number of failed checks.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

$Src = Join-Path (Split-Path -Parent $PSScriptRoot) 'src/just_bashit'
$Script = Join-Path $Src 'setup-system.ps1'
$pass = 0; $fail = 0
function Check($name, $cond) {
    if ($cond) { $script:pass++; "  ok    $name" } else { $script:fail++; "  FAIL  $name" }
}

. (Join-Path $Src 'pkg.ps1')

$root = Join-Path ([IO.Path]::GetTempPath()) "setup-system-test-$PID"
if (Test-Path $root) { Remove-Item -Recurse -Force $root }
New-Item -ItemType Directory -Path $root -Force | Out-Null
$PwshExe = (Get-Process -Id $PID).Path
$gitExe = (Get-Command git -CommandType Application | Select-Object -First 1).Source

function Initialize-Sandbox {
    $d = Join-Path $root ([guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $d -Force | Out-Null
    $d
}

function Invoke-Setup {
    # Run setup-system.ps1 in a child inside a sandbox. Returns the exit
    # code, all output, and the sandbox so a test can look at what was left.
    param([string[]]$Arguments, [hashtable]$Environment = @{}, [string]$Sandbox)
    if (-not $Sandbox) { $Sandbox = Initialize-Sandbox }
    $vars = @{
        USERPROFILE = $Sandbox; HOME = $Sandbox
        GIT_CONFIG_GLOBAL = (Join-Path $Sandbox 'gitconfig'); GIT_CONFIG_NOSYSTEM = '1'
        JB_SSH_GITHUB_CHECK = '0'
        # The harness exports GIT_EDITOR=true; a test must not depend on the
        # caller's environment either way.
        GIT_EDITOR = $null; VISUAL = $null; EDITOR = $null
        GIT_AUTHOR_NAME = $null; GIT_AUTHOR_EMAIL = $null
    }
    foreach ($k in $Environment.Keys) { $vars[$k] = $Environment[$k] }
    $saved = @{}
    foreach ($k in $vars.Keys) {
        $saved[$k] = [Environment]::GetEnvironmentVariable($k)
        [Environment]::SetEnvironmentVariable($k, $vars[$k])
    }
    try {
        $out = & $PwshExe -NoProfile -File $Script @Arguments 2>&1 | Out-String
        [pscustomobject]@{ Code = $LASTEXITCODE; Out = $out; Sandbox = $Sandbox }
    } finally {
        foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) }
    }
}

function Get-SandboxGit {
    param([string]$Sandbox, [string]$Key)
    $f = Join-Path $Sandbox 'gitconfig'
    if (-not (Test-Path $f)) { return $null }
    $v = & $gitExe config --file $f --get $Key 2>$null
    if ($LASTEXITCODE -eq 0) { "$v".Trim() }
}

# --- the two lists held equal to setup-system.sh -----------------------------
"declarations"
$sh = Get-Content -Raw (Join-Path $Src 'setup-system.sh')
$ps = Get-Content -Raw $Script
$shVer = [regex]::Match($sh, '_PS_VER="([^"]+)"').Groups[1].Value
$psVer = [regex]::Match($ps, "\`$PwshVersion = '([^']+)'").Groups[1].Value
Check "PwshVersion ($psVer) equals setup-system.sh _PS_VER ($shVer)" ($shVer -and $shVer -eq $psVer)
# The winget baseline has ONE declaration now: this script's. The bash script
# no longer carries a [baseline.winget] table (it had a Windows half, removed
# with MSYS2), so a second copy cannot drift.
$psIds = [regex]::Match($ps, '(?s)\[baseline\.winget\]\s*packages = \[(.*?)\]').Groups[1].Value
Check 'the winget baseline is declared here' (
    ([regex]::Matches($psIds, '"([^"]+)"')).Count -ge 1)
Check 'setup-system.sh declares no [baseline.winget] of its own' ($sh -notmatch '\[baseline\.winget\]')
Check 'the winget baseline installs GNU make (ezwinports.make)' ($psIds -match '"ezwinports\.make"')

# --- argument validation -----------------------------------------------------
"arguments"
$r = Invoke-Setup -Arguments '-Steps', 'shell'
Check 'step "shell" is refused with a reason, exit 2' (
    $r.Code -eq 2 -and $r.Out -match "'shell' does not exist on native Windows" -and $r.Out -match 'no bash')
$r = Invoke-Setup -Arguments '-Steps', 'certs'
Check 'step "certs" is refused, exit 2' ($r.Code -eq 2 -and $r.Out -match "'certs' does not exist")
$r = Invoke-Setup -Arguments '-Steps', 'bogus'
Check 'unknown step: exit 2, lists the steps' ($r.Code -eq 2 -and $r.Out -match 'unknown step .bogus.')
$r = Invoke-Setup -Arguments '-Steps', 'git,bogus'
Check 'one bad step among good ones: nothing runs, exit 2' ($r.Code -eq 2 -and $r.Out -notmatch '==> git')
$r = Invoke-Setup -Arguments '-Skip', 'shell', '-DryRun'
Check '-Skip validates too' ($r.Code -eq 2)

# --- dry run -----------------------------------------------------------------
"dry run"
$r = Invoke-Setup -Arguments '-DryRun', '-GitHubUser', 'someone'
Check 'dry run: exit 0' ($r.Code -eq 0)
foreach ($s in 'deps', 'folders', 'ssh', 'sshd', 'git', 'tools', 'pwsh', 'claude') {
    Check "dry run: runs the $s step" ($r.Out -match "==> $s ")
}
Check 'dry run: no shell step on native Windows' ($r.Out -notmatch '==> shell')
Check 'dry run: sshd plan names the pinned PowerShell and the agent' (
    $r.Out -match "windows-sshd\.ps1 -GitHubUser 'someone' -PwshVersion '$psVer' -SshAgent")
Check 'dry run: wrote no git config' (-not (Test-Path (Join-Path $r.Sandbox 'gitconfig')))
Check 'dry run: created no .ssh' (-not (Test-Path (Join-Path $r.Sandbox '.ssh')))

# Selection: only what is named runs.
$r = Invoke-Setup -Arguments '-DryRun', '-Steps', 'git'
Check '-Steps git runs git and nothing else' (
    $r.Out -match '==> git ' -and $r.Out -notmatch '==> (deps|ssh|sshd|tools|claude) ')
$r = Invoke-Setup -Arguments '-DryRun', '-Skip', 'deps,folders,sshd'
Check '-Skip leaves those steps out' (
    $r.Out -notmatch '==> (deps|folders|sshd) ' -and $r.Out -match '==> git ')

# --- git ---------------------------------------------------------------------
"git"
$sb = Initialize-Sandbox
& $gitExe config --file (Join-Path $sb 'gitconfig') init.defaultBranch trunk
$r = Invoke-Setup -Sandbox $sb -Arguments '-Steps', 'git', '-Yes' -Environment @{
    GIT_AUTHOR_NAME = 'Test User'; GIT_AUTHOR_EMAIL = 'test@example.com'; GIT_EDITOR = 'true'
}
Check 'git: exit 0' ($r.Code -eq 0)
Check 'git: a default is set' ((Get-SandboxGit $sb 'push.autoSetupRemote') -eq 'true')
Check 'git: an existing choice is left alone' ((Get-SandboxGit $sb 'init.defaultBranch') -eq 'trunk')
Check 'git: identity comes from GIT_AUTHOR_*' (
    (Get-SandboxGit $sb 'user.name') -eq 'Test User' -and (Get-SandboxGit $sb 'user.email') -eq 'test@example.com')
# The harness exports GIT_EDITOR=true to keep git from opening an editor.
# That is a per-process override, and persisting it would make every later
# `git commit` in the user's own shells silently skip the message editor.
Check 'git: GIT_EDITOR is NOT persisted as core.editor' (-not (Get-SandboxGit $sb 'core.editor'))
Check 'git: core.sshCommand is Windows ssh.exe, forward slashes' (
    (Get-SandboxGit $sb 'core.sshCommand') -match '^[A-Za-z]:/.*/OpenSSH/ssh\.exe$')
$r = Invoke-Setup -Sandbox $sb -Arguments '-Steps', 'git', '-Yes' -Environment @{ VISUAL = 'notepad' }
Check 'git: VISUAL is used for core.editor' ((Get-SandboxGit $sb 'core.editor') -eq 'notepad')
$r = Invoke-Setup -Sandbox $sb -Arguments '-Steps', 'git', '-Yes'
Check 're-run: sets nothing' ($r.Out -match '\(0 default\(s\) set, 0 identity value\(s\) set;')

$sb = Initialize-Sandbox
$r = Invoke-Setup -Sandbox $sb -Arguments '-Steps', 'git', '-Yes'
Check 'git: no identity and -Yes: warns with the command, never guesses' (
    $r.Out -match 'user\.email is not set - run: git config --global user\.email' -and
    -not (Get-SandboxGit $sb 'user.email'))

# --- ssh ---------------------------------------------------------------------
"ssh"
$sb = Initialize-Sandbox
$r = Invoke-Setup -Sandbox $sb -Arguments '-Steps', 'ssh', '-Yes', '-KeyName', 'testbox'
$key = Join-Path $sb '.ssh/testbox'
Check 'ssh: exit 0' ($r.Code -eq 0)
Check 'ssh: key pair created under the sandbox home' ((Test-Path $key) -and (Test-Path "$key.pub"))
$keygen = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh-keygen.exe'
if (Test-Path $keygen) {
    & $keygen -y -P '' -f $key *> $null
    Check 'ssh: -Yes key has an EMPTY passphrase (not two literal quotes)' ($LASTEXITCODE -eq 0)
}
Check 'ssh: names the gh command to register it' ($r.Out -match "gh ssh-key add .*testbox\.pub --title 'testbox'")
$before = (Get-FileHash $key).Hash
$r = Invoke-Setup -Sandbox $sb -Arguments '-Steps', 'ssh', '-Yes', '-KeyName', 'testbox'
Check 're-run: an existing key is kept, not regenerated' (
    $r.Out -match 'existing key\(s\) found' -and (Get-FileHash $key).Hash -eq $before)
$sb2 = Initialize-Sandbox
$r = Invoke-Setup -Sandbox $sb2 -Arguments '-Steps', 'ssh', '-DryRun', '-KeyName', 'testbox'
Check 'ssh: dry run creates no key' (-not (Test-Path (Join-Path $sb2 '.ssh')))

# --- sshd --------------------------------------------------------------------
"sshd"
$r = Invoke-Setup -Arguments '-Steps', 'sshd', '-DryRun'  # no GitHub user known
Check 'sshd: no GitHub user is a skip, not a failure' ($r.Code -eq 0)
$r = Invoke-Setup -Arguments '-Steps', 'sshd', '-DryRun', '-GitHubUser', "x'; calc; '"
Check 'sshd: a GitHub user with shell metacharacters is refused' (
    $r.Code -eq 1 -and $r.Out -match 'not a GitHub user name')
$r = Invoke-Setup -Arguments '-Steps', 'sshd', '-DryRun', '-GitHubUser', 'someone', '-SshdAllow', "1.2.3.4', 'x"
Check 'sshd: an address with quotes is refused' ($r.Code -eq 1 -and $r.Out -match 'not an address')
$r = Invoke-Setup -Arguments '-Steps', 'sshd', '-DryRun', '-GitHubUser', 'someone',
    '-SshdAllow', '100.64.0.0/10,fd7a:115c:a1e0::/48'
Check 'sshd: addresses are joined into -RemoteAddress' (
    $r.Out -match "-RemoteAddress '100\.64\.0\.0/10,fd7a:115c:a1e0::/48'")
if (-not (Test-JbElevated)) {
    $r = Invoke-Setup -Arguments '-Steps', 'sshd', '-Yes', '-GitHubUser', 'someone'
    Check 'sshd: -Yes and not elevated: skipped, never prompts, exit 0' (
        $r.Code -eq 0 -and $r.Out -match 'skipped \(not elevated')
} else {
    "  skip  sshd -Yes case: this shell is elevated, where the step would really run"
}

# core.sshCommand goes to a shell inside git: a path with a space is quoted.
$sb = Initialize-Sandbox
$sshDir = Join-Path $sb 'with space'
New-Item -ItemType Directory -Path $sshDir -Force | Out-Null
Set-Content -LiteralPath (Join-Path $sshDir 'ssh.exe') -Value ''
$r = Invoke-Setup -Arguments '-Steps', 'git' -Sandbox $sb -Environment @{ JB_WIN_OPENSSH = $sshDir }
$v = Get-SandboxGit $sb 'core.sshCommand'
Check 'git: a core.sshCommand path with a space is quoted for git''s shell' (
    $v -match "^'.*/with space/ssh\.exe'$")

# tools: the uv install is probed, and winget's Links dir reaches the caller.
# A stub winget stands in; PATH is cut to the system directories so no real
# uv is found, and the sandbox LOCALAPPDATA is where the "install" lands.
$sb = Initialize-Sandbox
$stub = Join-Path $sb 'winget-ok.cmd'
$lad = Join-Path $sb 'lad'
Set-Content -LiteralPath $stub -Encoding ascii -Value @(
    '@echo off'
    'if not exist "%LOCALAPPDATA%\Microsoft\WinGet\Links" mkdir "%LOCALAPPDATA%\Microsoft\WinGet\Links"'
    'echo @echo uv 0.0.0> "%LOCALAPPDATA%\Microsoft\WinGet\Links\uv.cmd"'
    'exit /b 0')
$narrow = "$env:SystemRoot\System32;$env:SystemRoot"
$marker = Join-Path $sb 'marker'
Push-Location $sb
try {
    $r = Invoke-Setup -Arguments '-Steps', 'tools' -Sandbox $sb -Environment @{
        JB_WINGET = $stub; LOCALAPPDATA = $lad; PATH = $narrow; JB_RELOAD_MARKER = $marker }
} finally { Pop-Location }
Check 'tools: a winget that installs uv is ok' ($r.Code -eq 0 -and $r.Out -match 'tools:\s+ok')
Check 'tools: the Links dir is handed to the calling session through the reload marker' (
    (Test-Path $marker) -and ((Get-Content $marker) -contains "path $lad\Microsoft\WinGet\Links"))

$sb = Initialize-Sandbox
$stub = Join-Path $sb 'winget-nothing.cmd'
Set-Content -LiteralPath $stub -Encoding ascii -Value @('@echo off', 'exit /b 0')
Push-Location $sb
try {
    $r = Invoke-Setup -Arguments '-Steps', 'tools' -Sandbox $sb -Environment @{
        JB_WINGET = $stub; LOCALAPPDATA = (Join-Path $sb 'lad'); PATH = $narrow }
} finally { Pop-Location }
Check 'tools: a winget that exits 0 but installed no uv is a failure, exit 1' (
    $r.Code -eq 1 -and $r.Out -match 'tools:\s+failed \(uv not installed\)')
# --- agent and claude: the real functions, with stubbed programs --------------
# Ports of the bash `agent:` and `claude:` tests. The REAL Add-JbAgentKey and
# Invoke-ClaudeStep are lifted by AST out of setup-system.ps1 into a child
# pwsh whose home is a sandbox; only the programs they call (ssh-add,
# ssh-keygen, winget, the downloaded installer) and the output helpers are
# stubs, steered by T_* environment variables.
"agent and claude"
$ast = [Management.Automation.Language.Parser]::ParseFile($Script, [ref]$null, [ref]$null)
$lifted = @{}
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
    $lifted[$f.Name] = $f.Extent.Text
}
$stubHead = @'
$ErrorActionPreference = 'Stop'
$DryRun = $env:T_DRYRUN -eq '1'; $Yes = $env:T_YES -eq '1'; $KeyName = 'box'
$script:Results = New-Object System.Collections.Generic.List[string]
function Write-Head { param([string]$Text) }
function Write-Info { param([string]$Text) "info: $Text" }
function Write-Warn { param([string]$Text) "warn: $Text" }
function Add-Result { param([string]$Line) "RESULT: $Line" }
function Log { param([string]$Line) Add-Content -LiteralPath $env:T_LOG -Value $Line }
'@
$agentStubs = @'
$addStub = {
    Log "ssh-add $($args -join ' ')"
    if ($args[0] -eq '-l') {
        if ($env:T_LIST_OUT) { $env:T_LIST_OUT }
        $global:LASTEXITCODE = [int]$env:T_LIST_EXIT
    } else { $global:LASTEXITCODE = [int]$env:T_ADD_EXIT }
}
$keygenStub = {
    Log "ssh-keygen $($args -join ' ')"
    if ($args[0] -eq '-lf') { '256 SHA256:boxfp box (ED25519)'; $global:LASTEXITCODE = 0 }
    else { $global:LASTEXITCODE = [int]$env:T_PASS_EXIT }
}
function Get-JbWindowsOpenSsh { param([string]$Name) if ($env:T_NO_SSH -ne '1') { if ($Name -eq 'ssh-add.exe') { $addStub } else { $keygenStub } } }
if ($env:T_NO_KEY -ne '1') {
    New-Item -ItemType Directory -Force (Join-Path $HOME '.ssh') | Out-Null
    Set-Content -LiteralPath (Join-Path $HOME '.ssh/box') -Value 'PRIVATE'
    Set-Content -LiteralPath (Join-Path $HOME '.ssh/box.pub') -Value 'ssh-ed25519 AAAA box'
}
'@
$claudeStubs = @'
function Get-Command { param($Name) if ($Name -eq 'claude') { return $null }; Microsoft.PowerShell.Core\Get-Command @PSBoundParameters }
$wingetStub = { Log "winget $($args -join ' ')" }
function Get-JbWinget { if ($env:T_WINGET -eq '1') { $wingetStub } }
function Get-JbWingetFlag { @('--silent') }
function Test-JbWingetInstalled { param($Winget, $Id) $env:T_WINGET_OK -eq '1' }
function Add-JbWingetLinkDir { Log 'linkdir' }
function Get-PwshExe { $env:T_PWSH }
function Invoke-WebRequest { param($Uri, $OutFile) Set-Content -LiteralPath $OutFile -Value $env:T_INSTALLER }
'@
# python3: the REAL Install-JbPython3, with the programs it asks stubbed.
# A Python "install" is a file at $env:T_EXE (dummy bytes: nothing runs it);
# `python3` runs exactly when python3.exe sits beside it AND its directory
# is first on PATH, which is how Windows would resolve it ahead of the
# Store alias. T_HAVE_PY3=1: python3 already runs. T_HAVE_EXE=1: a Python is
# installed. T_WINGET=1: winget exists; T_WINGET_MAKES=1: it installs one.
$pythonStubs = @'
$PythonWingetId = 'Python.Python.3.14'
$wingetStub = {
    Log "winget $($args -join ' ')"
    if ($env:T_WINGET_MAKES -eq '1') {
        New-Item -ItemType Directory -Force (Split-Path -Parent $env:T_EXE) | Out-Null
        Set-Content -LiteralPath $env:T_EXE -Value 'MZ'
    }
}
if ($env:T_HAVE_EXE -eq '1') {
    New-Item -ItemType Directory -Force (Split-Path -Parent $env:T_EXE) | Out-Null
    Set-Content -LiteralPath $env:T_EXE -Value 'MZ'
}
function Get-JbWinget { if ($env:T_WINGET -eq '1') { $wingetStub } }
function Get-JbWingetFlag { @('--silent') }
function Get-JbRegistryPathEntry { @() }
function Add-JbNewPathEntry { param([string[]]$Before) Log 'newpath' }
function Get-JbPythonExe { if (Test-Path -LiteralPath $env:T_EXE) { $env:T_EXE } }
function Invoke-Child { param([string]$Script, [string[]]$Arguments) Log "child $(Split-Path -Leaf $Script) $($Arguments -join ' ')"; [pscustomobject]@{ Code = 0; Result = $null } }
function Test-JbPython3 {
    if ($env:T_HAVE_PY3 -eq '1') { return 'python3 -> 3.14.11' }
    $dir = Split-Path -Parent $env:T_EXE
    $first = @($env:PATH -split ';')[0]
    if ((Test-Path -LiteralPath (Join-Path $dir 'python3.exe')) -and $first -eq $dir) { return 'python3 -> 3.14.11' }
    $null
}
'@
# Links: the REAL Add-JbWingetSymlinkDir over a sandbox LOCALAPPDATA whose
# Links directory the test fills with a real symbolic and a real hard link.
$linkStubs = @'
function Invoke-Child { param([string]$Script, [string[]]$Arguments) Log "child $(Split-Path -Leaf $Script) $($Arguments -join ' ')"; [pscustomobject]@{ Code = 0; Result = $null } }
'@
# Every function a stub block defines must also be defined in setup-system.ps1
# (read from the AST), or a rename of the product helper would leave the lifted
# function calling the stub and still passing. The names that are cmdlets
# overridden on purpose (Get-Command, Invoke-WebRequest) and the test's own
# Log are not product helpers.
$stubOnly = 'Get-Command', 'Invoke-WebRequest', 'Log'
function Get-StubDrift {
    param([string]$StubText, [string[]]$Defined)
    $stubAst = [Management.Automation.Language.Parser]::ParseInput($StubText, [ref]$null, [ref]$null)
    $names = $stubAst.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true) |
        ForEach-Object { $_.Name }
    @($names | Where-Object { $_ -notin $stubOnly -and $_ -notin $Defined })
}
# Defined = setup-system.ps1's own functions plus those of the scripts it
# dot-sources (Get-JbWinget and friends live in pkg.ps1), found from the AST.
function Get-DefinedFunction {
    param([string]$Text, [hashtable]$Override = @{})
    $a = [Management.Automation.Language.Parser]::ParseInput($Text, [ref]$null, [ref]$null)
    $defs = @($a.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { $_.Name })
    $dots = $a.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] -and
            $n.InvocationOperator -eq [Management.Automation.Language.TokenKind]::Dot }, $true)
    foreach ($d in $dots) {
        if ($d.Extent.Text -match "'([\w.-]+\.ps1)'") {
            $f = $Matches[1]
            $t = if ($Override.ContainsKey($f)) { $Override[$f] } else { [IO.File]::ReadAllText((Join-Path $Src $f)) }
            $defs += Get-DefinedFunction $t
        }
    }
    $defs
}
$stubText = $stubHead + "`n" + $agentStubs + "`n" + $claudeStubs + "`n" + $pythonStubs + "`n" + $linkStubs
$main = [IO.File]::ReadAllText($Script)
$drift = @(Get-StubDrift $stubText @(Get-DefinedFunction $main))
Check "every stubbed helper is defined in setup-system.ps1 or a script it dot-sources (missing: $($drift -join ', '))" ($drift.Count -eq 0)
$renamedPkg = ([IO.File]::ReadAllText((Join-Path $Src 'pkg.ps1'))) -replace 'function Get-JbWinget \{', 'function Get-JbWingetRenamed {'
Check 'the drift check goes red when a product helper is renamed (a copy of pkg.ps1 renames Get-JbWinget)' (
    (Get-StubDrift $stubText @(Get-DefinedFunction $main @{ 'pkg.ps1' = $renamedPkg })) -contains 'Get-JbWinget')
function Invoke-Lifted {
    param([string[]]$Function, [string]$Stubs, [string]$Body, [hashtable]$Environment = @{}, [string]$LibFrom)
    $sb = Initialize-Sandbox
    $log = Join-Path $sb 'log'
    $text = $stubHead + "`n" + $Stubs + "`n" + (($Function | ForEach-Object { $lifted[$_] }) -join "`n") + "`n" + $Body
    $h = Join-Path $sb 'harness.ps1'
    Set-Content -LiteralPath $h -Value $text
    if ($LibFrom) { Copy-Item -LiteralPath $LibFrom -Destination (Join-Path $sb 'windows-sshd.ps1') }
    $vars = @{ USERPROFILE = $sb; HOME = $sb; T_LOG = $log; T_PWSH = $PwshExe }
    foreach ($k in $Environment.Keys) { $vars[$k] = $Environment[$k] }
    $saved = @{}
    foreach ($k in $vars.Keys) { $saved[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $vars[$k]) }
    try {
        $out = & $PwshExe -NoProfile -File $h 2>&1 | Out-String
        [pscustomobject]@{ Out = $out; Log = $(if (Test-Path $log) { Get-Content -Raw $log } else { '' }); Code = $LASTEXITCODE }
    } finally { foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) } }
}
function Invoke-Agent { param([hashtable]$Environment = @{})
    $e = @{ T_LIST_EXIT = '1'; T_ADD_EXIT = '0'; T_PASS_EXIT = '0' }
    foreach ($k in $Environment.Keys) { $e[$k] = $Environment[$k] }
    Invoke-Lifted -Function Add-JbAgentKey, Get-JbKeyName -Stubs $agentStubs -Body 'Add-JbAgentKey' -Environment $e
}

$r = Invoke-Agent @{ T_LIST_EXIT = '1' }
Check 'agent: a key the agent does not hold is added with ssh-add' (
    $r.Log -match 'ssh-add [^\r\n]*[\\/]\.ssh[\\/]box' -and $r.Out -match 'RESULT: agent:   ok \(box added')
$r = Invoke-Agent @{ T_LIST_EXIT = '0'; T_LIST_OUT = '256 SHA256:boxfp box (ED25519)' }
Check 'agent: a key already listed is not added again' (
    $r.Out -match 'already in the Windows agent' -and $r.Log -notmatch 'ssh-add [^\r\n]*box' -and $r.Log -match 'ssh-add -l')
$r = Invoke-Agent @{ T_LIST_EXIT = '2' }
Check 'agent: no running agent is reported, nothing added, no crash' (
    $r.Out -match 'skipped \(ssh-agent service not running\)' -and $r.Log -notmatch 'ssh-add [^\r\n]*box' -and $r.Code -eq 0)
$r = Invoke-Agent @{ T_PASS_EXIT = '1'; T_YES = '1' }
Check 'agent: a passphrase key under -Yes is reported and skipped, never added' (
    $r.Out -match 'skipped \(passphrase key' -and $r.Log -notmatch 'ssh-add [^\r\n]*box')
$r = Invoke-Agent @{ T_ADD_EXIT = '1' }
Check 'agent: a failing ssh-add is reported as failed' ($r.Out -match "RESULT: agent:   failed \(ssh-add")
$r = Invoke-Agent @{ T_NO_KEY = '1' }
Check 'agent: no box key is a skip' ($r.Out -match 'skipped \(no key' -and $r.Log -eq '')
$r = Invoke-Agent @{ T_NO_SSH = '1' }
Check "agent: no Windows OpenSSH client is a skip" ($r.Out -match 'skipped \(no Windows OpenSSH client\)')
$r = Invoke-Agent @{ T_DRYRUN = '1' }
Check 'agent: a dry run asks the agent nothing and adds nothing' ($r.Out -match 'agent:   ok \(dry run\)' -and $r.Log -eq '')

# claude: a real child pwsh runs the stub installer. The machine arch comes
# from a COPY of windows-sshd.ps1 whose registry key is pointed at a throwaway
# HKCU key holding ARM64, so the process (AMD64 here) and the machine differ.
$archKey = "HKCU:\Software\jb-test-arch-$PID"
New-Item -Path $archKey -Force | Out-Null
New-ItemProperty -Path $archKey -Name PROCESSOR_ARCHITECTURE -Value ARM64 | Out-Null
$libCopy = Join-Path $root 'windows-sshd.arch.ps1'
$libText = (Get-Content -Raw (Join-Path $Src 'windows-sshd.ps1')) -replace "(?m)^\`$MachineArchKey = .*$", "`$MachineArchKey = '$archKey'"
Set-Content -LiteralPath $libCopy -Value $libText
function Invoke-Claude { param([hashtable]$Environment = @{})
    Invoke-Lifted -Function Invoke-ClaudeStep -Stubs $claudeStubs -Body 'Invoke-ClaudeStep' -LibFrom $libCopy -Environment $Environment
}
try {
    $r = Invoke-Claude @{ T_WINGET = '1'; T_WINGET_OK = '1' }
    Check 'claude: winget installs it and its Links dir is put on the PATH' (
        $r.Log -match 'winget install --id Anthropic\.ClaudeCode' -and $r.Log -match 'linkdir' -and $r.Out -match 'claude:  ok \(installed\)')
    $r = Invoke-Claude @{ T_WINGET = '1'; T_WINGET_OK = '1'; T_DRYRUN = '1' }
    Check 'claude: a dry run with winget names the winget install, runs nothing' (
        $r.Out -match 'would run: .*install --id Anthropic\.ClaudeCode' -and $r.Log -eq '')
    $r = Invoke-Claude @{ T_DRYRUN = '1' }
    Check 'claude: a dry run with no winget names install.ps1 and the machine arch' (
        $r.Out -match 'would run: irm https://claude\.ai/install\.ps1' -and $r.Out -match 'machine arch' -and $r.Log -eq '')
    $r = Invoke-Claude @{ T_INSTALLER = 'Write-Output "install.ps1 saw $env:PROCESSOR_ARCHITECTURE"' }
    Check "claude: with no winget, install.ps1 sees the MACHINE arch (ARM64), not the process's ($env:PROCESSOR_ARCHITECTURE)" (
        $r.Out -match 'install\.ps1 saw ARM64' -and $r.Out -match 'claude:  ok \(installed\)')
    $r = Invoke-Claude @{ T_INSTALLER = 'exit 3' }
    Check 'claude: a failed install.ps1 is reported as failed' ($r.Out -match 'install\.ps1 exited 3' -and $r.Out -match 'claude:  failed')
} finally { Remove-Item -Path $archKey -Recurse -Force -ErrorAction SilentlyContinue }

# Invoke-JbBounded: the GitHub probe must never stall setup (VS Code's
# terminal hung it). Lifted from the script by AST, run for real.
$mainAst = [Management.Automation.Language.Parser]::ParseInput($main, [ref]$null, [ref]$null)
$bfn = $mainAst.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-JbBounded' }, $true)
. ([scriptblock]::Create($bfn.Extent.Text))
$sw = [Diagnostics.Stopwatch]::StartNew()
$r = Invoke-JbBounded -Exe $PwshExe -Arguments '-NoProfile', '-Command', 'Start-Sleep 60' -TimeoutSec 2
Check 'bounded: a program that never finishes is stopped and named TimedOut' ($r.TimedOut -and $sw.ElapsedMilliseconds -lt 20000)
$r = Invoke-JbBounded -Exe $PwshExe -Arguments '-NoProfile', '-Command', '[Console]::Out.Write("out"); [Console]::Error.Write("err")' -TimeoutSec 30
Check 'bounded: stdout and stderr both come back, exit code kept' (-not $r.TimedOut -and $r.Code -eq 0 -and $r.Text -eq 'outerr')
$sw.Restart()
$r = Invoke-JbBounded -Exe $PwshExe -Arguments '-NoProfile', '-Command', '[Console]::In.ReadToEnd().Length' -TimeoutSec 30
Check 'bounded: stdin is closed, so a program that reads it sees EOF and finishes' (-not $r.TimedOut -and $r.Text.Trim() -eq '0' -and $sw.ElapsedMilliseconds -lt 20000)

# The DISM cmdlets fail under pwsh 7 with "Class not registered" on some
# machines; windows-sshd.ps1 then asks Windows PowerShell 5.1. Lifted by AST.
$sshdAst = [Management.Automation.Language.Parser]::ParseInput([IO.File]::ReadAllText((Join-Path $Src 'windows-sshd.ps1')), [ref]$null, [ref]$null)
foreach ($nm in 'Get-SshdCapability', 'Install-SshdCapability') {
    . ([scriptblock]::Create($sshdAst.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $nm }, $true).Extent.Text))
}
$InformationPreference = 'SilentlyContinue'
function Get-WindowsCapability { throw 'Class not registered' }
$script:ps51Calls = @()
function Invoke-JbWinPs51 {
    param([string]$Command)
    $script:ps51Calls += $Command
    if ($Command -match '^Get-') { '{"Name":"OpenSSH.Server~~~~0.0.1.0","State":"Installed"}' }
}
$cap = Get-SshdCapability
Check 'sshd capability: "Class not registered" falls back to Windows PowerShell 5.1 and still answers' ($cap.State -eq 'Installed' -and $script:ps51Calls.Count -eq 1)
function Get-SshdCapability { [pscustomobject]@{ Name = 'OpenSSH.Server~~~~0.0.1.0'; State = 'NotPresent' } }
function Get-ServicingRebootPending { @() }
function Add-WindowsCapability { throw 'Class not registered' }
$script:ps51Calls = @()
Install-SshdCapability
Check 'sshd capability: an install that fails with "Class not registered" is retried in 5.1' (
    $script:ps51Calls.Count -eq 1 -and $script:ps51Calls[0] -match "^Add-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0'")
function Add-WindowsCapability { throw 'servicing failed 0x800f0950' }
$script:ps51Calls = @()
$threw = $false
try { Install-SshdCapability } catch { $threw = $true }
Check 'sshd capability: a real servicing error is not retried, it surfaces' ($threw -and $script:ps51Calls.Count -eq 0)
$InformationPreference = 'Continue'
# Sync-SshdDefaultShell: idempotent, and a refused write is a warning, not a
# throw (the step's firewall rule and service come after it). Lifted by AST,
# run against a key under HKCU so it needs no elevation.
. ([scriptblock]::Create($sshdAst.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Sync-SshdDefaultShell' }, $true).Extent.Text))
$tk = "HKCU:\Software\jb-test-defaultshell-$PID"
$InformationPreference = 'SilentlyContinue'
try {
    Sync-SshdDefaultShell -Shell 'C:\x\pwsh.exe' -Key $tk
    Check 'login shell: a missing key is created and set' ((Get-ItemProperty -LiteralPath $tk).DefaultShell -eq 'C:\x\pwsh.exe')
    # The key exists but has no DefaultShell yet (a fresh OpenSSH install):
    # strict mode makes reading the missing property throw.
    Remove-ItemProperty -LiteralPath $tk -Name DefaultShell
    Sync-SshdDefaultShell -Shell 'C:\x\pwsh.exe' -Key $tk
    Check 'login shell: a key that exists with no DefaultShell value yet is set, not an error' ((Get-ItemProperty -LiteralPath $tk).DefaultShell -eq 'C:\x\pwsh.exe')
    $script:writes = 0
    $refuse = { param($Key, $Shell) $script:writes++; throw "Requested registry access is not allowed ($Key, $Shell)." }
    $msg = (Sync-SshdDefaultShell -Shell 'C:\x\pwsh.exe' -Key $tk -Writer $refuse 6>&1 | Out-String)
    Check 'login shell: already set means no write at all, and it says so' ($script:writes -eq 0 -and $msg -match 'already set')
    $msg = (Sync-SshdDefaultShell -Shell 'C:\y\pwsh.exe' -Key $tk -Writer $refuse 6>&1 | Out-String)
    Check 'login shell: a refused write is a warning that names the kept shell, not a throw' (
        $script:writes -eq 1 -and $msg -match 'warn' -and $msg -match [regex]::Escape('C:\x\pwsh.exe') -and (Get-ItemProperty -LiteralPath $tk).DefaultShell -eq 'C:\x\pwsh.exe')
} finally {
    Remove-Item -LiteralPath $tk -Force -ErrorAction SilentlyContinue
}$InformationPreference = 'Continue'

# --- python3 ------------------------------------------------------------------
# Running, not existing: a python3 that resolves but exits 9009 (the Store
# alias's answer, measured) is no python3. The REAL Invoke-JbPython and
# Test-JbPython3 run real .cmd stand-ins found on a sandbox PATH.
function Invoke-Py3Probe { param([string]$Body)
    $d = Initialize-Sandbox
    Set-Content -LiteralPath (Join-Path $d 'python3.cmd') -Encoding ascii -Value @('@echo off', $Body)
    Invoke-Lifted -Function Invoke-JbPython, Test-JbPython3 -Stubs '' -Body 'Test-JbPython3' -Environment @{
        PATH = "$d;$env:SystemRoot\System32" }
}
$r = Invoke-Py3Probe 'echo Python was not found; run without arguments to install from the Microsoft Store& exit /b 9009'
Check 'python3: the Store alias (resolves, exits 9009) is not a python3' ($r.Out.Trim() -eq '')
$r = Invoke-Py3Probe 'echo 3.14.11'
Check 'python3: one that runs is reported with its version' ($r.Out -match 'python3 -> 3\.14\.11')

function Invoke-Py3 { param([hashtable]$Environment = @{})
    $e = @{ T_EXE = (Join-Path (Initialize-Sandbox) 'Python314\python.exe') }
    foreach ($k in $Environment.Keys) { $e[$k] = $Environment[$k] }
    # Write-Info to the host, as the real one writes to the console: the stub
    # head's returns its line, which $why would capture with the result.
    $r = Invoke-Lifted -Function Install-JbPython3 -Stubs $pythonStubs -Body @'
function Write-Info { param([string]$Text) Write-Host "info: $Text" }
$why = Install-JbPython3
"WHY: $why"
"FIRST: $(@($env:PATH -split ';')[0])"
$p3 = Join-Path (Split-Path -Parent $env:T_EXE) 'python3.exe'
"LINK: $(if (Test-Path -LiteralPath $p3) { (Get-Item -LiteralPath $p3).LinkType } else { 'none' })"
'@ -Environment $e
    $r | Add-Member -NotePropertyName Dir -NotePropertyValue (Split-Path -Parent $e.T_EXE) -PassThru
}
$r = Invoke-Py3 @{ T_HAVE_PY3 = '1'; T_WINGET = '1' }
Check 'python3: already runs -> nothing installed, linked or moved' (
    $r.Out -match 'WHY: \r?\n' -and $r.Log -eq '' -and $r.Out -match 'LINK: none')
$r = Invoke-Py3 @{ T_HAVE_EXE = '1'; T_WINGET = '1' }
Check 'python3: python.exe but no python3 -> hard link beside it, no winget' (
    $r.Out -match 'LINK: HardLink' -and $r.Log -notmatch 'winget')
Check '... and its directory goes first: on the user Path (-Front) and this PATH' (
    $r.Log -match ('child update-path\.ps1 -Dir ' + [regex]::Escape($r.Dir) + ' -Front') -and
    $r.Out -match ('FIRST: ' + [regex]::Escape($r.Dir)) -and $r.Out -match 'WHY: \r?\n')
$r = Invoke-Py3 @{ T_WINGET = '1'; T_WINGET_MAKES = '1' }
Check 'python3: no Python at all -> winget installs Python.Python.3.14, then links it' (
    $r.Log -match 'winget install --id Python\.Python\.3\.14' -and $r.Out -match 'LINK: HardLink' -and $r.Out -match 'WHY: \r?\n')
$r = Invoke-Py3 @{ T_WINGET = '1' }
Check 'python3: winget that installs nothing is a failure that says so' ($r.Out -match 'WHY: winget ran, but no Python runs')
$r = Invoke-Py3 @{ }
Check 'python3: no Python and no winget is a failure that says so' ($r.Out -match 'WHY: .*winget is not available')
$r = Invoke-Py3 @{ T_WINGET = '1'; T_WINGET_MAKES = '1'; T_DRYRUN = '1' }
Check 'python3: a dry run names the winget install and changes nothing' (
    $r.Out -match '(?s)would run: .*install --id Python\.Python\.3\.14' -and $r.Log -eq '' -and $r.Out -match 'LINK: none')
$r = Invoke-Py3 @{ T_HAVE_EXE = '1'; T_DRYRUN = '1' }
Check 'python3: a dry run with python.exe names the link and links nothing' (
    $r.Out -match 'would hard-link' -and $r.Out -match 'LINK: none' -and $r.Log -eq '')

# --- winget Links: a symbolic link's directory goes first ----------------------
# A real symbolic link needs Developer Mode or an elevated shell (CI is one).
$sb = Initialize-Sandbox
$lad = Join-Path $sb 'lad'
$links = Join-Path $lad 'Microsoft\WinGet\Links'
$pkg = Join-Path $sb 'pkg\make\bin'
$uvDir = Join-Path $sb 'pkg\uv'
New-Item -ItemType Directory -Force $links, $pkg, $uvDir | Out-Null
Set-Content -LiteralPath (Join-Path $pkg 'make.exe') -Value 'MZ'
Set-Content -LiteralPath (Join-Path $uvDir 'uv.exe') -Value 'MZ'
New-Item -ItemType HardLink -Path (Join-Path $links 'uv.exe') -Target (Join-Path $uvDir 'uv.exe') | Out-Null
$canSymlink = $true
try { New-Item -ItemType SymbolicLink -Path (Join-Path $links 'make.exe') -Target (Join-Path $pkg 'make.exe') -ErrorAction Stop | Out-Null }
catch { $canSymlink = $false }
if ($canSymlink) {
    $r = Invoke-Lifted -Function Add-JbWingetSymlinkDir -Stubs $linkStubs -Body @'
Add-JbWingetSymlinkDir
"FIRST: $(@($env:PATH -split ';')[0])"
'@ -Environment @{ LOCALAPPDATA = $lad }
    Check 'links: a symbolic link''s target directory goes first on the user Path (-Front)' (
        $r.Log -match ('child update-path\.ps1 -Dir ' + [regex]::Escape($pkg) + ' -Front'))
    Check '... and first on this PATH' ($r.Out -match ('FIRST: ' + [regex]::Escape($pkg)))
    Check '... and a hard link (uv) is left alone' ($r.Log -notmatch 'pkg\\uv')
} elseif ($env:JB_REAL_WINDOWS_RUNS -eq '1') {
    Check 'links: this runner can create a symbolic link (it is elevated)' $false
} else {
    "  skip  links: no symbolic-link privilege here (no Developer Mode, not elevated); CI runs these"
}

Remove-Item -Recurse -Force $root
"`n$pass passed, $fail failed"
exit $fail
