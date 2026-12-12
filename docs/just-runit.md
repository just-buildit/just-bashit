# just-runit

`just-runit` (alias: `jbx`) is an ephemeral bash tool runner. Fetch a script from a
URL or namespace, call a function it defines, then discard — no installation, no leftover
environment pollution. The bash equivalent of `uvx`, for anything reachable over HTTPS.

!!! danger "You are responsible for what you run"

    `jbx` fetches and executes arbitrary code from any URL you provide.
    It performs no review, scanning, or sandboxing of remote scripts.
    There is no safety guarantee of any kind — that responsibility
    belongs entirely to you. Always inspect a script before running it.

```bash
jbx just-bashit:datetime iso-8601-basic -m
# 20260522T174523.841Z
```

______________________________________________________________________

## Getting just-runit

Source the install script — it downloads `just-runit`, creates `jb`, `jbx`, and
`just-buildit` symlinks in `~/.local/bin`, and exports the updated `PATH` into your
current shell immediately (no new terminal needed):

```bash
. <(curl -sSL https://just-buildit.github.io/get-jb.sh)
```

That's it. `jb` and `jbx` are live in the shell you ran that in.

It also installs `uv` if it is missing, which Python scripts run through.
It uses [`install-uv`](libraries/pkg.md#install-uv), which installs the
build for this machine. The directory uv lands in goes on your PATH right
away. (The native Windows `jbx` from `get-jb.ps1` needs no uv.)

For every later shell it runs [`update-path`](#update-path), which adds
`~/.local/bin` to `~/.bashrc`, to `~/.zshrc` when you have zsh, and on
Windows to your user `Path`.

!!! warning "Use at your own risk"

    This script is provided as-is, without warranty of any kind. It writes
    to `~/.local/bin` and may modify `~/.bashrc`, `~/.zshrc` and, on
    Windows, your user `Path`. The tool it installs
    runs arbitrary remote code with no safety guarantees — you are solely
    responsible for what you choose to run with it. Review the source before
    running: [get-jb.sh](https://just-buildit.github.io/get-jb.sh)

!!! note "Why source instead of pipe to bash?"

    `. <(...)` runs the script in the current shell process, so
    `export PATH=...` reaches you directly. `bash <(...)` or
    `curl ... | bash` spawn a subshell — PATH changes die with it.

To force reinstall even when already at the current version:

```bash
JB_REINSTALL=1 . <(curl -sSL https://just-buildit.github.io/get-jb.sh)
```

### update-path

```bash
jbx update-path
```

Puts `~/.local/bin` on `PATH` for good, in every shell you have: where jbx
lives, and where tools such as just-makeit's `jm`, uv and pipx link their
commands. Installers that put a command there point you at it.

| Shell   | Written to                                                                      |
| ------- | ------------------------------------------------------------------------------- |
| bash    | `~/.bashrc`                                                                     |
| zsh     | `~/.zshrc`, when zsh is installed or the file exists, and always on macOS       |
| Windows | your user `Path` in the registry, written by [`update-path.ps1`](#windows-path) |

An rc file that already has an uncommented line naming `.local/bin`, or
sources just-bashit's own `bashrc.sh` or `profile.sh` (which put it there), is
left exactly as it is. Otherwise a marked block is appended:

```bash
# >>> just-bashit update-path >>>
case ":${PATH}:" in *":${HOME}/.local/bin:"*) ;; *) export PATH="${HOME}/.local/bin:${PATH}" ;; esac
# <<< just-bashit update-path <<<
```

The Windows directory is appended only when no entry of the user `Path`
already expands to it; the other entries, unexpanded `%VARS%` included, and
the value's type are kept. A re-run changes nothing anywhere. Each place gets
one line saying what was written, or why nothing was:

```text
update-path: ~/.bashrc: appended
update-path: ~/.zshrc: line 12 already covers it -- unchanged
update-path: Windows user Path: appended C:\Users\me\.local\bin (new windows see it)
update-path: this shell: jbx puts ~/.local/bin on PATH when this exits
```

Run through the `jbx` function -- [jbx-shell](libraries/jbx-shell.md) in
bash, and `get-jb.ps1`'s in PowerShell -- the shell you ran it in gets the
directory at once, through the reload marker. The script is
`update-path.sh`: the bare name `update-path` is the default namespace's
alias for it, and `jbx just-bashit:update-path` names it directly.

### From PowerShell (Windows)

```powershell
irm https://just-buildit.github.io/get-jb.ps1 | iex
jbx setup-system -DryRun
jbx setup-system
```

On native Windows `jbx` is PowerShell all the way down: no Git for Windows, no
bash, no uv. `get-jb.ps1` runs in Windows PowerShell 5.1 and PowerShell 7 and:

1. Makes sure PowerShell 7 is there, installing `Microsoft.PowerShell` with
    winget when it is not. A machine with no winget gets App Installer first
    ([how](install-deps.md#winget-is-installed-when-missing)); when that cannot
    be had either, a warning with the exact command, and `get-jb.ps1` still
    finishes.
1. Downloads `just-runit.ps1`, the native runner, to
    `%LOCALAPPDATA%\just-bashit` (`JB_RUNNER_DIR`), from the same mirror the
    scripts come from (`JB_JBS_BASE`). The file is written beside itself and
    moved into place, so a failed download never replaces a working runner.
1. Writes `jbx` and `just-runit` **functions** into a marked block of your
    profile, each one line calling the runner, and defines them in the current
    session. Re-running is how you update: the block is rewritten in place, and
    a block written by the older bash-backed `get-jb.ps1` is replaced by it.
1. Proves it with `just-runit --version`.

The block goes in the `CurrentUserAllHosts` profile of **both** editions —
`Documents\WindowsPowerShell\profile.ps1` and `Documents\PowerShell\profile.ps1`
— since they read different files and `setup-system` installs PowerShell 7 on a
machine that has only 5.1. `JB_PS_PROFILE` names the file to use instead, or
several separated like `PATH` (`;` on Windows).

Your own profile lines are never rewritten. A profile that is not valid UTF-8
and has no byte-order mark (what Windows PowerShell 5.1's `Set-Content` writes)
is read as Latin-1 and written back byte for byte.

A profile the installer cannot use is never written: one that cannot be read
(the usual case: OneDrive was uninstalled, Documents still points at the
OneDrive folder, and `profile.ps1` there is an online-only file that cannot be
read without OneDrive), or one hand-edited to hold two blocks, or a begin
marker with no end. The installer names it with the fix, still writes the other
profile and defines `jbx` in the current session, then fails naming each
profile it skipped. To fix an online-only file: recover it from onedrive.com if
you want its content, then delete the placeholder (or reinstall OneDrive so it
downloads), and re-run the one-liner.

Under an execution policy of `Restricted` or `AllSigned` (the default on a
fresh Windows client) PowerShell will not run the profile or the runner.
`get-jb.ps1` says so and ends with the fix:

```powershell
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned
```

#### What runs

`jbx` on native Windows runs **PowerShell scripts**. `just-runit.ps1` is a
runner of the same shape as the bash one — fetch, cache, run — with these
forms:

```powershell
jbx setup-system -DryRun                   # NAME: the default namespace, NAME.ps1
jbx just-bashit:setup-system -Steps ssh    # the same, named
jbx https://example.org/tools/x.ps1 -Flag  # a URL ending in .ps1
```

- The script runs as a **child** `pwsh -NoProfile`, never in your session, so
    it cannot change your variables or location. What it must hand back (a
    directory for your `PATH`) goes through the reload marker
    (`JB_RELOAD_MARKER`): the script appends `path DIR`, and the runner applies it
    to your session when the script exits.
- Arguments arrive as typed, spaces and `*` included, when `jbx` runs in
    PowerShell 7. From Windows PowerShell 5.1 the hop to `pwsh` uses 5.1's
    legacy argument passing, which drops empty-string arguments and mangles
    embedded double quotes. An unquoted `a,b` is a
    PowerShell array, which is passed on as one argument `a,b`, so
    `jbx setup-system -Steps ssh,git` works.
- The exit status is `$LASTEXITCODE`. The runner never ends your session.
- A script's siblings are fetched with it: every `Join-Path $PSScriptRoot 'x.ps1'` in the text (`setup-system.ps1` reads `toml.ps1` and `pkg.ps1`) is
    downloaded beside it. Only plain names are followed; a reference with a path in it is ignored (not fetched, not an error).
- The cache is `%LOCALAPPDATA%\just-runit\jbs` (`JB_CACHE_DIR`), one directory
    per origin so a URL's `tool.ps1` is never served as the mirror's. It is
    refetched after a day (`JB_CACHE_TTL`, seconds), with `--refresh` before the
    spec, or cleared with `jbx cache clear`. A failed refetch runs the cached
    copy and says so. `jbx --version` and `jbx --help` work as you expect.

**What native `jbx` does not do** (it says so, pointing at WSL, rather than
guessing): run bash scripts, call a bash library function such as
`jbx just-bashit:datetime iso-8601-basic`, resolve `gh:` or repository URLs or
`aliases.toml`, or take GNU-style options. Options are PowerShell's: `-DryRun`,
not `--dry-run`, and `-Steps`, not `-s`. For any of those, use
[WSL](guides/new-machine.md#per-environment-notes), where jbx is the bash one.

#### Windows PATH

```powershell
jbx update-path
```

`update-path.ps1` adds `~\.local\bin` to the **user** `Path` in the registry
once: an entry that already expands to that directory is found and nothing is
written, every other entry is kept, and a `REG_EXPAND_SZ` value keeps its
`%VARS%` unexpanded. Run through `jbx`, your current session gets the directory
at once; otherwise open a new window. `-DryRun` says what it would do.

## How it works

```
jb run [OPTIONS] SPEC [FUNCTION [ARGS...]]
   or: jbx [OPTIONS] SPEC [FUNCTION [ARGS...]]
```

`jbx` resolves `SPEC` to a script URL, fetches it, sources it into a subshell,
optionally calls `FUNCTION` with `ARGS`, then exits. The subshell boundary is
the isolation — nothing leaks back to the calling shell.

Fetched scripts are cached at `${XDG_CACHE_HOME:-$HOME/.cache}/just-runit/` and
reused on subsequent calls until the TTL expires (default 1 hour).

______________________________________________________________________

## SPEC forms

| Form                                       | Example                                        | Resolves to                                                                       |
| ------------------------------------------ | ---------------------------------------------- | --------------------------------------------------------------------------------- |
| `NAME`                                     | `install-deps`                                 | default namespace (`just-buildit.github.io`) via `aliases.toml` then direct probe |
| `NS:NAME`                                  | `just-bashit:logging`                          | namespace `NS` — built-in, or [your own](#your-own-namespaces)                    |
| `gh:USER/REPO/PATH`                        | `gh:user/repo/tool.sh`                         | GitHub raw content, default branch `main`                                         |
| `gh:USER/REPO/PATH@REF`                    | `gh:user/repo/tool.sh@v2.1.0`                  | GitHub raw content at a specific ref/tag/SHA                                      |
| `https://...`                              | `https://example.com/tool.sh`                  | Any HTTPS URL                                                                     |
| `[FORGE+]https://HOST/PROJECT//PATH[@REF]` | `https://gitlab.com/acme/tools//ci/tool.sh@v2` | A script by its path in a repository; see [Repository URLs](#repository-urls)     |

**Resolution order for `NAME` / `NS:NAME`:**

1. Look up `NAME` in the namespace's `aliases.toml` (cached)
1. Probe `NS_BASE/NAME.sh` then `NS_BASE/NAME.py`
1. Error if neither resolves

This is the bash resolution. On native Windows, `jbx` is a separate,
PowerShell-only runner that does not read `aliases.toml`: a `NAME` is
`NAME.ps1` in the default namespace. See [What runs](#what-runs).

```bash
# Default namespace (just-buildit.github.io)
jbx install-deps -s apt

# Explicit just-bashit namespace
jbx just-bashit:logging log -t SUCCESS "deployed"

# Explicit just-makeit namespace
jbx just-makeit:install-deps

# GitHub shorthand, pinned to a tag
jbx gh:user/repo/scripts/deploy.sh@v1.4.0 run --env prod

# Full URL
jbx https://example.com/tools/setup.sh configure

# A script in a repository, on any supported forge
jbx https://gitlab.com/acme/tools//ci/deploy.sh@v1.4.0 run --env prod
```

!!! note "just-makeit namespace"

    `just-makeit:NAME` is an ordinary URL-base namespace, like the default
    one, rooted at `https://just-buildit.github.io/just-makeit`. It holds the
    tools that just-makeit publishes for its own users, such as
    `install-deps` (the build-dependency installer). It resolves through that
    site's `aliases.toml` first, then the direct `NAME.sh` / `NAME.py` probe,
    and has no co-fetch bundle.

!!! note "just-bashit namespace co-fetch"

    Libraries like `logging` and `network` depend on other just-bashit
    libraries. When you use `just-bashit:NAME`, `jbx` co-fetches the entire `src/`
    directory into a single cache folder so relative inter-source calls
    resolve correctly — you don't have to manage this yourself.

### Your own namespaces

Register a base once and its scripts get the same short form as the
built-ins:

```bash
just-runit ns add examples gh:hunterdsp/examples/scripts
jbx examples:hello
# Hello World!
```

`NAME:SCRIPT` then resolves exactly as a built-in does: `BASE/aliases.toml`
first, then `BASE/SCRIPT.sh` and `BASE/SCRIPT.py`. Caching, `-r`, `-n`, `-k`
all apply unchanged.

| BASE                                      | Example                                 |
| ----------------------------------------- | --------------------------------------- |
| `gh:USER/REPO[/DIR][@REF]`                | `gh:hunterdsp/examples/scripts@50b94ec` |
| `[FORGE+]https://HOST/PROJECT//DIR[@REF]` | `https://gitlab.com/acme/tools//ci@v2`  |
| `https://HOST/PATH`                       | `https://tools.example.com/sh`          |

`gh:` defaults to `main` and a repository URL to the default branch, as they
do for a script. **Pin a REF to pin the whole namespace:** every script it
serves then comes from that commit.

**A base's REF has no `/` in it** -- a tag, a commit or a branch such as
`main`; `ns add` refuses `gh:o/r/scripts@release/1.x`. A `gh:` script SPEC
takes one (`jbx gh:o/r/t.sh@release/1.x` fetches that branch); a base
pins such a branch by its commit instead.

**The repository chooses the short names**, in an `aliases.toml` at BASE.
It must serve one even if it is empty, as every built-in does — a base whose
`aliases.toml` cannot be fetched is refused rather than probed
([#164](https://github.com/just-buildit/just-bashit/issues/164)). A value
with no `:` is a path relative to BASE, so it stays at a pinned REF:

```toml
[aliases]
hello = "hello-world.sh"                       # BASE/hello-world.sh
far   = "https://cdn.example.org/far.sh"       # used as written
```

```
just-runit ns add NAME BASE   # register; BASE is stored as the URL it names
just-runit ns list            # built-ins, then yours
just-runit ns rm NAME         # remove one of yours
```

They are kept in `${XDG_CONFIG_HOME:-~/.config}/jb/namespaces`, one
`NAME BASE-URL` per line. A built-in name cannot be added or removed, and a
built-in always resolves first, so a hand-edited line cannot redirect
`just-bashit:` or the default namespace. `gh` is not a namespace name: it is
the GitHub shorthand.

### Repository URLs

Name a script by the repository it lives in and its path there, instead of
by a host's raw-content URL:

```text
[FORGE+]https://HOST[:PORT]/PROJECT//PATH[@REF]
```

- **`//`** separates the repository from the path inside it. It cannot be a
    colon, since the scheme and a port already use one. A URL path never
    holds `//`, so an ordinary script URL keeps its meaning.
- **`@REF`** is a branch, tag or commit SHA. Without it, jbx fetches `HEAD`,
    the repository's default branch. (`gh:` keeps its `main` default.) A ref
    containing `/` is refused, because a raw URL cannot tell it from the
    path; pin a tag or SHA instead.
- **`FORGE+`** says which forge serves the host. The four public hosts below
    need no prefix. Any other host must name its forge, because jbx does not
    guess a raw-file layout. An unknown host is refused, and the error says
    which prefix to add.

| `FORGE`              | Known host      | Fetches                                                                          | Covers                                         |
| -------------------- | --------------- | -------------------------------------------------------------------------------- | ---------------------------------------------- |
| `github`             | `github.com`    | `raw.githubusercontent.com/O/R/REF/PATH` (another host: `HOST/O/R/raw/REF/PATH`) | GitHub, GitHub Enterprise Server               |
| `gitlab`             | `gitlab.com`    | `HOST/GROUP/.../PROJECT/-/raw/REF/PATH`                                          | GitLab.com, self-managed GitLab; nested groups |
| `gitea` or `forgejo` | `codeberg.org`  | `HOST/O/R/raw/REF/PATH`                                                          | Gitea, Forgejo, Codeberg                       |
| `bitbucket`          | `bitbucket.org` | `bitbucket.org/O/R/raw/REF/PATH`                                                 | Bitbucket Cloud only                           |

```bash
jbx https://github.com/acme/tools//bin/tool.sh                 # default branch
jbx https://codeberg.org/acme/tools//tool.sh@v2 say hi         # a tag, then fn + args
jbx gitea+https://git.example.com:3000/ops/tools//deploy.sh@0123abc deploy
jbx gitlab+https://gitlab.example.com/platform/ci/tools//lint.sh
```

The repository URL resolves to the raw URL in the table, which is then
fetched like any other URL. Caching, `-r`, `-n`, `-k HASH`, `-f`, `-l`,
`--no-verify`, function calls and argument forwarding all behave as they do
for a plain URL.

**Transports and authentication.** Fetching is HTTPS only, and the TLS
certificate is checked. jbx sends no credentials and fetches straight from the
host, never through a third-party service, so a private repository fails as
it would for an anonymous browser. These are refused, each with an error
saying what to use instead:

- `http://`, `ssh://` and `git@host:` URLs;
- credentials in the URL (`user:token@host`), which would otherwise be
    written to logs and cache metadata;
- Bitbucket Server and Data Center, which serve raw files on another layout;
- an empty or absolute path, or one containing `..`;
- a repository that is not `OWNER/REPO`, except for GitLab groups.

______________________________________________________________________

## Options

| Flag           | Description                                                     |
| -------------- | --------------------------------------------------------------- |
| `-l`           | List functions the script defines, then exit (see below)        |
| `-f`           | Fetch only — cache the script, print its path, run nothing      |
| `-r`           | Refresh — re-fetch even if the cache is fresh                   |
| `-n`           | No-cache — fetch fresh, discard on exit; the cache is untouched |
| `-c`           | Clean environment (minimal env, like `sudo` without `-E`)       |
| `-p VARS`      | Comma-separated vars to pass through when using `-c`            |
| `-t TTL`       | Cache TTL in seconds. Default `3600`. `0` = keep forever        |
| `-k HASH`      | Verify before running: `sha256:HASH` or `md5:HASH`              |
| `-v`           | Verbose — prints fetch/cache activity to stderr                 |
| `--no-verify`  | Skip TLS certificate checks on jbx's own downloads (see below)  |
| `-h`, `--help` | This help. After SPEC, either one goes to the script instead    |

### `--no-verify`

Some networks re-sign TLS with a CA of their own, usually a proxy that
inspects traffic. On a box that does not trust that CA, every jbx download
fails with a certificate error. `--no-verify` makes jbx's own downloads skip
the check, as `curl --insecure` does. That covers the script, the
`aliases.toml` lookup, the just-bashit co-fetch bundle, the probe that
resolves a bare name, and the nested uv install (`JB_NO_VERIFY=1` carries
it to [`install-uv`](libraries/pkg.md#install-uv)'s download). It prints a warning on
every run.

```bash
jbx --no-verify -k sha256:abc123def456 https://example.com/tool.sh run
```

- It has no short form, since `-k` is the checksum, so it is hard to type by
    accident. It is read only before SPEC: `jbx tool.sh --no-verify` passes
    the flag to the script.
- Without TLS checks, anything on the path can change what is downloaded.
    Pin `-k HASH` so the script is still verified before it runs.
- It changes only the downloads jbx makes. A script that fetches more
    (`install-deps`, `setup-system`) does so with its own curl and the box's
    CA store, so trusting the CA is the lasting fix.

______________________________________________________________________

## Cache

Scripts are cached at `${XDG_CACHE_HOME:-$HOME/.cache}/just-runit/` and shared
across all projects on the machine.

**Layout**

```
~/.cache/just-runit/
  <sha256>.sh          # cached script (key = SHA-256 of URL)
  <sha256>.meta        # sidecar: ts=<unix epoch>  url=<original URL>
  aliases-<sha256>.toml  # cached aliases.toml per namespace
  jbs/                 # just-bashit co-fetch bundle
    logging.sh
    network.sh
    ...
```

`-n` neither reads nor writes any of it: the script, the co-fetch bundle and
aliases.toml go to a temporary directory under `$TMPDIR`, removed when the run
exits.

The key is a SHA-256 of the full URL, so two different URLs that happen to
return the same content get separate entries.

**TTL**

Default TTL is 3600 s (1 hour). Override per-invocation with `-t SECONDS`.
`-t 0` disables expiry — the entry is kept until manually removed or `-r` is
used.

**Inspect a cached entry**

```bash
# See which URL a cache file came from and when it was fetched
cat ~/.cache/just-runit/<sha256>.meta
# ts=1779583354
# url=https://raw.githubusercontent.com/just-buildit/just-bashit/main/src/just_bashit/install-deps.sh
```

**Force a fresh fetch (keep the entry, overwrite it)**

```bash
jbx -r just-bashit:install-deps --dry-run
```

**Fetch once, write nothing to disk**

```bash
jbx -n https://example.com/tool.sh run
```

**Purge a single entry**

```bash
jb cache clear https://raw.githubusercontent.com/just-buildit/just-bashit/main/src/just_bashit/install-deps.sh
```

Or manually — find the hash with `-v` then remove the pair:

```bash
jbx -v install-deps 2>&1 | grep 'cache hit'
# jbx: cache hit: /home/you/.cache/just-runit/1f6227a...sh

rm ~/.cache/just-runit/1f6227a...{sh,meta}
```

**Purge the just-bashit bundle** (re-fetched as a unit on next use)

```bash
jb cache clear jbs
```

**Purge everything**

```bash
jb cache clear
```

______________________________________________________________________

## Recipes

**Discover what a script exposes before calling it:**

```bash
jbx -l just-bashit:logging
# color-echo
# is-number
# iso-8601-basic
# log
# log-wait
# trim-from
```

`-l` lists a shell script's functions by **reading** it: nothing in the
script runs, not its top-level commands and not the command substitutions in
its assignments, so it lists any script, main guard or not:

```bash
jbx -l just-bashit:setup-system   # lists; sets nothing up
```

It lists the functions defined at the script's top level and inside a
top-level `if`, then those of each file the script sources (`source FILE` /
`. FILE`), read the same way. A sourced file is found from its path as
written, never by evaluating it: a literal path as it is, and a path built
from an expansion, such as `source "${_SCRIPT_DIR}/toml.sh"`, by its last
component beside the script, which is where jbx co-fetches a just-bashit
script's libraries. One it cannot find is named on stderr and its functions
are not listed. A Python script is parsed (`ast`), never run.

Running is the other half of the same contract: `jbx SPEC` and
`jbx SPEC FUNCTION` both run the script's top level exactly once, as
sourcing it would. A FUNCTION the script does not define exits 127.

**Pin to a checksum for auditable CI use:**

```bash
jbx -k sha256:abc123def456 https://infra.example.com/bootstrap.sh setup
```

**Clean environment — script sees only HOME, TERM, PATH:**

```bash
jbx -c https://example.com/tool.sh run
```

**Pass specific vars into a clean environment:**

```bash
jbx -c -p DEPLOY_TOKEN,AWS_REGION https://example.com/deploy.sh run
```

**Force a fresh fetch (e.g. after a release):**

```bash
jbx -r just-bashit:logging log "refreshed"
```

**Skip the cache entirely — nothing touches disk:**

```bash
jbx -n https://example.com/ephemeral.sh do-thing
```

**Script mode — no function name, just source and run:**

```bash
jbx https://example.com/setup.sh   # runs whatever the script does top-level
```

**One-liner in CI:**

```bash
jbx just-bashit:network test-internet-access -vt 10 || exit 1
```

______________________________________________________________________

## Names

The installer creates two names in `~/.local/bin`:

| Name         | Type    | Takes subcommands? |
| ------------ | ------- | ------------------ |
| `just-runit` | binary  | yes                |
| `jbx`        | symlink | **no**             |

The difference is deliberate. `just-runit` accepts the subcommands below and
falls through to the SPEC runner when the first argument is not one of them;
`jbx` never treats an argument as a subcommand. So a script genuinely named
`install`, `cache` or `secret` is always reachable as `jbx install` — no SPEC is
shadowed by a keyword.

!!! note "`jb` and `just-buildit` are not runner names"

    They were until 0.5.0, which put one token on three different things: the
    GitHub org, the [just-buildit](https://github.com/just-buildit/just-buildit)
    PEP 517 build backend, and this runner. The backend keeps the name — it is
    the one that actually builds. The installer prunes both aliases on upgrade.

______________________________________________________________________

## Subcommands

These are available under `just-runit` only.

### `just-runit install`

Walk up from the current directory to find `bootstrap.toml`, then pre-fetch
every `source` declared under `[tools.*]` into the local cache. Subsequent
`jbx` calls for those tools are instant cache hits. Nothing is run: each tool
is fetched as `just-runit -f` fetches it.

```
  reading /path/to/project/bootstrap.toml
  -> just-bashit:install-deps ok
```

A legacy `jb.toml` met on the walk, before any `bootstrap.toml`, is refused
with the rename to make. See [bootstrap.toml](bootstrap-toml.md).

`just-runit install --no-verify` fetches every tool with
[`--no-verify`](#-no-verify).

### `just-runit ns`

Add, list and remove [your own namespaces](#your-own-namespaces).

### `just-runit cache`

```
just-runit cache clear           # remove everything under ~/.cache/just-runit/
just-runit cache clear jbs       # remove the just-bashit co-fetch bundle only
just-runit cache clear <url>     # remove the entry for one specific URL
just-runit cache -h              # show cache subcommand help
```

### `just-runit secret`

!!! note "Native Windows has its own: `jbx secret`"

    On native Windows `jbx secret ...` runs `secret.ps1`, a PowerShell 7
    script with the same commands and the same config format, plus a
    **`dpapi` backend** that needs no key file at all. See
    [Native Windows](#secret-on-native-windows) below; what follows is the
    bash tool (Linux, macOS and WSL).

Stores a secret encrypted with **gpg, age or systemd-creds** and hands it to one command, so
a token no longer sits in a plaintext file or a shell profile that exports it
to every process.

```bash
printf '%s' "$TOKEN" | just-runit secret set GH_TOKEN   # or type it at the prompt
just-runit secret run GH_TOKEN=GITHUB_TOKEN -- gh auth status
just-runit secret get GH_TOKEN | wl-copy
just-runit secret list
```

| command                                | does                                                                                                                                |
| -------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------- |
| `set NAME [--backend gpg\|age\|creds]` | encrypts stdin, or what you type at a no-echo prompt on a terminal; never an argument; an empty value is refused and stores nothing |
| `get NAME [--show]`                    | writes the value to stdout; refuses a terminal unless `--show`                                                                      |
| `run NAME[=VAR]... -- CMD [ARGS...]`   | execs CMD with each secret in its environment, as VAR (default NAME)                                                                |
| `list`                                 | names and backends, never values                                                                                                    |
| `rm NAME...`                           | deletes                                                                                                                             |
| `migrate NAME --to gpg\|age\|creds`    | re-encrypts with another backend                                                                                                    |
| `rekey [NAME...]`                      | re-encrypts to the recipients the config names now (default: every secret)                                                          |

**The store** is `${XDG_DATA_HOME:-~/.local/share}/jb/secrets/`, directory
mode 700, one `NAME.gpg`, `NAME.age` or `NAME.creds` per secret at mode 600. The extension
*is* the backend: every command but `set` reads it off the file, so a store
holding both kinds works whatever the default is. `set` on a secret already
stored keeps its backend unless `--backend` says otherwise.

**The config** is `${XDG_CONFIG_HOME:-~/.config}/jb/secrets/recipients`, one
`KEY VALUE` per line, `#` starting a comment line:

```text
gpg 0123456789ABCDEF0123456789ABCDEF01234567  # a full gpg fingerprint
age age1qyqszqgpqyqszqgp...     # an age recipient
age ~/.ssh/id_ed25519.pub       # a recipients file: age reads ssh keys too
identity ~/.config/jb/age.key   # what age decrypts with (age-keygen's output,
                                #   or an ssh private key)
default_backend age
```

A `gpg` line is a full 40-hex fingerprint (`gpg --fingerprint KEY`): a
short key id is refused, since short ids collide. An `age` value is a
recipient or an **absolute** path (`~/` counts); a bare word that is
neither is refused, and a relative path is never looked up, so a file
planted in the directory you run from cannot choose the key.

**The recipients file must be mode 600**, and yours; its directory
(`~/.config/jb/secrets`) must be yours and not writable by group or world
(700); an `identity` file must not be readable by them. Each refusal is one
`error:` line naming the `chmod` that fixes it. An editor running under
umask 002 -- the default for a login on Debian and Fedora -- creates the
recipients file as 664, which is refused: `chmod 600` it once. A symlinked
file (a stow-style dotfile) is judged by the file it points to.

With no `gpg` line, gpg encrypts to your own key. With no `default_backend`,
`set` uses gpg when you have a gpg secret key, else `creds` where
systemd-creds can (below), else age.

**No key on disk.** An age identity or a gpg secret key is a file someone can
copy. Two ways to have none:

- **`creds`** (`--backend creds`, stored as `NAME.creds`) runs
    `systemd-creds encrypt --user`: the value is encrypted to a key systemd
    derives for your user, bound to the machine's **TPM2** where there is one,
    and nothing on disk is a key. It needs systemd **256 or newer** (the
    release that added `--user`) running as init, so not a container, not macOS,
    and not WSL without systemd; otherwise it is refused by name and is never
    the default. The credential is also bound to the secret's NAME, so a file
    renamed on disk no longer decrypts. Like `dpapi` on Windows, it is bound to
    this machine: `migrate NAME --to age` for a portable copy. Reinstalling
    the OS, or losing systemd's host key (`/var/lib/systemd/credential.secret`,
    root-only), loses every `creds` secret. "No key file" means none of yours:
    without a TPM the credential also rests on that root-owned host key, so
    root can decrypt it.
- **`age-plugin-tpm`** needs no backend. Generate an identity with the plugin
    (`age-plugin-tpm --generate`), write its recipient (`age1tpm1...`) as an
    `age` line and the identity file as an `identity` line. The file holds a
    TPM-sealed handle, not a key, so a copy is useless off the device, and age
    finds the plugin on `PATH` by itself.

```text
age age1tpm1qexample...           # the plugin's recipient
identity ~/.config/jb/tpm.identity # AGE-PLUGIN-TPM-1..., a sealed handle
```

An unknown key is an
error, not a skipped line, so a typo cannot leave a recipient out.

**What it guarantees:**

- No secret value is ever an argument -- not of `just-runit`, gpg or age. It
    goes in on stdin and comes out on a pipe.
- `migrate` and `rekey` replace a file only once the new copy decrypts to
    the same bytes; any failure leaves the original as it was.
- Shell tracing (`SHELLOPTS=xtrace`, a `BASH_ENV` that runs `set -x`) is
    turned off before any value is handled, so no trace shows one.
- `run` refuses a VAR that changes how CMD runs: `PATH`, `LD_*`, `DYLD_*`,
    `BASH_ENV`, `ENV`, `SHELLOPTS`, `BASHOPTS`, `IFS`, `PS4`,
    `BASH_XTRACEFD`.
- `run` decrypts every secret before it exports any, then execs CMD: CMD is
    the only process given them, not gpg, age, or the shell you ran it from.
    Trailing newlines are dropped, as `$(...)` drops them.
- A missing tool, a missing key and no recipients are each one `error:` line
    naming what to install or configure, never a gpg or age dump, and no
    error message carries a value.

`setup-system -s deps` installs gpg and age.

#### `secret` on native Windows

```powershell
jbx secret set GH_TOKEN                         # no-echo prompt
"$token" | jbx secret set GH_TOKEN              # or from the pipeline
jbx secret run GH_TOKEN=GITHUB_TOKEN -Exec gh auth status
jbx secret get GH_TOKEN --clip                  # to the clipboard
jbx secret list
```

The commands are the bash tool's: `set`, `get`, `run`, `list`, `rm`,
`migrate` and `rekey`, with GNU-style options (`--backend`, `--show`,
`--to`) or PowerShell's (`-Backend`, `-Show`, `-To`). The store is
`%LOCALAPPDATA%\jb\secrets` (`JB_SECRETS_DIR`), the config
`%APPDATA%\jb\secrets\recipients` (`JB_SECRETS_CONFIG`), in the bash
format, with `~\` for your profile.

**Backends.** Three, and the extension is the backend:

| backend | file     | key material                                                   |
| ------- | -------- | -------------------------------------------------------------- |
| `dpapi` | `.dpapi` | none: Windows encrypts to your account; no key file, no config |
| `age`   | `.age`   | an `identity` file (age-keygen's output, or an ssh key)        |
| `gpg`   | `.gpg`   | your gpg key, or the `gpg FINGERPRINT` recipients              |

With no `default_backend` and no gpg secret key, `set` uses **`dpapi`**:
nothing to generate, nothing to leave on disk, nothing to back up or leak.
Only you, on this machine, signed in as you, can decrypt it, which is also its
limit: a reset profile, or a second machine, needs a portable backend. Use
`migrate NAME --to age` for that; `age` and `gpg` secrets are the same files
the bash tool reads. To keep the age key itself off the disk too, point
`identity` at an age-plugin-tpm identity (a TPM-sealed handle, useless off the
device) or an ssh key held by an agent.

**Permissions** are ACLs, not modes. The store and every file written are
given an ACL naming only you. The config, and an age identity file, are
refused when anyone but you, SYSTEM or Administrators can write (config) or
read (identity) them; the error carries the `icacls` line that fixes it.

**What differs from bash:**

- Values are text (UTF-8).
- `get` needs `--show` or `--clip`: under `jbx` the script cannot tell a
    terminal from a pipe, so it never guesses. `--clip` puts the value on the
    Windows clipboard, and so in clipboard history (Win+V) and, where it is
    on, the synced clipboard: use `run` where you can.
- `run` takes `-Exec` where bash takes `--`, because PowerShell drops a bare
    `--` before `jbx` sees it (a quoted `'--'` works too).
- `run` starts CMD as a child and exits with its status; PowerShell has no
    `exec`. It refuses `PATH`, `PATHEXT`, `COMSPEC`, `PSModulePath` and a few
    more as a VAR, and a `.cmd` or `.bat` CMD whose argument holds a cmd
    metacharacter (`& | < > ^ % "` or `!`), which cmd.exe would act on.
- gpg is found under `Git\usr\bin` when it is not on `PATH`, and age under
    winget's `Links` directory. `jbx setup-system` installs age.

### `just-runit version`

Prints `just-runit vX.Y.Z` and exits.

### `just-runit help`

````

just-runit help
just-runit -h
just-runit # bare invocation also prints help

```
```
````
