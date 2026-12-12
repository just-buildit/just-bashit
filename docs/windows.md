# Windows and WSL

just-bashit treats **native Windows** as a first-class operating system, not as
a Linux layer. It has its own entry points, written in PowerShell, that need
no bash and no Git for Windows, nothing but PowerShell. WSL is a separate machine
that happens to share the hardware: it is Linux, and it uses the bash tools.

## Native Windows

PowerShell 5.1 or 7 is all you need to start.

```powershell
irm https://just-buildit.github.io/get-jb.ps1 | iex   # jbx, as a PowerShell function
jbx setup-system -DryRun                              # the plan, no changes
jbx setup-system                                      # do it
```

| Job                              | Script                                           | Reference                                                                 |
| -------------------------------- | ------------------------------------------------ | ------------------------------------------------------------------------- |
| Get `jbx`                        | `get-jb.ps1`                                     | [From PowerShell](just-runit.md#from-powershell-windows)                  |
| Run a script by name or URL      | `just-runit.ps1` (the `jbx` function)            | [What runs](just-runit.md#what-runs)                                      |
| Set the machine up               | `setup-system.ps1`                               | [setup-system](setup-system.md)                                           |
| Install a project's packages     | `install-deps.ps1` (winget)                      | [install-deps](install-deps.md#install-depsps1-native-powershell-no-bash) |
| Put a directory on the user Path | `update-path.ps1`                                | [Windows PATH](just-runit.md#windows-path)                                |
| OpenSSH server and agent         | `windows-sshd.ps1`, run by the `sshd` step       | [The sshd step](setup-system.md#the-sshd-step)                            |
| OneDrive folder redirection      | `windows-folders.ps1`, run by the `folders` step | [The folders step](setup-system.md#the-folders-step-native-windows)       |
| PowerShell key bindings          | `profile-template.ps1`                           | [Templates](templates.md#profile-templateps1)                             |

Packages come from **winget** only. A project builds on Windows with clang-cl
from the Visual Studio Build Tools; a plain PowerShell 7 window gets the same
environment as a Developer PowerShell from `msvc-env.ps1` (see
[install-deps](install-deps.md#windows)). Options are PowerShell's: `-DryRun`,
`-Steps`, `-Skip`, not `--dry-run`, `-s`, `-x`.

Native `jbx` runs **PowerShell scripts**. It does not run the bash libraries;
it says so and points at WSL rather than guessing. Encrypted secrets are
`jbx secret` (`secret.ps1`), with a `dpapi` backend that needs no key file:
[`secret` on native Windows](just-runit.md#secret-on-native-windows).

## WSL

A WSL distro is an ordinary Linux machine: use the Linux tabs everywhere, and
`get-jb.sh`. Three tools exist only because WSL sits next to a Windows host:

- [`ssh-to-windows`](ssh-to-windows.md) publishes the distro's ssh keys to the
    Windows side with the ACLs Windows OpenSSH insists on.
- The [`certs`](setup-system.md#the-certs-step-wsl) step copies Windows'
    trusted root certificates into the distro.
- [`windows.sh`](libraries/windows.md) finds Windows programs from the distro
    and reaches the host's own sshd; the bash `sshd` step uses it to repair the
    Windows side from WSL.

All three are WSL-only. A bash on native Windows is
refused, naming PowerShell and WSL.

## Which one am I in?

| You see                               | You are in     | Use                         |
| ------------------------------------- | -------------- | --------------------------- |
| A `PS C:\>` prompt                    | native Windows | The PowerShell column above |
| A bash prompt in Windows Terminal/WSL | Linux (WSL)    | The bash tools              |
| `uname -r` says `microsoft`           | Linux (WSL)    | The bash tools              |

One physical machine can be both, and setting up one half does not set up the
other. Run `setup-system` in each.
