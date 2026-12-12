# install-deps

`install-deps` installs system packages from a declarative TOML file.
It detects the running OS and package manager automatically, installs all
dependency groups by default, and runs ephemerally via
[`jbx`](just-runit.md) — no local installation required.

```bash
jbx install-deps                  # install all groups (default)
jbx install-deps -g runtime       # runtime packages only
jbx install-deps -n               # dry run — print commands, don't run
```

See [`inspect`](inspect.md) to query what versions are currently installed.

______________________________________________________________________

## File auto-discovery

When no file argument is given, `install-deps` searches the current working
directory for a deps file in this order:

| Priority | Source            | When to use                    |
| -------- | ----------------- | ------------------------------ |
| 1        | explicit path arg | `jbx install-deps myfile.toml` |
| 2        | `bootstrap.toml`  | combined tool + deps manifest  |
| 3        | stdin             | piped input, remote URLs       |

A legacy `jb.toml` or `jb-deps.toml` in place of `bootstrap.toml` is
refused; see [bootstrap.toml](bootstrap-toml.md#removed-names).

**Recommended:** put deps directly in `bootstrap.toml` alongside your tool
declarations — one file covers everything `jb` needs.

```toml
# bootstrap.toml
[project]
name    = "my_project"
version = "0.1.0"

[tools.install-deps]
source = "just-bashit:install-deps"
groups = ["runtime", "dev"]       # opt-out of docs group

[tools.inspect]
source = "just-bashit:inspect"
groups = ["runtime", "dev"]

[runtime.apt]
packages = ["libzmq3-dev"]

[runtime.pacman]
packages = ["zeromq"]

[dev.apt]
packages = ["build-essential", "cmake"]

[dev.pacman]
packages = ["base-devel", "cmake"]

[docs.apt]
packages = ["doxygen", "graphviz"]

[docs.pacman]
packages = ["doxygen", "graphviz"]
```

To keep deps in a separate file, name it on the command line:
`jbx install-deps deps.toml`.

______________________________________________________________________

## The deps.toml format

Dependencies are declared using dotted TOML section headers of the form
`[GROUP.PACKAGE_MANAGER]`. Each section has either a `packages` array or
a `cmd` escape hatch.

```toml
[runtime.apt]
packages = [
    "libzmq3-dev",
    "libfftw3-dev",
]

[runtime.pacman]
packages = ["zeromq", "fftw"]

[dev.apt]
packages = [
    "build-essential",
    "cmake",
    "python3-dev",
]

[dev.pacman]
packages = ["base-devel", "cmake", "python"]
```

**Groups** (`runtime`, `dev`, or any name you choose) let you install only
what a given context needs. You can have as many groups as your project
requires — `test`, `ci`, `docs`, etc.

**Supported package managers:**

| Section key | Package manager | Platform                   |
| ----------- | --------------- | -------------------------- |
| `apt`       | apt-get         | Debian, Ubuntu             |
| `pacman`    | pacman          | Arch, CachyOS, Manjaro     |
| `brew`      | Homebrew        | macOS                      |
| `dnf`       | dnf             | Fedora, RHEL, Rocky, Alma  |
| `zypper`    | zypper          | openSUSE                   |
| `apk`       | apk             | Alpine                     |
| `winget`    | winget          | Windows (WSL: `-s winget`) |

Both multiline and inline array syntax are supported:

```toml
# multiline
[runtime.apt]
packages = [
    "cmake",
    "libzmq3-dev",
]

# inline
[runtime.apt]
packages = ["cmake", "libzmq3-dev"]
```

______________________________________________________________________

## Version pinning

Package strings are passed verbatim to the package manager. Use the PM's
native version syntax to pin when needed:

```toml
[runtime.apt]
packages = ["libzmq3-dev=4.3.4-1"]   # apt: pkg=version

[runtime.dnf]
packages = ["zeromq-devel-4.3.4"]    # dnf: pkg-version
```

!!! note "pacman has no version-pin syntax"

    `pacman -S pkg` always installs the current repo version.
    Use `cmd` (below) to install directly from the package cache.

______________________________________________________________________

## Custom commands (`cmd`)

When `packages` isn't expressive enough, replace the entire install command
for a section with `cmd`. The array is executed verbatim; `packages` is
ignored for that group/section:

```toml
# pin via package cache on Arch. No "sudo" element: cmd is run verbatim,
# so hardcoding it here breaks the same file in a root container.
[runtime.pacman]
cmd = ["pacman", "-U", "--noconfirm",
       "/var/cache/pacman/pkg/zeromq-4.3.5-3-x86_64.pkg.tar.zst"]

# post-install hook on Debian
[runtime.apt]
cmd = ["bash", "-c", "apt-get install -y libzmq3-dev && ldconfig"]

# install from a private registry
[internal.brew]
cmd = ["brew", "install", "--HEAD", "my-org/tap/mylib"]
```

`cmd` and `packages` can coexist across different sections of the same
group — e.g. `[runtime.pacman]` uses `cmd` while `[runtime.apt]` uses
`packages`.

!!! tip

    `jbx inspect` notes `cmd` sections in `jb.versions` but cannot query
    their installed versions. Use the output to confirm the command ran.

______________________________________________________________________

## Default groups

By default `install-deps` installs **all groups** defined in the deps file.
This matches the `uv sync` convention — zero config, everything included.

To restrict which groups are installed when no `-g` flag is given, declare
`groups` under `[tools.install-deps]` in `bootstrap.toml`:

```toml
[tools.install-deps]
source = "just-bashit:install-deps"
groups = ["runtime", "dev"]   # docs and test groups excluded by default
```

The `-g` flag always overrides this, regardless of the toml setting.

______________________________________________________________________

## Installing dependencies

### All groups (default)

```bash
jbx install-deps
```

Installs every group in the file (or the groups listed in
`[tools.install-deps].groups` if set).

### Specific groups

```bash
jbx install-deps -g runtime
jbx install-deps -g dev
jbx install-deps -g runtime,dev,docs
```

### From stdin

```bash
curl -fsSL https://example.com/bootstrap.toml | jbx install-deps
```

______________________________________________________________________

## Options

| Flag         | Long form           | Description                                                                                       |
| ------------ | ------------------- | ------------------------------------------------------------------------------------------------- |
| `-h`         | `--help`            | Show help and exit                                                                                |
| `-n`         | `--dry-run`         | Print commands without executing                                                                  |
| `-v`         | `--verbose`         | Print section, groups, and packages before acting                                                 |
| `-y`         | `--yes`             | Never raise a UAC prompt ([how](#a-package-that-provides-visual-studio-workloads-and-components)) |
| `-s SECTION` | `--section SECTION` | Override auto-detected package manager                                                            |
| `-g GROUP`   | `--groups GROUP`    | Comma-separated groups to install (overrides all defaults)                                        |
|              | `--no-sudo`         | Never prefix `sudo` (root containers, images without it)                                          |
|              | `--sudo`            | Always prefix `sudo`, even when already root                                                      |
|              | `--proxy URL`       | Proxy for package downloads; overrides the environment                                            |
|              | `--template [PATH]` | Write scaffold deps.toml to PATH, or stdout if omitted                                            |

______________________________________________________________________

## Privileges — one file for the workstation and for CI

`install-deps` **derives** whether a `sudo` prefix is needed rather than
assuming one. A command is prefixed only when all three hold:

1. the package manager needs root (`brew` never does),
1. the caller is not already root, and
1. `sudo` resolves on `PATH`.

That is what lets a single `bootstrap.toml` drive both a developer's machine
and CI. A container image runs as root and usually has no `sudo` package at
all, so the same invocation works in both places with no flag:

```yaml
# .github/workflows/ci.yml — inside a debian:latest container
- name: Bootstrap checkout prerequisites
  run: apt-get update && apt-get install -y --no-install-recommends ca-certificates git

- uses: actions/checkout@v7

- name: Install dependencies (bootstrap.toml)
  run: bash src/just_bashit/install-deps.sh
```

Only `git` (and a TLS trust store, on images that ship none) is installed
inline — enough for `actions/checkout`. Everything else comes from
`bootstrap.toml`, so the dependency list exists exactly once.

Force the decision either way when the derivation cannot see the whole
picture — an unprivileged user whose `sudo` lives outside `PATH`, or a
rootless container that must not escalate:

```bash
jbx install-deps --no-sudo   # never escalate
jbx install-deps --sudo      # always escalate
```

If you are not root and `sudo` is not found, the command runs unprivileged
and the package manager reports the permission failure itself, after a
warning on stderr. Nothing else is tried — guessing at another escalation
tool would only hide the real cause.

!!! warning "`cmd` arrays are run verbatim"

    The derivation applies to the `packages` form only. A `cmd` array is
    executed exactly as written, so a hardcoded `"sudo"` in one will fail in
    a root container that has no `sudo` binary. Leave it out and the command
    works in both places:

    ```toml
    [pinned.apt]
    cmd = ["apt-get", "install", "-y", "libzmq3-dev=4.3.4-1"]
    ```

______________________________________________________________________

## Proxies

Every supported package manager fetches over libcurl or reads the standard
proxy variables directly, so `install-deps` does not translate a proxy into
seven different manager-specific flags. It makes sure the variables actually
arrive:

| Variable                      | Set by `--proxy` | Carried from the environment |
| ----------------------------- | ---------------- | ---------------------------- |
| `http_proxy` / `HTTP_PROXY`   | yes              | yes                          |
| `https_proxy` / `HTTPS_PROXY` | yes              | yes                          |
| `all_proxy` / `ALL_PROXY`     | no               | yes                          |
| `no_proxy` / `NO_PROXY`       | no               | yes                          |

Both spellings are set because the managers disagree: apt, apk and libcurl
read the lowercase names, Homebrew's Ruby reads the uppercase ones. A single
URL says nothing about which hosts to bypass or how to reach a SOCKS relay,
so `all_proxy` and `no_proxy` are only ever carried through from the
environment — never synthesised.

### Why setting the variable yourself was not enough

`sudo` resets the environment. Exporting `http_proxy` in your shell and then
running a command that escalates drops it on the far side, which is why

```bash
http_proxy=http://proxy.internal:3128 make install-deps   # used to be ignored
```

appeared to do nothing. The assignments are now re-applied *after* the `sudo`
binary rather than before it, so they survive `env_reset` without depending
on the sudoers `env_keep` list:

```bash
jbx install-deps --dry-run --proxy http://proxy.internal:3128 -s apt
# sudo env http_proxy=http://proxy.internal:3128 https_proxy=… apt-get update
# sudo env http_proxy=http://proxy.internal:3128 https_proxy=… apt-get install …
```

Order matters. `env http_proxy=… sudo apt-get` would set the variable for
`sudo` itself and have it reset away again — the failure this arrangement
exists to avoid.

In a root container there is no `sudo` to escape, and the same command is
correct there too:

```bash
jbx install-deps --dry-run --no-sudo --proxy http://proxy.internal:3128 -s apt
# env http_proxy=http://proxy.internal:3128 https_proxy=… apt-get update
```

### Environment only

With no `--proxy`, whatever is already exported is used as-is — the same
`bootstrap.toml` and the same command work behind a proxy and off it:

```bash
export http_proxy=http://proxy.internal:3128
export no_proxy=localhost,.internal
jbx install-deps
```

A `no_proxy` with no proxy alongside it is left alone: it describes
exceptions to a configuration that does not exist, so it never wraps the
install command.

`--proxy` overrides an ambient value rather than merging with it.

!!! note "`cmd` arrays get the proxy too"

    The variables are exported into the script's own environment, not only
    injected into the managers' argv, so a verbatim `cmd` array inherits
    them like any other child process. This is the one thing that reaches a
    `cmd` without rewriting it.

______________________________________________________________________

## Examples

### Dry run — see what would be installed

`--dry-run` prints exactly what would have run, prefix included — the
`sudo` below is the derived one, and is absent when run as root:

```bash
jbx install-deps --dry-run
# sudo pacman -Syu --needed --noconfirm zeromq fftw
# sudo pacman -Syu --needed --noconfirm base-devel cmake python

jbx install-deps --dry-run -g runtime
# sudo pacman -Syu --needed --noconfirm zeromq fftw

jbx install-deps --dry-run --no-sudo -g runtime
# pacman -Syu --needed --noconfirm zeromq fftw
```

### Verbose output

```bash
jbx install-deps --dry-run --verbose
# section:  pacman
# groups:   runtime,dev
# packages: zeromq fftw
# sudo pacman -Syu --needed --noconfirm zeromq fftw
# packages: base-devel cmake python
# sudo pacman -Syu --needed --noconfirm base-devel cmake python
```

### Override the detected package manager

Useful in containers or CI where auto-detection picks the wrong manager:

```bash
jbx install-deps --section apt
jbx install-deps -s dnf -g runtime
```

### Scaffold a new deps.toml

```bash
jbx install-deps --template            # print to stdout
jbx install-deps --template deps.toml  # write to file
```

### Pin to a specific script commit for reproducible CI

```bash
jbx gh:just-buildit/just-bashit/src/just_bashit/install-deps.sh@abc1234
```

______________________________________________________________________

## Scaffold a new deps.toml

Generate a fully-populated template with all groups and package manager
sections pre-filled with placeholder comments:

```bash
jbx install-deps --template            # stdout
jbx install-deps --template deps.toml  # write to file
```

The generated file includes usage instructions and example values for every
supported section. Delete the sections you don't need, fill in the rest.

______________________________________________________________________

## Windows

Windows has one section, `winget`: the software a machine is set *up* with —
a compiler toolchain, Python, Git, the GitHub CLI. Native Windows has no bash,
so it is read by `install-deps.ps1` (below); from WSL, `install-deps.sh -s winget` installs the same ids on the Windows side. A project builds on Windows
with clang-cl from the Visual Studio Build Tools, which a `winget` table
installs.

### `winget` — installs, natively

```toml
[runtime.winget]
packages = ["Python.Python.3.13"]

[dev.winget]
packages = ["Kitware.CMake", "GitHub.cli"]
```

Names are winget **ids**, not display names. Find one with
`winget search python` and read the `Id` column; `Python.Python.3.13` is an
id, `Python 3.13` is not.

Three things follow from winget itself rather than from any choice here:

- **One package per invocation.** `winget install` takes a single query — a
    second id on the same line is read as an argument to the first. Every other
    manager here takes a list; this one is called once per package.
- **An id `winget list` already finds is skipped**, which is what makes
    re-running the manifest a no-op rather than a reinstall. The probe reads
    `list`'s 0 / non-zero answer instead of the install's exit code, because
    winget returns HRESULTs and a shell sees only the low byte: an absent
    package's `0x8A150014` arrives as plain `20`, indistinguishable from any
    other tool's 20.
- **No `sudo`.** There is none on that side, and a machine-scope package
    raises Windows' own elevation prompt. Reached from WSL as `winget.exe`, a
    sudo prefix would only run the interop call as Linux root.

#### A package that provides Visual Studio workloads and components

`Microsoft.VisualStudio.BuildTools` installs the Visual Studio Installer
*shell*; the MSVC libraries and the Windows SDK are a **workload** added to
it, and clang-cl is a **component**. Its id says nothing about which
workloads or components are there, so `winget list` finding it proves
nothing. Such a package names what it provides in a table of its own, keyed
by the id:

```toml
[dev.winget]
packages = ["Microsoft.VisualStudio.BuildTools"]

[dev.winget."Microsoft.VisualStudio.BuildTools"]
vs_requires = [
    "Microsoft.VisualStudio.Workload.VCTools",
    "Microsoft.VisualStudio.Component.VC.Llvm.Clang",
]
```

A workload id and a component id are listed alike: `vswhere -requires`
matches an instance only when it has every one, and the installer's `--add`
takes either. Those two are `setup-system`'s Windows baseline. The
component (*C++ Clang Compiler for Windows*) installs x64 and ARM64
clang-cl under `VC\Tools\Llvm` and a Developer shell hook,
`Common7\Tools\vsdevcmd\ext\clang_cl.bat`, that puts the one matching the
host on PATH in a Developer PowerShell or Command Prompt. Its companion
`Microsoft.VisualStudio.Component.VC.Llvm.ClangToolset` is MSBuild's
`ClangCL` platform toolset, needed only to build a `.vcxproj` with it.

Installing the toolchain does not put it on `PATH`. A **Developer PowerShell
for VS** has it; a plain PowerShell 7 window gets the same environment from
canonical's `msvc-env.ps1`, which runs `vcvarsall.bat` and applies what it
changed to the session (and to `$GITHUB_ENV` on a runner):

```powershell
irm https://just-buildit.github.io/scripts/msvc-env.ps1 -OutFile msvc-env.ps1
./msvc-env.ps1 x64
```

That one list is both the probe and the install, so the two cannot disagree.
The probe replaces the id probe for that package:

| `vswhere -products * -requires <ids>` | `winget list` | What runs                                                                                                                                                  |
| ------------------------------------- | ------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------- |
| finds an instance                     | —             | nothing                                                                                                                                                    |
| finds none                            | absent        | `winget install --id <id> ... --override "--quiet --wait --norestart --add <id>... --includeRecommended"`                                                  |
| finds none                            | present       | the installed VS Installer's `setup.exe modify --installPath <path> --add <id>... --includeRecommended --quiet --norestart`, elevated through a UAC prompt |

The modify needs admin, and how it gets it is `win-admin-route` in
[`windows.sh`](libraries/windows.md), the ladder `setup-system`'s sshd step
uses too: directly when the shell is already elevated, over the admin ssh
channel when there is one, and otherwise through a UAC prompt -- except under
`--yes`, which never prompts. Then the modify is skipped,
`skipped: needs admin -- re-run from an admin PowerShell`, and the run fails,
since what it wanted is not installed. The dry run names which it would be.

The middle path cannot repair a present shell: winget cancels a re-install of
an id it already lists. Nor can `winget install --force`: a newer bootstrapper
refuses to modify an older install whenever an update is pending. Both
programs live in `%ProgramFiles(x86)%\Microsoft Visual Studio\Installer`.

After either install the probe runs again, and it decides the outcome, not
the exit code. If it finds no instance with every id, the run fails and
names the code, even when that code is 0: an installer that reports success
without installing is caught. If the probe passes, the run succeeds. A code
of 3010, or one of winget's reboot HRESULTs (`0x8A150109`-`0x8A15010B`),
reads *reboot required*, and any other non-zero code is named in a warning.
A shell sees only an exit code's low byte (3010 arrives as 194), so both
installs run through PowerShell's `Start-Process`, which reports the whole
code.

What either install prints is short. The "present without" line names only
the ids the probe finds missing, each probed alone, though every id is
passed to `--add`. The VS Installer's own console output -- about 150 lines
of telemetry and harmless `OperationCanceledException` traces -- goes to a
log file under the temp directory instead, and its path is printed; the
last 20 lines are printed only when the verdict is a failure. While the
installer runs, a progress line shows the elapsed time and its latest
activity:

```text
install-deps: Microsoft.VisualStudio.BuildTools is present without Microsoft.VisualStudio.Component.VC.Llvm.Clang; modifying C:\Program Files (x86)\Microsoft Visual Studio\18\BuildTools, already elevated, no prompt
install-deps: Microsoft.VisualStudio.BuildTools (setup.exe modify): installer output: /tmp/jb-vs-install.Xa81Qz
    installing Microsoft.VisualStudio.VC.Llvm.Clang ... 3m12s
install-deps: Microsoft.VisualStudio.BuildTools (setup.exe modify): done, reboot required (exit 3010)
```

On a terminal that line is rewritten in place every second; without one, a
line is printed every 30 seconds (`JB_VS_PROGRESS_EVERY` changes it). The
activity is the last package step -- downloading, verifying, installing,
caching or removing -- that the VS Installer wrote to its main log,
`%TEMP%\dd_setup_<timestamp>.log`, or failing that, to its captured output.
That log carries no percentage, so none is shown. When neither can be read
(an admin ssh channel that logs in as another user writes to that user's
`%TEMP%`), the line shows the elapsed time alone.

!!! warning "winget ignores `http_proxy`"

    It fetches through WinHTTP and takes the **system** proxy. Its own
    `--proxy` flag is refused until an administrator runs
    `winget settings --enable ProxyCommandLineOptions`, so `install-deps`
    reports a configured proxy rather than passing a flag that would fail
    on a stock machine.

The executable is found as `winget` first and `winget.exe` second: a WSL
`PATH` lookup has no `PATHEXT` to append, and the interop directory holds only
the `.exe`.

### `install-deps.ps1` — native PowerShell, no bash

On native Windows there is no bash to run `install-deps.sh` in. The same job
is `install-deps.ps1`, a PowerShell 7 script that reads the same file and
installs only the `[GROUP.winget]` packages:

```powershell
jbx install-deps -DryRun               # the plan, from ./bootstrap.toml
jbx install-deps -Group dev -Yes       # one group, no prompts
jbx install-deps -File path\to\deps.toml
```

| Option    | Meaning                                                               |
| --------- | --------------------------------------------------------------------- |
| `-File`   | the TOML to read (default `bootstrap.toml`)                           |
| `-Group`  | the group to install (default: every group in the file; see below)    |
| `-DryRun` | print what would be installed; change nothing                         |
| `-Yes`    | never prompt (a prompt would otherwise ask before a UAC-needing step) |

Without `-Group`, every group in the file is read, unless
`[tools.install-deps] groups = [...]` is set, in which case that list is the
default, exactly as for the bash script (see
[Default groups](#default-groups)). A group with no winget table installs
nothing.

Each package is probed with `winget list --id ID --exact` and installed only
when absent, with the same flags as the bash script (`--exact --source winget --silent --accept-package-agreements --accept-source-agreements --disable-interactivity`). A package with `vs_requires` (Visual Studio Build
Tools with workloads) is checked with `vswhere` and installed or modified with
the Visual Studio installer's own arguments, `--add` per workload, one UAC
prompt. Exit status: `0` done, `1` a package failed, `2` the file has no
winget packages (a repo that declares only Linux tables: not a failure for
`setup-system`, which treats `0` and `2` alike).

#### winget is installed when missing

winget ships inside **App Installer** (`Microsoft.DesktopAppInstaller`), which
a fresh image, a new profile or a sandbox can lack. When winget is not found,
`install-deps.ps1`, `get-jb.ps1` and `setup-system`'s `tools` step add App
Installer first, then carry on. Two routes, cheapest first:

1. register the copy Windows already carries for the user
    (`Add-AppxPackage -RegisterByFamilyName`);
1. download the bundle from `https://aka.ms/getwinget` and add it.

A machine that has winget is never touched, and a dry run only says it would.
Windows Server and LTSC have no Store, and the second route can also fail
behind a proxy or without the VC++ runtime package; the run then stops with
the manual route (`Install "App Installer" from the Microsoft Store`), as it
did before. `JB_WINGET` set at all, even to empty, means a test is steering
and the real installer is never run.

______________________________________________________________________

## Platform detection

The package manager is inferred from `/etc/os-release` on Linux and
`uname -s` elsewhere. The mapping:

| `ID` / `ID_LIKE` contains                   | Section                            |
| ------------------------------------------- | ---------------------------------- |
| `debian`, `ubuntu`                          | `apt`                              |
| `arch`, `cachyos`, `manjaro`                | `pacman`                           |
| `fedora`, `rhel`, `centos`, `rocky`, `alma` | `dnf`                              |
| `suse`                                      | `zypper`                           |
| `alpine`                                    | `apk`                              |
| Darwin (`uname`)                            | `brew`                             |
| a bash on native Windows (`*_NT-*` uname)   | refused, naming PowerShell and WSL |

If detection fails, use `--section` to specify the package manager explicitly.

______________________________________________________________________

## Shell compatibility

`install-deps.sh` requires **bash 3.2 or later** — compatible with the
system bash shipped on macOS (bash 3.2.57, GPL-2). No bash 4+ features are
used: no `mapfile`/`readarray`, no associative arrays (`declare -A`), no
`[[ =~ ]]` capture groups.

| Shell     | Minimum version | Notes                                     |
| --------- | --------------- | ----------------------------------------- |
| bash      | 3.2+            | macOS default `/bin/bash` works           |
| zsh       | not supported   | run via `bash install-deps.sh` explicitly |
| dash / sh | not supported   | arrays and process substitution required  |

If your environment ships an older bash or a non-bash shell as `/bin/sh`,
invoke the script directly:

```bash
bash install-deps.sh -g runtime,dev
```

or via `jbx`, which always runs scripts under `bash`:

```bash
jbx install-deps
```
