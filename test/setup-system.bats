# shellcheck disable=SC2154  # BATS_TEST_TMPDIR, HELP_REGEX, PROJECT_ROOT set by bats/common-setup
# shellcheck disable=SC2016  # $HOME stays unexpanded on purpose in RC_LINE/PF_LINE
# shellcheck disable=SC2012  # ls -ld is the portable way to read a mode string
load 'test_helper/common-setup'
_common_setup

# Every test runs against a throwaway HOME so nothing here can touch the
# developer's real ~/.bashrc, ~/.ssh or ~/.gitconfig.
setup() {
	HOME="${BATS_TEST_TMPDIR}/home"
	XDG_CONFIG_HOME="${HOME}/.config"
	# The jbx reload marker goes under XDG_STATE_HOME; inherited, a run with
	# JB_CALLER_APPLIES=1 wrote it into the developer's real state directory,
	# where their next `jbx` applied the test's PATH (found 2026-10-31).
	XDG_STATE_HOME="${HOME}/.local/state"
	export HOME XDG_CONFIG_HOME XDG_STATE_HOME
	mkdir -p "${HOME}"
	cd "${BATS_TEST_TMPDIR}" || return 1

	# Plain Linux unless a test says otherwise. On a real WSL box the real
	# /proc/version says microsoft, and every step that reaches Windows then
	# reached the REAL one: the ssh step published a test's throwaway key
	# into the developer's own %USERPROFILE%\.ssh (2026-10-03). A test that
	# wants WSL writes its own /proc/version and stubs the Windows side.
	echo "Linux version 6.8.0-generic (not WSL)" >"${BATS_TEST_TMPDIR}/proc-version"
	export JB_PROC_VERSION="${BATS_TEST_TMPDIR}/proc-version"
	# And no Windows to find even if a step asks anyway: win-exe looks on
	# PATH and then under the C: drive in the mount table, so both are
	# emptied of the real one. A test's own stubs and fake mounts, set
	# after this, are the only Windows it can reach.
	: >"${BATS_TEST_TMPDIR}/mounts"
	export JB_PROC_MOUNTS="${BATS_TEST_TMPDIR}/mounts"
	# Nor the real token check (#184): CI's Windows runners are elevated.
	export JB_WIN_ELEVATED=0
	# Nor the real scutil (#225): on a Mac the ssh step would ask it, and
	# could rename the machine. This one answers nothing, so the step names
	# the key by $HOSTNAME as anywhere else; _mac_stubs puts its own first.
	mkdir -p "${BATS_TEST_TMPDIR}/noscutil"
	printf '#!/bin/sh\nexit 1\n' >"${BATS_TEST_TMPDIR}/noscutil/scutil"
	chmod +x "${BATS_TEST_TMPDIR}/noscutil/scutil"
	PATH="${BATS_TEST_TMPDIR}/noscutil:${PATH}"
	# Nor Windows' own OpenSSH client (#190): on a native Windows runner the
	# agent step would otherwise ask the machine's real ssh-agent service.
	export JB_WIN_OPENSSH="${BATS_TEST_TMPDIR}/no-openssh"
	# Nor the user's real known folders (#204): on the Windows runner the
	# folders step is a default one, and reads this key -- a scratch one
	# that does not exist, so it finds nothing redirected and moves nothing.
	export JB_KNOWN_FOLDERS_KEY='HKCU:\Software\just-bashit-test\setup-system-bats-absent'
	# Not on native Windows (MSYS2, Cygwin): there the suite runs ON the real
	# Windows, its cmd.exe is the machine's own and on PATH by design, and
	# the tests that drive it already account for that.
	case "${OSTYPE:-}" in
	msys* | cygwin*) ;;
	*) _hide_windows_path cmd.exe powershell.exe icacls.exe whoami.exe ;;
	esac

	# Sourcing profile.sh starts a real ssh-agent, and a daemon that
	# outlives the test holds the output pipe bats reads from — its
	# formatter then never sees EOF and the whole run hangs until something
	# kills it (six hours, on a CI runner). Off by default here; the one
	# test that exercises the bootstrap turns it back on deliberately.
	export JB_SSH_AGENT=0
	# And no ssh round trip to GitHub from the ssh step: the suite runs
	# offline. The tests of that check stub ssh and turn it back on.
	export JB_SSH_GITHUB_CHECK=0
	# Nor the closing installed report, which runs every tool's --version --
	# including a test's recording stub ssh. Its own tests turn it on.
	export JB_INSTALLED_REPORT=0

	RC_LINE='if [ -r "$HOME/.config/just-bashit/bashrc.sh" ]; then . "$HOME/.config/just-bashit/bashrc.sh"; fi'
	PF_LINE='if [ -r "$HOME/.config/just-bashit/profile.sh" ]; then . "$HOME/.config/just-bashit/profile.sh"; fi'
}

# Reap anything this test started that outlives it. `kill` on a recorded pid,
# not `pkill -f`: minimal images ship no procps at all — fedora:latest has
# neither pkill nor ps — and a cleanup that silently does not run is how a
# leaked daemon hangs the whole suite.
teardown() {
	local pidfile="${BATS_TEST_TMPDIR}/rt/agent.pid" pid
	if [ -r "${pidfile}" ]; then
		pid=$(cat "${pidfile}" 2>/dev/null || true)
		[ -n "${pid}" ] && kill "${pid}" 2>/dev/null
	fi
	return 0
}

# A bootstrap.toml covering every package manager, so the deps step resolves
# whatever the host actually runs.
_write_deps_toml() {
	cat >"${1}" <<-'EOF'
		[runtime.apt]
		packages = ["curl"]

		[runtime.pacman]
		packages = ["curl"]

		[runtime.brew]
		packages = ["curl"]

		[runtime.dnf]
		packages = ["curl"]

		[runtime.zypper]
		packages = ["curl"]

		[runtime.apk]
		packages = ["curl"]

		[runtime.msys2]
		packages = ["curl"]
	EOF
}

# ---------------------------------------------------------------------------
# CLI surface
# ---------------------------------------------------------------------------

@test 'setup-system.sh help -h' {
	run setup-system.sh -h
	assert_success
	assert_output --regexp "${HELP_REGEX}"
}

@test 'setup-system.sh --help long form' {
	run setup-system.sh --help
	assert_success
	assert_output --partial "Steps:"
}

@test 'setup-system.sh unknown option' {
	run setup-system.sh -z
	assert_failure
	assert_output --partial "Invalid option: -z"
}

@test 'setup-system.sh -s requires an argument' {
	run setup-system.sh -s
	assert_failure
}

@test 'setup-system.sh --prefix requires an argument' {
	run setup-system.sh --prefix
	assert_failure
}

@test 'unknown step is rejected before anything runs' {
	run setup-system.sh -n -s bogus
	assert_failure
	assert_output --partial "unknown step 'bogus'"
	assert_output --partial "known steps"
}

@test 'unknown step in --skip is rejected' {
	run setup-system.sh -n -x nope
	assert_failure
	assert_output --partial "unknown step 'nope'"
}

# A step list holding a space is what PowerShell makes of an unquoted
# `-s sshd,git` (#196). Matched against a space-joined list, 'sshd git'
# passed validation (the two steps are adjacent there), then matched
# nothing in the run loop and ended in "no steps selected". Each pair below
# is adjacent in _STEPS_ALL, or the old check would refuse it as well.
@test 'a step holding a space is rejected, by name (#196)' {
	run setup-system.sh -n -s 'sshd git'
	assert_failure
	assert_output --partial "unknown step 'sshd git'"
	refute_output --partial "no steps selected"
}

@test 'a skip holding a space is rejected, by name (#196)' {
	run setup-system.sh -n -s shell -x 'git tools'
	assert_failure
	assert_output --partial "unknown step 'git tools'"
}

@test 'a bootstrap.toml step holding a space is rejected, by name (#196)' {
	cat >bootstrap.toml <<-'EOF'
		[tools.setup-system]
		steps = ["tools pwsh"]
	EOF
	run setup-system.sh -n
	assert_failure
	assert_output --partial "unknown step 'tools pwsh'"
}

# ---------------------------------------------------------------------------
# Templates
# ---------------------------------------------------------------------------

@test '--template prints the bashrc template' {
	run setup-system.sh --template
	assert_success
	assert_output --partial "history-search-backward"
	assert_output --partial "bashrc.d"
}

@test '--template writes the bashrc template to a file' {
	run setup-system.sh --template "${BATS_TEST_TMPDIR}/out.sh"
	assert_success
	run grep -q "history-search-backward" "${BATS_TEST_TMPDIR}/out.sh"
	assert_success
}

@test '--template-profile prints the profile template' {
	run setup-system.sh --template-profile
	assert_success
	assert_output --partial "ssh-agent"
	assert_output --partial "_jb_path_prepend"
}

@test '--template-profile writes the PowerShell template to a .ps1 path' {
	# `jbx setup-system --template-profile $PROFILE` in pwsh: $PROFILE is a
	# .ps1, and the POSIX template there broke every PowerShell session.
	run setup-system.sh --template-profile \
		"${BATS_TEST_TMPDIR}/Microsoft.PowerShell_profile.PS1"
	assert_success
	run grep -q 'PSReadLine' \
		"${BATS_TEST_TMPDIR}/Microsoft.PowerShell_profile.PS1"
	assert_success
	run grep -q '_jb_path_prepend' \
		"${BATS_TEST_TMPDIR}/Microsoft.PowerShell_profile.PS1"
	assert_failure
}

@test '--template-profile from PowerShell prints the PowerShell template' {
	JB_CALLER=pwsh run setup-system.sh --template-profile
	assert_success
	assert_output --partial "PSReadLine"
	refute_output --partial "_jb_path_prepend"
}

# ---------------------------------------------------------------------------
# Dry run
# ---------------------------------------------------------------------------

@test 'dry run announces itself and changes nothing' {
	run setup-system.sh -n
	assert_success
	assert_output --partial "dry run"
	assert [ ! -e "${HOME}/.bashrc" ]
	assert [ ! -e "${HOME}/.profile" ]
	assert [ ! -e "${HOME}/.config/just-bashit" ]
	assert [ ! -e "${HOME}/.ssh" ]
	assert [ ! -e "${HOME}/.gitconfig" ]
}

@test 'dry run covers every step' {
	run setup-system.sh -n
	assert_success
	assert_output --partial "deps —"
	assert_output --partial "folders —"
	assert_output --partial "shell —"
	assert_output --partial "ssh —"
	assert_output --partial "git —"
	assert_output --partial "tools —"
	assert_output --partial "pwsh —"
	assert_output --partial "claude —"
	# Opt-in: sshd opens a listening port and certs widens what the machine
	# trusts, so only -s or the toml selects either -- except sshd on native
	# Windows, where it is a default step (#190): the Windows runner.
	case "${OSTYPE:-}" in
	msys* | cygwin*) assert_output --partial "sshd —" ;;
	*) refute_output --partial "sshd —" ;;
	esac
	refute_output --partial "certs —"
}

@test 'dry run prints a summary' {
	run setup-system.sh -n -s shell
	assert_success
	assert_output --partial "summary"
	assert_output --partial "shell:"
}

@test '-s selects a subset of steps' {
	run setup-system.sh -n -s git
	assert_success
	assert_output --partial "git —"
	refute_output --partial "claude —"
	refute_output --partial "shell —"
}

@test '--skip drops a step' {
	run setup-system.sh -n -x claude,deps
	assert_success
	assert_output --partial "shell —"
	refute_output --partial "claude —"
	refute_output --partial "deps —"
}

@test 'steps run in canonical order however they are listed' {
	run setup-system.sh -n -s claude,shell
	assert_success
	local shell_pos claude_pos
	shell_pos=$(echo "${output}" | grep -n "shell —" | cut -d: -f1)
	claude_pos=$(echo "${output}" | grep -n "claude —" | cut -d: -f1)
	assert [ "${shell_pos}" -lt "${claude_pos}" ]
}

@test '[tools.setup-system].steps restricts the default step set' {
	cat >bootstrap.toml <<-'EOF'
		[tools.setup-system]
		source = "just-bashit:setup-system"
		steps = ["shell", "git"]
	EOF
	run setup-system.sh -n
	assert_success
	assert_output --partial "shell —"
	assert_output --partial "git —"
	refute_output --partial "claude —"
}

@test 'explicit -s overrides the toml steps key' {
	cat >bootstrap.toml <<-'EOF'
		[tools.setup-system]
		steps = ["shell"]
	EOF
	run setup-system.sh -n -s git
	assert_success
	assert_output --partial "git —"
	refute_output --partial "shell —"
}

# ---------------------------------------------------------------------------
# shell step
# ---------------------------------------------------------------------------

@test 'shell step installs both templates and the drop-in directory' {
	run setup-system.sh -s shell
	assert_success
	assert [ -f "${HOME}/.config/just-bashit/bashrc.sh" ]
	assert [ -f "${HOME}/.config/just-bashit/profile.sh" ]
	assert [ -d "${HOME}/.config/just-bashit/bashrc.d" ]
}

@test 'shell step adds the source lines' {
	run setup-system.sh -s shell
	assert_success
	run grep -qxF "${RC_LINE}" "${HOME}/.bashrc"
	assert_success
	run grep -qxF "${PF_LINE}" "${HOME}/.profile"
	assert_success
}

@test 'shell step preserves existing bashrc content' {
	printf '# my own settings\nexport MINE=1\n' >"${HOME}/.bashrc"
	run setup-system.sh -s shell
	assert_success
	run grep -qxF 'export MINE=1' "${HOME}/.bashrc"
	assert_success
}

@test 'shell step is idempotent — one source line after three runs' {
	setup-system.sh -s shell >/dev/null
	setup-system.sh -s shell >/dev/null
	setup-system.sh -s shell >/dev/null
	assert_equal "$(grep -cxF "${RC_LINE}" "${HOME}/.bashrc")" 1
	assert_equal "$(grep -cxF "${PF_LINE}" "${HOME}/.profile")" 1
}

@test 'shell step reports up-to-date on the second run' {
	setup-system.sh -s shell >/dev/null
	run setup-system.sh -s shell
	assert_success
	assert_output --partial "up to date"
}

@test 'shell step backs up a modified copy before replacing it' {
	setup-system.sh -s shell >/dev/null
	echo '# hand edited' >>"${HOME}/.config/just-bashit/bashrc.sh"
	run setup-system.sh -s shell
	assert_success
	assert_output --partial "kept as"
	run grep -qxF '# hand edited' "${HOME}/.config/just-bashit/bashrc.sh.bak"
	assert_success
}

@test 'shell step also wires ~/.bash_profile when that file exists' {
	touch "${HOME}/.bash_profile"
	run setup-system.sh -s shell
	assert_success
	run grep -qxF "${PF_LINE}" "${HOME}/.bash_profile"
	assert_success
}

@test 'shell step leaves ~/.bash_profile alone when it does not exist' {
	run setup-system.sh -s shell
	assert_success
	assert [ ! -e "${HOME}/.bash_profile" ]
}

@test '--prefix installs somewhere else and points the source line there' {
	local prefix="${BATS_TEST_TMPDIR}/elsewhere"
	run setup-system.sh -s shell --prefix "${prefix}"
	assert_success
	assert [ -f "${prefix}/bashrc.sh" ]
	run grep -qF "${prefix}/bashrc.sh" "${HOME}/.bashrc"
	assert_success
}

@test 'installed bashrc is syntactically valid bash' {
	setup-system.sh -s shell >/dev/null
	run bash -n "${HOME}/.config/just-bashit/bashrc.sh"
	assert_success
}

@test 'installed profile is syntactically valid sh' {
	setup-system.sh -s shell >/dev/null
	run sh -n "${HOME}/.config/just-bashit/profile.sh"
	assert_success
}

@test 'installed profile sets PATH and starts no agent when one exists' {
	setup-system.sh -s shell >/dev/null
	mkdir -p "${HOME}/.local/bin"
	run bash -c ". '${HOME}/.config/just-bashit/profile.sh'; echo \"\${PATH}\""
	assert_success
	assert_output --partial "${HOME}/.local/bin"
}

@test 'the ssh-agent bootstrap does not hold the caller output pipe' {
	command -v ssh-agent >/dev/null 2>&1 || skip "ssh-agent not installed"
	setup-system.sh -s shell >/dev/null
	local rt="${BATS_TEST_TMPDIR}/rt"
	mkdir -p "${rt}"
	chmod 700 "${rt}"

	# The regression: starting the agent through `eval "$(ssh-agent ...)"`
	# hands the daemon the write end of a pipe, which it never closes, so
	# anything reading that pipe waits forever. Here the reader is a
	# `timeout`ed cat, which turns "waits forever" into a failed assertion
	# instead of a hung suite — the reader must die on its own, because
	# killing the writer would leave the orphaned agent holding the pipe.
	# SSH_AUTH_SOCK is unset for the inner shell on purpose: with one
	# inherited the bootstrap correctly adopts it and starts nothing, which
	# is the path this test is not about.
	#
	# `3>&-` closes bats' own TAP descriptor before the agent can inherit
	# it. Redirecting the daemon's 0/1/2 is not enough on its own — any fd
	# above 2 that happens to be open gets inherited too, and bats' fd 3 is
	# read by its formatter, so an agent holding it hangs the run just as
	# thoroughly as one holding stdout.
	run bash -c "env -u SSH_AUTH_SOCK XDG_RUNTIME_DIR='${rt}' JB_SSH_AGENT=1 \
		bash -c '. \"${HOME}/.config/just-bashit/profile.sh\"; \
		         printf %s \"\$SSH_AGENT_PID\" > \"${rt}/agent.pid\"; \
		         echo done' 3>&- \
		| timeout 15 cat"
	assert_success
	assert_output --partial "done"
	assert [ -S "${rt}/just-bashit-agent.sock" ]
	assert [ -s "${rt}/agent.pid" ]
}

@test 'installed bashrc is a no-op for non-interactive shells' {
	setup-system.sh -s shell >/dev/null
	run bash -c ". '${HOME}/.config/just-bashit/bashrc.sh'; echo \"rc=\${JB_BASHRC:-unset}\""
	assert_success
	assert_output --partial "rc=unset"
}

@test 'installed bashrc binds the arrow keys in an interactive shell' {
	setup-system.sh -s shell >/dev/null
	run bash --norc -ic ". '${HOME}/.config/just-bashit/bashrc.sh'; bind -q history-search-backward"
	assert_success
	# Readline renders ESC as \e on some builds and \M- on others (Debian's
	# prints "\M-[A"), so match the rendering-independent tail.
	assert_output --regexp '\\(e|M-)\[A'
}

@test 'installed bashrc sources profile when no login shell has' {
	setup-system.sh -s shell >/dev/null
	run bash --norc -ic ". '${HOME}/.config/just-bashit/bashrc.sh'; echo \"pf=\${JB_PROFILE:-unset}\""
	assert_success
	assert_output --partial "pf=1"
}

@test 'bashrc.d drop-ins are sourced' {
	setup-system.sh -s shell >/dev/null
	echo 'JB_DROPIN=yes' >"${HOME}/.config/just-bashit/bashrc.d/99-test.sh"
	run bash --norc -ic ". '${HOME}/.config/just-bashit/bashrc.sh'; echo \"d=\${JB_DROPIN:-unset}\""
	assert_success
	assert_output --partial "d=yes"
}

@test 'JB_PROMPT=0 leaves PS1 alone' {
	setup-system.sh -s shell >/dev/null
	run bash --norc -ic "JB_PROMPT=0; . '${HOME}/.config/just-bashit/bashrc.sh'; echo \"pc=\${PROMPT_COMMAND:-unset}\""
	assert_success
	refute_output --partial "_jb_prompt"
}

# ---------------------------------------------------------------------------
# ssh step
# ---------------------------------------------------------------------------

@test 'ssh step generates no key during a dry run' {
	run setup-system.sh -n -s ssh
	assert_success
	assert [ ! -e "${HOME}/.ssh" ]
}

@test 'ssh step skips cleanly when ssh-keygen is unavailable' {
	if [[ ${OSTYPE:-} == msys* || ${OSTYPE:-} == cygwin* ]]; then
		skip "ssh step is not designed for Windows yet: a PATH-restricted \
ssh-keygen removal is not reproducible under MSYS2"
	fi
	# A PATH containing only what the script needs to reach the ssh step,
	# which is everything except ssh-keygen itself: the step still fixes
	# permissions, and only generation needs the binary.
	local stub="${BATS_TEST_TMPDIR}/stub" cmd
	mkdir -p "${stub}"
	for cmd in bash dirname tr mkdir chmod; do
		ln -sf "$(command -v "${cmd}")" "${stub}/${cmd}"
	done
	run env PATH="${stub}" \
		bash "${PROJECT_ROOT}/src/just_bashit/setup-system.sh" -s ssh
	assert_success
	assert_output --partial "skipping"
}

@test 'ssh step does not replace an existing key' {
	mkdir -p "${HOME}/.ssh"
	touch "${HOME}/.ssh/id_ed25519" "${HOME}/.ssh/id_ed25519.pub"
	run setup-system.sh -s ssh
	assert_success
	assert_output --partial "not generating another"
	assert_equal "$(cat "${HOME}/.ssh/id_ed25519")" ""
}

@test 'ssh step creates a key and prints it' {
	command -v ssh-keygen >/dev/null 2>&1 || skip "ssh-keygen not installed"
	run setup-system.sh -y -s ssh
	assert_success
	assert_output --partial "ssh-ed25519"
	assert_output --partial "EMPTY passphrase"
	assert_equal "$(find "${HOME}/.ssh" -name '*.pub' | wc -l)" 1
}

# A stub gh that records its arguments. Its `auth status` exits with the
# given code, so 0 is signed in and 1 is not; every other call succeeds and
# prints nothing, which is all `ssh-key list` needs to show an empty account.
_stub_gh() { # auth-status exit code -> stub dir, which is printed
	local dir="${BATS_TEST_TMPDIR}/ghstub"
	mkdir -p "${dir}"
	cat >"${dir}/gh" <<-EOF
		#!/usr/bin/env bash
		printf '%s\n' "\$*" >>"${dir}/calls"
		if [ "\$1 \$2" = "auth status" ]; then exit $1; fi
		exit 0
	EOF
	chmod +x "${dir}/gh"
	printf '%s' "${dir}"
}

# gh registers a new key itself, so the printed command is not needed.
@test 'ssh step adds a new key to GitHub with gh' {
	command -v ssh-keygen >/dev/null 2>&1 || skip "ssh-keygen not installed"
	local gh_dir
	gh_dir="$(_stub_gh 0)"
	run env PATH="${gh_dir}:${PATH}" HOSTNAME=fakebox setup-system.sh -y -s ssh
	assert_success
	assert_output --partial "added ${HOME}/.ssh/fakebox.pub to GitHub as 'fakebox'"
	refute_output --partial "public key — add it to GitHub"
	run cat "${gh_dir}/calls"
	assert_output --partial "ssh-key add ${HOME}/.ssh/fakebox.pub --title fakebox"
}

# Without a sign-in, an unattended run cannot open the browser, so it prints
# the command as before and never calls ssh-key add.
@test 'ssh step prints the key when gh is not signed in and --yes is set' {
	command -v ssh-keygen >/dev/null 2>&1 || skip "ssh-keygen not installed"
	local gh_dir
	gh_dir="$(_stub_gh 1)"
	run env PATH="${gh_dir}:${PATH}" HOSTNAME=fakebox setup-system.sh -y -s ssh
	assert_success
	assert_output --partial "public key — add it to GitHub"
	run cat "${gh_dir}/calls"
	refute_output --partial "ssh-key add"
}

# A gh stub with a memory, for the registration paths. State lives in files
# beside it: auth_rc is what `auth status` exits with; `auth login` flips it
# to 0; `needs_scope` makes `ssh-key list` fail until `auth refresh` ran;
# `ssh-key list` prints the box key's public half once `has_key` exists (the
# key is generated by the step, so its blob cannot be written in advance).
_stub_gh_state() { # auth_rc [needs_scope] [has_key] -> stub dir, printed
	local dir="${BATS_TEST_TMPDIR}/ghstate"
	mkdir -p "${dir}"
	printf '%s\n' "$1" >"${dir}/auth_rc"
	[[ -n ${2:-} ]] && : >"${dir}/needs_scope"
	[[ -n ${3:-} ]] && : >"${dir}/has_key"
	cat >"${dir}/gh" <<-EOF
		#!/usr/bin/env bash
		d="${dir}"
		printf '%s\n' "\$*" >>"\${d}/calls"
		case "\$1 \$2" in
		"auth status") exit "\$(cat "\${d}/auth_rc")" ;;
		"auth login") echo 0 >"\${d}/auth_rc"; exit 0 ;;
		"auth refresh") : >"\${d}/scoped"; exit 0 ;;
		"ssh-key list")
			[[ -e "\${d}/needs_scope" && ! -e "\${d}/scoped" ]] && exit 1
			[[ -e "\${d}/has_key" ]] && cat "${HOME}/.ssh/fakebox.pub"
			exit 0 ;;
		esac
		exit 0
	EOF
	chmod +x "${dir}/gh"
	printf '%s' "${dir}"
}

# A key GitHub already has, found on its blob: nothing is added, and the
# add-it-yourself fallback is not printed.
@test 'ssh step: a key GitHub already has is reported, not added again' {
	command -v ssh-keygen >/dev/null 2>&1 || skip "ssh-keygen not installed"
	local d
	d="$(_stub_gh_state 0 "" has)"
	run env PATH="${d}:${PATH}" HOSTNAME=fakebox setup-system.sh -y -s ssh
	assert_success
	assert_output --partial "GitHub already has ${HOME}/.ssh/fakebox.pub"
	refute_output --partial "public key — add it to GitHub"
	run cat "${d}/calls"
	refute_output --partial "ssh-key add"
}

# The list cannot be read until admin:public_key is granted, so a key GitHub
# has looks absent at first: the check runs again after the scope refresh.
@test 'ssh step: after the scope refresh, a key GitHub already has is not added' {
	command -v ssh-keygen >/dev/null 2>&1 || skip "ssh-keygen not installed"
	local d
	d="$(_stub_gh_state 0 needs has)"
	run env PATH="${d}:${PATH}" HOSTNAME=fakebox setup-system.sh -y -s ssh
	assert_success
	assert_output --partial "adding the admin:public_key scope"
	assert_output --partial "GitHub already has ${HOME}/.ssh/fakebox.pub"
	refute_output --partial "public key — add it to GitHub"
	run cat "${d}/calls"
	assert_output --partial "auth refresh"
	refute_output --partial "ssh-key add"
}

# Not signed in, at a terminal, without --yes: gh signs in (the browser flow
# is the stub's `auth login`), then the key is added. _tty (common-setup:
# script(1), util-linux's or macOS's BSD one) gives the step the terminal it
# asks for; ssh-keygen is wrapped to take an empty passphrase, since nothing
# can type one.
@test 'ssh step: signs in with gh at a terminal, then adds the key' {
	command -v ssh-keygen >/dev/null 2>&1 || skip "ssh-keygen not installed"
	command -v script >/dev/null 2>&1 || skip "script(1) not installed"
	local d real
	d="$(_stub_gh_state 1)"
	real="$(command -v ssh-keygen)"
	printf '#!/usr/bin/env bash\nexec "%s" -q -N "" "$@"\n' "${real}" \
		>"${d}/ssh-keygen"
	chmod +x "${d}/ssh-keygen"
	run _tty env PATH="${d}:${PATH}" HOSTNAME=fakebox \
		"${PROJECT_ROOT}/src/just_bashit/setup-system.sh" -s ssh
	assert_success
	assert_output --partial "signing in to GitHub"
	assert_output --partial "added ${HOME}/.ssh/fakebox.pub to GitHub as 'fakebox'"
	run cat "${d}/calls"
	assert_output --partial "auth login -h github.com"
	assert_output --partial "ssh-key add"
}

# The key is named after the host by bash's own $HOSTNAME, never
# hostname(1): Fedora's WSL image has no hostname command, and the old
# fallback named the key `id_ed25519` there (2026-10-03). Pinning HOSTNAME
# is the proof -- code that still called hostname(1) would ignore it.
@test 'ssh step names the key after the host without hostname(1)' {
	run env HOSTNAME=fakebox.example.org setup-system.sh -n -s ssh
	assert_success
	assert_output --partial "generating ed25519 key ${HOME}/.ssh/fakebox"
	assert_output --partial "-C $(id -un)@fakebox "
	refute_output --partial "id_ed25519"
}

# The guard above, checked: from a test's default environment the real
# Windows is out of reach. On a CI runner this passes trivially; on a WSL
# box it is the only thing between the suite and the developer's profile.
@test 'the real Windows is unreachable from a default test' {
	case "${OSTYPE:-}" in
	msys* | cygwin*) skip "native Windows: the suite runs on the real Windows" ;;
	*) ;;
	esac
	run bash -c ". '${PROJECT_ROOT}/src/just_bashit/windows.sh'; win-exe cmd.exe"
	assert_failure
	run bash -c ". '${PROJECT_ROOT}/src/just_bashit/windows.sh'; win-home"
	assert_failure
}

# A fake WSL with a fake Windows profile: /proc/version says microsoft,
# cmd.exe answers %USERPROFILE%, wslpath maps it to WINHOME, and icacls and
# whoami exist for ssh-to-windows. All stubs, first on PATH -- on a real WSL
# box the genuine programs are on PATH too, and none of them may answer.
_box_key_stubs() {
	STUBS="${BATS_TEST_TMPDIR}/stubs"
	WINHOME="${BATS_TEST_TMPDIR}/winprofile"
	mkdir -p "${STUBS}" "${WINHOME}"
	echo "Linux version 6.6.87-microsoft-standard-WSL2" >"${BATS_TEST_TMPDIR}/proc-version"
	export JB_PROC_VERSION="${BATS_TEST_TMPDIR}/proc-version"
	export HOSTNAME=fakebox STUBS WINHOME
	printf '#!/bin/bash\nprintf "C:\\\\Users\\\\tester\\r\\n"\n' >"${STUBS}/cmd.exe"
	cat >"${STUBS}/wslpath" <<-EOF
		#!/bin/bash
		case "\$1" in
		-u) printf '%s\n' "${WINHOME}" ;;
		*) printf 'C:\\\\Users\\\\tester\\\\.ssh\n' ;;
		esac
	EOF
	printf '#!/bin/bash\nprintf "box\\\\tester\\r\\n"\n' >"${STUBS}/whoami.exe"
	printf '#!/bin/bash\nexit 0\n' >"${STUBS}/icacls.exe"
	chmod +x "${STUBS}"/*
	PATH="${STUBS}:${PATH}"
}

# 1. a key in this distro wins: Windows is not even read.
@test 'ssh step on WSL keeps a key this distro already has' {
	_box_key_stubs
	mkdir -p "${HOME}/.ssh" "${WINHOME}/.ssh"
	printf 'mine\n' >"${HOME}/.ssh/own"
	printf 'mine.pub\n' >"${HOME}/.ssh/own.pub"
	printf 'win\n' >"${WINHOME}/.ssh/fakebox"
	printf 'win.pub\n' >"${WINHOME}/.ssh/fakebox.pub"
	run setup-system.sh -y -s ssh
	assert_success
	assert_output --partial "ssh:     ok (existing key)"
	assert [ ! -e "${HOME}/.ssh/fakebox" ]
}

# 2. none here, one on Windows: adopted byte for byte, nothing generated.
# Distros do not share a filesystem; generating here minted a second
# `matt@<box>` key on the same machine (2026-10-03).
@test 'ssh step on WSL adopts the box key from the Windows profile' {
	_box_key_stubs
	mkdir -p "${WINHOME}/.ssh"
	printf -- '-----BEGIN OPENSSH PRIVATE KEY-----\nwin\n' >"${WINHOME}/.ssh/fakebox"
	printf 'ssh-ed25519 AAAA matt@fakebox\n' >"${WINHOME}/.ssh/fakebox.pub"
	run setup-system.sh -y -s ssh
	assert_success
	assert_output --partial "adopting this box's key from ${WINHOME}/.ssh/fakebox"
	assert_output --partial "ssh:     ok (box key from Windows: ${HOME}/.ssh/fakebox)"
	refute_output --partial "generating"
	cmp -s "${WINHOME}/.ssh/fakebox" "${HOME}/.ssh/fakebox"
	cmp -s "${WINHOME}/.ssh/fakebox.pub" "${HOME}/.ssh/fakebox.pub"
	# Mode bits mean nothing on NTFS (the windows/ucrt64 runner reports 644
	# after chmod 600), as the permission tests above already say.
	case "${OSTYPE:-}" in
	msys* | cygwin*) ;;
	*) assert_equal "$(stat -c %a "${HOME}/.ssh/fakebox")" "600" ;;
	esac
}

# 3. none anywhere: generated, then published to Windows for the next distro.
@test 'ssh step on WSL publishes a new box key to the Windows profile' {
	_box_key_stubs
	run setup-system.sh -n -s ssh
	assert_success
	assert_output --partial "generating ed25519 key ${HOME}/.ssh/fakebox"
	assert_output --partial "publishing fakebox to ${WINHOME}/.ssh"
}

# Off WSL there is no Windows profile to read or write.
@test 'ssh step off WSL neither adopts nor publishes' {
	_box_key_stubs
	echo "Linux version 6.8.0-generic" >"${JB_PROC_VERSION}"
	run setup-system.sh -n -s ssh
	assert_success
	assert_output --partial "generating ed25519 key ${HOME}/.ssh/fakebox"
	refute_output --partial "adopting"
	refute_output --partial "publishing"
}

# GitHub's answer to `ssh -T`, played by a stub: STUB_GH=ok|denied|down.
_github_ssh_stub() {
	local stubs="${BATS_TEST_TMPDIR}/ghstub"
	mkdir -p "${stubs}"
	cat >"${stubs}/ssh" <<-'EOF'
		#!/bin/bash
		printf '%s\n' "$*" >>"${BATS_TEST_TMPDIR}/ssh.argv"
		case "${STUB_GH:-ok}" in
		ok) echo "Hi octocat! You've successfully authenticated, but GitHub does not provide shell access." >&2; exit 1 ;;
		denied) echo "git@github.com: Permission denied (publickey)." >&2; exit 255 ;;
		*) echo "ssh: connect to host github.com port 22: Connection timed out" >&2; exit 255 ;;
		esac
	EOF
	chmod +x "${stubs}/ssh"
	PATH="${stubs}:${PATH}"
	export JB_SSH_GITHUB_CHECK=1
}

@test 'ssh step reports the GitHub account a key authenticates as' {
	command -v ssh-keygen >/dev/null 2>&1 || skip "ssh-keygen not installed"
	_github_ssh_stub
	STUB_GH=ok run env HOSTNAME=fakebox setup-system.sh -y -s ssh
	assert_success
	assert_output --partial "github:  ok (fakebox authenticates as octocat)"
	# THIS key, not whatever the agent offers.
	run cat "${BATS_TEST_TMPDIR}/ssh.argv"
	assert_output --partial "-i ${HOME}/.ssh/fakebox -o IdentitiesOnly=yes -o BatchMode=yes"
}

@test 'ssh step says how to register a key GitHub refuses' {
	command -v ssh-keygen >/dev/null 2>&1 || skip "ssh-keygen not installed"
	_github_ssh_stub
	STUB_GH=denied run env HOSTNAME=fakebox setup-system.sh -y -s ssh
	assert_success
	assert_output --partial "github:  NOT registered (gh ssh-key add ${HOME}/.ssh/fakebox.pub"
}

# BatchMode cannot unlock a passphrase, so GitHub's refusal says nothing
# about registration -- reported as untestable, never as "not registered".
@test 'ssh step does not call a passphrase key unregistered' {
	command -v ssh-keygen >/dev/null 2>&1 || skip "ssh-keygen not installed"
	mkdir -p "${HOME}/.ssh"
	ssh-keygen -q -t ed25519 -N secret -f "${HOME}/.ssh/fakebox" -C t@fakebox
	_github_ssh_stub
	STUB_GH=denied run env HOSTNAME=fakebox SSH_AUTH_SOCK= setup-system.sh -s ssh
	assert_success
	assert_output --partial "github:  not tested (passphrase"
	refute_output --partial "NOT registered"
}

@test 'ssh step says when GitHub cannot be reached' {
	command -v ssh-keygen >/dev/null 2>&1 || skip "ssh-keygen not installed"
	_github_ssh_stub
	STUB_GH=down run env HOSTNAME=fakebox setup-system.sh -y -s ssh
	assert_success
	assert_output --partial "github:  not tested (github.com unreachable over ssh)"
}

# The installed report: each tool's own --version, and its path. A stub uv
# first on PATH stands in for whatever the host has, so the row is known.
@test 'the summary lists each tool with its version and path' {
	local stubs="${BATS_TEST_TMPDIR}/vstubs"
	mkdir -p "${stubs}"
	printf '#!/bin/bash\necho "uv 9.8.7 (x86_64-unknown-linux-gnu)"\n' >"${stubs}/uv"
	chmod +x "${stubs}/uv"
	PATH="${stubs}:${PATH}" JB_INSTALLED_REPORT=1 run setup-system.sh -n -s shell
	assert_success
	assert_output --partial "installed (as of now: this dry run changed nothing)"
	assert_output --regexp "    uv +9\.8\.7 +${stubs}/uv"
}

# _path_without NAME -- PATH minus every directory that holds NAME, so the
# copy a test plants elsewhere is the only one there is.
_path_without() {
	local dir kept=""
	local IFS=:
	for dir in ${PATH}; do
		[[ -e "${dir}/$1" ]] && continue
		kept="${kept:+${kept}:}${dir}"
	done
	printf '%s\n' "${kept}"
}

# uv and claude land in ~/.local/bin, which the run that installed them has
# not got on PATH yet: found there, not reported missing.
@test 'the installed report looks in ~/.local/bin as well as PATH' {
	mkdir -p "${HOME}/.local/bin"
	printf '#!/bin/bash\necho "1.2.3 (Claude Code)"\n' >"${HOME}/.local/bin/claude"
	chmod +x "${HOME}/.local/bin/claude"
	local path_without_claude
	path_without_claude="$(_path_without claude)"
	PATH="${path_without_claude}" JB_INSTALLED_REPORT=1 run setup-system.sh -n -s shell
	assert_success
	assert_output --regexp "    claude +1\.2\.3 +${HOME}/.local/bin/claude"
}

# "open a new shell" only when the running shell is really out of date: it
# was printed after every run, `-s ssh` included, which touches nothing a
# shell reads at startup.
@test 'no new-shell hint when nothing the shell reads changed' {
	command -v ssh-keygen >/dev/null 2>&1 || skip "ssh-keygen not installed"
	run setup-system.sh -y -s ssh
	assert_success
	refute_output --partial "exec bash -l"
}

@test 'the new-shell hint says why, and only until the shell is current' {
	run setup-system.sh -s shell
	assert_success
	assert_output --partial "open a new shell, or run: exec bash -l"
	assert_output --partial "(.bashrc now sources just-bashit)"
	# Everything is in place now: a second run has nothing to reload.
	run setup-system.sh -s shell
	assert_success
	refute_output --partial "exec bash -l"
}

@test 'a tool in ~/.local/bin off PATH asks for a new shell' {
	mkdir -p "${HOME}/.local/bin"
	printf '#!/bin/bash\necho uv 1.0.0\n' >"${HOME}/.local/bin/uv"
	chmod +x "${HOME}/.local/bin/uv"
	local p
	p="$(_path_without uv)"
	PATH="${p}" run setup-system.sh -n -s ssh
	assert_success
	assert_output --partial "(${HOME}/.local/bin is not on this shell's PATH)"
}

# ---------------------------------------------------------------------------
# The installed report's rows are the baseline's (#180): one declaration,
# read by the install and by the report. These read the table the way the
# report does, so they follow whatever it says -- a package swapped in or
# out changes the expected rows with it.
# ---------------------------------------------------------------------------
_baseline_toml() {
	sed -n "/^read -r -d '' _BASELINE_TOML/,/^EOF/p" \
		"${PROJECT_ROOT}/src/just_bashit/setup-system.sh" | sed '1d;$d;s/^\t//'
}

# _expected_rows SECTION -- `cmd NAME` / `vs ID` per package, by the rule the
# report documents: vs_requires, else provides, else the package's own name
# unless it has a table of its own.
_expected_rows() {
	# shellcheck disable=SC1091
	source "${PROJECT_ROOT}/src/just_bashit/toml.sh"
	local toml name v n
	toml="$(_baseline_toml)"
	while IFS= read -r name; do
		n=0
		while IFS= read -r v; do
			[[ -n ${v} ]] && {
				echo "vs ${v}"
				n=1
			}
		done < <(toml_get_array baseline "$1.\"${name}\"" vs_requires <<<"${toml}")
		while IFS= read -r v; do
			[[ -n ${v} ]] && {
				echo "cmd ${v}"
				n=1
			}
		done < <(toml_get_array baseline "$1.\"${name}\"" provides <<<"${toml}")
		if [[ ${n} -eq 0 && ${toml} != *"[baseline.$1.\"${name}\"]"* ]]; then
			echo "cmd ${name}"
		fi
	done < <(toml_get_packages baseline "$1" <<<"${toml}")
}

# A package's own table must name a package of its section, and a package
# that cannot be a command name (Kitware.CMake) must have one: otherwise the
# report would probe for a command called "Kitware.CMake" and call it
# missing forever.
@test 'every baseline package has a report row it can probe for' {
	# shellcheck disable=SC1091
	source "${PROJECT_ROOT}/src/just_bashit/toml.sh"
	local toml hdr sec name bad=""
	toml="$(_baseline_toml)"
	while IFS= read -r hdr; do
		sec="${hdr#\[baseline.}"
		name="${sec#*.\"}"
		name="${name%\"\]}"
		sec="${sec%%.*}"
		toml_get_packages baseline "${sec}" <<<"${toml}" | grep -qxF -- "${name}" ||
			bad="${bad} [${sec}] has a table for ${name}, which it does not install;"
	done < <(grep -E '^\[baseline\.[a-z0-9]+\."[^"]+"\]$' <<<"${toml}")
	for sec in apt pacman dnf zypper apk brew winget msys2; do
		while IFS= read -r name; do
			[[ ${name} =~ ^[a-z0-9][a-z0-9+_-]*$ ]] && continue
			[[ ${toml} == *"[baseline.${sec}.\"${name}\"]"* ]] ||
				bad="${bad} [${sec}] ${name} is no command name and has no table;"
		done < <(toml_get_packages baseline "${sec}" <<<"${toml}")
	done
	assert_equal "${bad}" ""
}

# Stub every command the winget section reports, and a vswhere that knows
# every Visual Studio id, so each row's answer is known.
_winget_report_stubs() {
	local stubs="${BATS_TEST_TMPDIR}/wrstubs" row
	mkdir -p "${stubs}" "${BATS_TEST_TMPDIR}/vsi"
	while IFS= read -r row; do
		[[ ${row} == cmd\ * ]] || continue
		printf '#!/bin/bash\necho "%s 9.9.9"\n' "${row#cmd }" >"${stubs}/${row#cmd }"
		chmod +x "${stubs}/${row#cmd }"
	done < <(_expected_rows winget)
	printf '#!/bin/bash\necho "C:\\\\VS\\\\BuildTools"\n' >"${BATS_TEST_TMPDIR}/vsi/vswhere.exe"
	chmod +x "${BATS_TEST_TMPDIR}/vsi/vswhere.exe"
	export JB_VS_INSTALLER="${BATS_TEST_TMPDIR}/vsi"
	# Git Bash: winget and no pacman, so the winget section alone (MSYS2,
	# with pacman, reports its own section too). No real registry PATH.
	# The pacman-free bin is built once per file: on MSYS2 one build costs
	# ~30 s, and two of them pushed CI's 30-minute Windows leg over.
	if [[ ! -d "${BATS_FILE_TMPDIR}/bin-without" ]]; then
		# `|| true` as in the `$(_bin_without ...)` callers: a dangling
		# symlink in the host's /usr/bin fails one ln and nothing else.
		BATS_TEST_TMPDIR="${BATS_FILE_TMPDIR}" _bin_without pacman >/dev/null || true
	fi
	printf '#!/bin/bash\nexit 0\n' >"${BATS_TEST_TMPDIR}/winget"
	chmod +x "${BATS_TEST_TMPDIR}/winget"
	export JB_WINGET="${BATS_TEST_TMPDIR}/winget"
	REPORT_PATH="${stubs}:${PROJECT_ROOT}/src/just_bashit:${BATS_FILE_TMPDIR}/bin-without"
	export JB_REGISTRY_PATH=""
}

@test 'the installed report on winget lists the winget baseline, not make/cc/pkg-config' {
	_winget_report_stubs
	JB_UNAME_S=MINGW64_NT-10.0-26100 JB_INSTALLED_REPORT=1 PATH="${REPORT_PATH}" \
		run setup-system.sh -n -s tools
	assert_success
	local row
	while IFS= read -r row; do
		case "${row}" in
		cmd\ *) assert_output --regexp "    ${row#cmd } +9\.9\.9 " ;;
		vs\ *) assert_output --regexp "    ${row#vs } +installed +C:.VS.BuildTools" ;;
		esac
	done < <(_expected_rows winget)
	# The Unix commands the apt section installs and winget's does not are
	# not asked about.
	while IFS= read -r row; do
		_expected_rows winget | grep -qxF -- "${row}" && continue
		[[ ${row} == cmd\ * ]] || continue
		refute_output --regexp "^    ${row#cmd } "
	done < <(_expected_rows apt)
}

@test 'the installed report reports a missing Visual Studio workload as missing' {
	_winget_report_stubs
	printf '#!/bin/bash\nexit 0\n' >"${BATS_TEST_TMPDIR}/vsi/vswhere.exe"
	JB_UNAME_S=MINGW64_NT-10.0-26100 JB_INSTALLED_REPORT=1 PATH="${REPORT_PATH}" \
		run setup-system.sh -n -s tools
	assert_success
	assert_output --regexp "    Microsoft\.VisualStudio\.[A-Za-z.]+ +missing"
}

# A winget install this run made lands on the registry's PATH, which no
# running process rereads: found there, it is reported where it is, not as
# missing, and the closing advice names the directory.
#
# claude stands in for the installed tool: it is a row on every platform,
# and the host's own copy (if any) is in a directory PATH can drop without
# dropping /usr/bin, as hiding cmake would.
_registry_tool() {
	REG_DIR="${BATS_TEST_TMPDIR}/Program Files/Claude/bin"
	mkdir -p "${REG_DIR}"
	printf '#!/bin/bash\necho "4.4.4 (Claude Code)"\n' >"${REG_DIR}/claude"
	chmod +x "${REG_DIR}/claude"
}

@test 'a tool only on the registry PATH is reported, and asks a PowerShell caller for a new window' {
	_registry_tool
	JB_REGISTRY_PATH="${REG_DIR}" JB_CALLER=pwsh JB_INSTALLED_REPORT=1 \
		PATH="$(_path_without claude)" run setup-system.sh -n -s shell
	assert_success
	assert_output --regexp "    claude +4\.4\.4 +${REG_DIR}/claude"
	assert_output --partial "open a new PowerShell window"
	assert_output --partial "(${REG_DIR} is on the Windows PATH, not this window's)"
	# The shell step changed bash's rc files, which a PowerShell caller
	# never has to reload: each jbx call starts a fresh login bash (#179).
	refute_output --partial "exec bash -l"
	refute_output --partial "bashrc.sh changed"
}

@test 'from PowerShell with no PATH change, no closing advice at all' {
	run env JB_CALLER=pwsh setup-system.sh -s shell
	assert_success
	refute_output --partial "exec bash -l"
	refute_output --partial "open a new"
	refute_output --partial "now sources just-bashit"
	assert [ ! -e "${XDG_STATE_HOME}/just-bashit/reload" ]
}

@test 'a bash caller is told about a registry-only directory, and the jbx function gets it' {
	_registry_tool
	JB_REGISTRY_PATH="${REG_DIR}" JB_CALLER_APPLIES=1 JB_INSTALLED_REPORT=1 \
		PATH="$(_path_without claude)" run setup-system.sh -s shell
	assert_success
	assert_output --partial "(${REG_DIR} is on the Windows PATH, not this shell's)"
	run cat "${XDG_STATE_HOME}/just-bashit/reload"
	assert_line "path ${REG_DIR}"
}

# The `jbx` function's half of the handshake: setup-system writes the marker
# only when the function asked (JB_CALLER_APPLIES=1), never on a dry run,
# and names just-bashit's own files plus ~/.local/bin.
@test 'a run through the jbx function leaves it a marker, and says so' {
	JB_CALLER_APPLIES=1 run setup-system.sh -s shell
	assert_success
	assert_output --partial "jbx applies this to your shell when setup-system exits:"
	refute_output --partial "open a new shell"
	local m="${XDG_STATE_HOME:-${HOME}/.local/state}/just-bashit/reload"
	assert [ -f "${m}" ]
	run cat "${m}"
	assert_line "profile ${XDG_CONFIG_HOME}/just-bashit/profile.sh"
	assert_line "bashrc ${XDG_CONFIG_HOME}/just-bashit/bashrc.sh"
	assert_line "path ${HOME}/.local/bin"
}

@test 'a direct run or a dry run leaves no marker' {
	local m="${HOME}/.local/state/just-bashit/reload"
	run setup-system.sh -s shell
	assert_output --partial "open a new shell"
	assert [ ! -e "${m}" ]
	JB_CALLER_APPLIES=1 run setup-system.sh -n -s shell
	assert [ ! -e "${m}" ]
}

@test 'the shell step installs jbx-shell.sh beside bashrc.sh' {
	run setup-system.sh -s shell
	assert_success
	cmp -s "${PROJECT_ROOT}/src/just_bashit/jbx-shell.sh" \
		"${XDG_CONFIG_HOME}/just-bashit/jbx-shell.sh"
}

# End to end: the function around the REAL setup-system. The same shell that
# ran it must see both templates applied -- no new shell.
@test 'jbx setup-system applies to the shell that ran it' {
	local stubs="${BATS_TEST_TMPDIR}/jbxbin"
	mkdir -p "${stubs}"
	printf '#!/bin/bash\nshift\nexec bash "%s" "$@"\n' \
		"${PROJECT_ROOT}/src/just_bashit/setup-system.sh" >"${stubs}/jbx"
	chmod +x "${stubs}/jbx"
	# Interactive (-i), as a user's shell is: bashrc.sh returns at once in a
	# non-interactive one, as a bashrc should. --norc: only what jbx sources.
	run bash --norc -i -c "PATH=\"${stubs}:\${PATH}\"
		. \"${PROJECT_ROOT}/src/just_bashit/jbx-shell.sh\"
		jbx setup-system -s shell >/dev/null
		echo \"profile=\${JB_PROFILE:-unset} bashrc=\${JB_BASHRC:-unset}\""
	assert_success
	assert_output --partial "jbx: applied to this shell: profile.sh bashrc.sh"
	assert_output --partial "profile=1 bashrc=1"
}

# Native Windows builds with clang-cl (just-makeit, doppler); the MinGW gcc
# toolchain is gone from the msys2 baseline, and pwsh joins winget's.
_baseline_section() {
	sed -n "/^\t\[baseline\.$1\]/,/^\t\[/p" \
		"${PROJECT_ROOT}/src/just_bashit/setup-system.sh" | grep 'packages'
}

@test 'the Windows baselines: clang-cl, pwsh and gh by winget, no MinGW' {
	run _baseline_section winget
	# clang-cl is a Build Tools component (below); LLVM.LLVM installed it
	# on no PATH (#181).
	refute_output --partial '"LLVM.LLVM"'
	assert_output --partial '"Microsoft.PowerShell"'
	assert_output --partial '"Microsoft.VisualStudio.BuildTools"'
	# gh: whose keys the sshd step authorizes, a default step there (#190).
	assert_output --partial '"GitHub.cli"'
	run _baseline_section msys2
	assert_success
	refute_output --partial "mingw-w64"
}

# The Build Tools id alone is the installer shell: the C++ workload clang-cl
# links against (#67), and clang-cl itself, the component whose Developer
# shell hook puts it on PATH (#181), are what its table declares, read the
# way install-deps reads it.
@test 'the winget baseline declares the C++ workload and clang-cl' {
	# shellcheck disable=SC1091
	source "${PROJECT_ROOT}/src/just_bashit/toml.sh"
	local baseline
	baseline=$(sed -n "/^read -r -d '' _BASELINE_TOML/,/^EOF/p" \
		"${PROJECT_ROOT}/src/just_bashit/setup-system.sh" | sed 's/^\t//')
	run toml_get_array baseline 'winget."Microsoft.VisualStudio.BuildTools"' \
		vs_requires <<<"${baseline}"
	assert_success
	assert_output "Microsoft.VisualStudio.Workload.VCTools
Microsoft.VisualStudio.Component.VC.Llvm.Clang"
}

# MSYS2's section has no compiler now, so an MSYS2 host (Windows uname,
# pacman present) also runs the winget section for the native toolchain.
_win_pkg_stubs() {
	local d="${BATS_TEST_TMPDIR}/winpkg"
	mkdir -p "${d}"
	printf '#!/bin/bash\nexit 0\n' >"${d}/pacman"
	printf '#!/bin/bash\necho "winget stub $*" >&2\nexit 0\n' >"${d}/winget"
	chmod +x "${d}"/*
	PATH="${d}:${PATH}"
}

@test 'deps on MSYS2 also installs the native toolchain with winget' {
	_win_pkg_stubs
	JB_UNAME_S=MINGW64_NT-10.0 run setup-system.sh -n -s deps
	assert_success
	assert_output --partial "installing packages from the native Windows toolchain (winget)"
	assert_output --partial "--add Microsoft.VisualStudio.Component.VC.Llvm.Clang"
	assert_output --partial "Microsoft.PowerShell"
}

# --yes reaches install-deps (#184): its Visual Studio modify would skip
# rather than raise a UAC prompt, and the dry run says so.
@test 'deps --yes hands --yes to install-deps: the modify never prompts' {
	_win_pkg_stubs
	JB_UNAME_S=MINGW64_NT-10.0 run setup-system.sh -y -n -s deps
	assert_success
	assert_output --partial "skipped under --yes: needs admin -- re-run from an admin PowerShell"
	JB_UNAME_S=MINGW64_NT-10.0 run setup-system.sh -n -s deps
	assert_output --partial "elevated, through a UAC prompt"
}

@test 'deps without pacman runs no second winget pass' {
	local d="${BATS_TEST_TMPDIR}/winpkg" bin
	mkdir -p "${d}"
	printf '#!/bin/bash\nexit 0\n' >"${d}/winget"
	chmod +x "${d}/winget"
	# No pacman anywhere on PATH -- arch keeps a real one in /usr/bin.
	bin="$(_bin_without pacman)"
	PATH="${d}:${PROJECT_ROOT}/src/just_bashit:${bin}" JB_UNAME_S=MINGW64_NT-10.0 \
		run setup-system.sh -n -s deps
	assert_success
	refute_output --partial "native Windows toolchain (winget)"
}

@test 'ssh step honours --key-name' {
	command -v ssh-keygen >/dev/null 2>&1 || skip "ssh-keygen not installed"
	run setup-system.sh -y -s ssh --key-name testkey
	assert_success
	assert [ -f "${HOME}/.ssh/testkey" ]
	assert [ -f "${HOME}/.ssh/testkey.pub" ]
}

@test 'ssh step tightens ~/.ssh permissions' {
	if [[ ${OSTYPE:-} == msys* || ${OSTYPE:-} == cygwin* ]]; then
		skip "ssh step is not designed for Windows yet: Unix mode bits \
(drwx------) do not map onto the Windows filesystem"
	fi
	command -v ssh-keygen >/dev/null 2>&1 || skip "ssh-keygen not installed"
	mkdir -p "${HOME}/.ssh"
	chmod 777 "${HOME}/.ssh"
	run setup-system.sh -y -s ssh
	assert_success
	assert_equal "$(ls -ld "${HOME}/.ssh" | cut -c1-10)" "drwx------"
}

# ---------------------------------------------------------------------------
# git step
# ---------------------------------------------------------------------------

@test 'git step sets the defaults' {
	command -v git >/dev/null 2>&1 || skip "git not installed"
	run setup-system.sh -s git </dev/null
	assert_success
	assert_equal "$(git config --global --get init.defaultBranch)" "main"
	assert_equal "$(git config --global --get pull.rebase)" "true"
	assert_equal "$(git config --global --get fetch.prune)" "true"
}

@test 'git step takes the identity from GIT_AUTHOR_NAME / GIT_AUTHOR_EMAIL' {
	command -v git >/dev/null 2>&1 || skip "git not installed"
	GIT_AUTHOR_NAME="Ada" GIT_AUTHOR_EMAIL="ada@example.com" \
		run setup-system.sh -s git </dev/null
	assert_success
	assert_equal "$(git config --global --get user.name)" "Ada"
	assert_equal "$(git config --global --get user.email)" "ada@example.com"
}

@test 'git step never overwrites an existing identity' {
	command -v git >/dev/null 2>&1 || skip "git not installed"
	git config --global user.email mine@example.com
	GIT_AUTHOR_EMAIL="other@example.com" run setup-system.sh -s git </dev/null
	assert_success
	assert_equal "$(git config --global --get user.email)" "mine@example.com"
}

# Not a terminal and nothing in the environment: say so, never guess. This is
# also the path every CI run takes, so it must not block on a read.
@test 'git step warns rather than guesses when it cannot ask' {
	command -v git >/dev/null 2>&1 || skip "git not installed"
	unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL
	run setup-system.sh -s git </dev/null
	assert_success
	assert_output --partial "user.email is not set — run: git config --global user.email"
	run git config --global --get user.email
	assert_failure
}

# The prompt needs a real terminal, which `script` supplies. util-linux's
# `-c` form; BSD script differs, so it is skipped there rather than faked.
@test 'git step asks for an unset identity at a terminal' {
	command -v git >/dev/null 2>&1 || skip "git not installed"
	script -qec true /dev/null >/dev/null 2>&1 || skip "no util-linux script"
	unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL
	run script -qec "setup-system.sh -s git" /dev/null \
		< <(printf 'Ada\nada@example.com\n')
	assert_success
	assert_equal "$(git config --global --get user.name)" "Ada"
	assert_equal "$(git config --global --get user.email)" "ada@example.com"
}

@test 'git step does not overwrite an existing value' {
	command -v git >/dev/null 2>&1 || skip "git not installed"
	git config --global pull.rebase false
	run setup-system.sh -s git </dev/null
	assert_success
	assert_equal "$(git config --global --get pull.rebase)" "false"
}

@test 'git step is idempotent' {
	command -v git >/dev/null 2>&1 || skip "git not installed"
	setup-system.sh -s git </dev/null >/dev/null
	run setup-system.sh -s git </dev/null
	assert_success
	assert_output --partial "0 default(s) set"
}

# ---------------------------------------------------------------------------
# deps step
# ---------------------------------------------------------------------------

# The fresh-machine case: run from a directory with no manifest, as from
# $HOME. It used to install nothing, which left a new box with no compiler.
# cmake is in every Unix manager's baseline, so it is the tell there. MSYS2's
# section is the bash host's tools only -- cmake comes from winget's -- so
# on Windows the tell is a package the msys2 section does carry.
@test 'deps step installs the baseline toolchain with no deps file' {
	local tell=cmake
	case ${OSTYPE:-} in
	msys* | cygwin*) tell=pkg-config ;;
	esac
	run setup-system.sh -n -s deps
	assert_success
	assert_output --partial "installing packages from the baseline toolchain"
	assert_output --partial "${tell}"
	assert_output --partial "deps:    ok (baseline toolchain)"
	refute_output --partial "skipped"
}

@test 'deps step delegates to install-deps' {
	_write_deps_toml bootstrap.toml
	run setup-system.sh -n -s deps
	assert_success
	assert_output --partial "installing packages from the baseline toolchain"
	assert_output --partial "installing packages from bootstrap.toml"
	assert_output --partial "curl"
	assert_output --partial "deps:    ok (baseline toolchain + bootstrap.toml)"
}

# Every manager install-deps can drive must have a baseline, or the fresh
# machine on that manager is back to installing nothing. The manager list is
# read from install-deps' own dispatch, so adding a manager there without a
# baseline here fails this test rather than needing someone to remember.
@test 'baseline covers every package manager install-deps supports' {
	local src="${BATS_TEST_DIRNAME}/../src/just_bashit"
	local managers baseline m pkgs
	managers=$(sed -n '/^_do_install()/,/^}/p' "${src}/install-deps.sh" |
		sed -n 's/^\t\([a-z0-9]*\))$/\1/p')
	# A parser that finds nothing would pass the loop below vacuously.
	[ "$(wc -w <<<"${managers}")" -ge 7 ]

	baseline=$(sed -n "/^read -r -d '' _BASELINE_TOML/,/^EOF/p" \
		"${src}/setup-system.sh" | sed '1d;$d' | sed 's/^\t//')
	[ -n "${baseline}" ]

	# shellcheck source=/dev/null
	source "${src}/toml.sh"
	for m in ${managers}; do
		pkgs=$(toml_get_array baseline "${m}" packages <<<"${baseline}")
		[ -n "${pkgs}" ] || {
			echo "no [baseline.${m}] packages in setup-system.sh" >&2
			return 1
		}
	done
}

# The legacy names are no longer read (#30). setup-system looks for the
# manifest twice -- for [tools.setup-system].steps when no -s is given, and
# in the deps step -- and each refuses a legacy file rather than quietly
# installing the baseline alone.
@test 'deps step refuses a legacy jb.toml, naming the rename' {
	_write_deps_toml jb.toml
	run setup-system.sh -n -s deps
	assert_failure 1
	assert_output --partial 'error: jb.toml is no longer read, rename it: git mv jb.toml bootstrap.toml'
	refute_output --partial 'deps:    ok'
}

@test 'step resolution refuses a legacy jb-deps.toml, naming the rename' {
	_write_deps_toml jb-deps.toml
	run setup-system.sh -n
	assert_failure 1
	assert_output 'error: jb-deps.toml is no longer read, rename it: git mv jb-deps.toml bootstrap.toml'
}

# ---------------------------------------------------------------------------
# ssh permissions
#
# The case these cover is a ~/.ssh that arrived from somewhere unable to
# carry POSIX modes -- a Windows filesystem under WSL, a FAT stick, a zip, a
# git checkout. rsync -a and tar preserve modes, so a Linux-to-Linux copy
# needs none of this; these are the crossings where no copy command helps.
# ---------------------------------------------------------------------------

# `stat -c` is GNU; BSD stat (macOS) wants -f '%Lp'. Both are tried rather
# than branching on OSTYPE, which would guess where it can measure.
_mode() {
	stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"
}

# Skip where the filesystem does not honour chmod at all -- MSYS2 on NTFS
# reports what it likes. Probing beats naming platforms: it skips exactly
# where the assertion is meaningless, and nowhere else.
_require_modes() {
	local probe="${BATS_TEST_TMPDIR}/mode-probe"
	: >"${probe}"
	chmod 0600 "${probe}" 2>/dev/null || skip "chmod unavailable"
	[[ "$(_mode "${probe}")" == "600" ]] || skip "filesystem ignores chmod"
}

# A private key is identified by its PEM header, so the fixture needs one.
_write_key() {
	{
		echo '-----BEGIN OPENSSH PRIVATE KEY-----'
		echo 'b3BlbnNzaA=='
		echo '-----END OPENSSH PRIVATE KEY-----'
	} >"$1"
}

@test 'ssh step strips group and other from a world-readable private key' {
	_require_modes
	mkdir -p "${HOME}/.ssh"
	_write_key "${HOME}/.ssh/id_ed25519"
	touch "${HOME}/.ssh/id_ed25519.pub"
	chmod 0777 "${HOME}/.ssh/id_ed25519"
	run setup-system.sh -s ssh
	assert_success
	assert_equal "$(_mode "${HOME}/.ssh/id_ed25519")" "700"
}

@test 'ssh step hardens a key that has no matching .pub' {
	# Name-based detection would miss this one; the PEM header does not.
	_require_modes
	mkdir -p "${HOME}/.ssh"
	_write_key "${HOME}/.ssh/some-odd-name"
	touch "${HOME}/.ssh/other.pub" "${HOME}/.ssh/other"
	chmod 0644 "${HOME}/.ssh/some-odd-name"
	run setup-system.sh -s ssh
	assert_success
	assert_equal "$(_mode "${HOME}/.ssh/some-odd-name")" "600"
}

@test 'ssh step hardens config and authorized_keys' {
	_require_modes
	mkdir -p "${HOME}/.ssh"
	touch "${HOME}/.ssh/id_ed25519" "${HOME}/.ssh/id_ed25519.pub"
	printf 'Host x\n' >"${HOME}/.ssh/config"
	printf 'ssh-ed25519 AAAA\n' >"${HOME}/.ssh/authorized_keys"
	chmod 0666 "${HOME}/.ssh/config" "${HOME}/.ssh/authorized_keys"
	run setup-system.sh -s ssh
	assert_success
	assert_equal "$(_mode "${HOME}/.ssh/config")" "600"
	assert_equal "$(_mode "${HOME}/.ssh/authorized_keys")" "600"
}

@test 'ssh step only tightens: a 0400 key keeps 0400' {
	# A literal `chmod 600` would hand this key owner-write it did not ask
	# for. go-rwx leaves the owner bits alone.
	_require_modes
	mkdir -p "${HOME}/.ssh"
	_write_key "${HOME}/.ssh/id_ed25519"
	touch "${HOME}/.ssh/id_ed25519.pub"
	chmod 0400 "${HOME}/.ssh/id_ed25519"
	run setup-system.sh -s ssh
	assert_success
	assert_equal "$(_mode "${HOME}/.ssh/id_ed25519")" "400"
}

@test 'ssh step leaves a .pub file alone' {
	_require_modes
	mkdir -p "${HOME}/.ssh"
	touch "${HOME}/.ssh/id_ed25519" "${HOME}/.ssh/id_ed25519.pub"
	chmod 0644 "${HOME}/.ssh/id_ed25519.pub"
	run setup-system.sh -s ssh
	assert_success
	assert_equal "$(_mode "${HOME}/.ssh/id_ed25519.pub")" "644"
}

@test 'ssh step does not touch a file that is neither a key nor named' {
	# known_hosts is not secret and not a key; rewriting it would be churn.
	_require_modes
	mkdir -p "${HOME}/.ssh"
	touch "${HOME}/.ssh/id_ed25519" "${HOME}/.ssh/id_ed25519.pub"
	printf 'host ssh-ed25519 AAAA\n' >"${HOME}/.ssh/known_hosts"
	chmod 0644 "${HOME}/.ssh/known_hosts"
	run setup-system.sh -s ssh
	assert_success
	assert_equal "$(_mode "${HOME}/.ssh/known_hosts")" "644"
}

@test 'ssh step hardens a subdirectory' {
	_require_modes
	mkdir -p "${HOME}/.ssh/sockets"
	touch "${HOME}/.ssh/id_ed25519" "${HOME}/.ssh/id_ed25519.pub"
	chmod 0777 "${HOME}/.ssh/sockets"
	run setup-system.sh -s ssh
	assert_success
	assert_equal "$(_mode "${HOME}/.ssh/sockets")" "700"
}

@test 'ssh step hardening is idempotent' {
	_require_modes
	mkdir -p "${HOME}/.ssh"
	_write_key "${HOME}/.ssh/id_ed25519"
	touch "${HOME}/.ssh/id_ed25519.pub"
	chmod 0777 "${HOME}/.ssh/id_ed25519"
	run setup-system.sh -s ssh
	assert_success
	local first
	first="$(_mode "${HOME}/.ssh/id_ed25519")"
	run setup-system.sh -s ssh
	assert_success
	assert_equal "$(_mode "${HOME}/.ssh/id_ed25519")" "${first}"
}

@test 'ssh step changes no mode on disk during a dry run' {
	_require_modes
	mkdir -p "${HOME}/.ssh"
	_write_key "${HOME}/.ssh/id_ed25519"
	touch "${HOME}/.ssh/id_ed25519.pub"
	chmod 0777 "${HOME}/.ssh/id_ed25519"
	run setup-system.sh -n -s ssh
	assert_success
	assert_equal "$(_mode "${HOME}/.ssh/id_ed25519")" "777"
}

# ---------------------------------------------------------------------------
# pwsh step
#
# Every case pins the platform with JB_UNAME_S/JB_UNAME_M, and the
# interpreter with JB_PWSH, rather than by editing PATH. PATH cannot do
# either job: /bin is a symlink to /usr/bin on Debian, so a command hidden
# from one is still found through the other, and a test that "passed" that
# way would pass with the step deleted.
#
# JB_PWSH matters beyond that: GitHub's macOS and Windows images ship pwsh,
# so on those runners the step would take its "already installed" path and
# the install would never be exercised at all.
#
# All of them are dry runs. The real step writes to /opt and /usr/bin, which
# is not something a test suite may do to the machine running it.
# ---------------------------------------------------------------------------

# The pinned version, read from the script rather than restated here: a test
# carrying its own copy would keep passing after a bump that touched only the
# URL, which is the drift worth catching.
_ps_ver() {
	sed -n 's/^_PS_VER="\(.*\)"$/\1/p' \
		"${PROJECT_ROOT}/src/just_bashit/setup-system.sh"
}

@test 'pwsh step derives the x64 tarball on x86_64' {
	local ver
	ver="$(_ps_ver)"
	assert [ -n "${ver}" ]
	run env JB_PWSH=no-pwsh-here JB_UNAME_S=Linux JB_UNAME_M=x86_64 setup-system.sh -n -s pwsh
	assert_success
	assert_output --partial "powershell-${ver}-linux-x64.tar.gz"
	assert_output --partial "/releases/download/v${ver}/"
}

@test 'pwsh step derives the arm64 tarball on aarch64' {
	run env JB_PWSH=no-pwsh-here JB_UNAME_S=Linux JB_UNAME_M=aarch64 setup-system.sh -n -s pwsh
	assert_success
	assert_output --partial "linux-arm64.tar.gz"
	refute_output --partial "linux-x64.tar.gz"
}

@test 'pwsh step derives the arm64 tarball when uname says arm64' {
	run env JB_PWSH=no-pwsh-here JB_UNAME_S=Linux JB_UNAME_M=arm64 setup-system.sh -n -s pwsh
	assert_success
	assert_output --partial "linux-arm64.tar.gz"
}

@test 'pwsh step derives the arm32 tarball on armv7l' {
	run env JB_PWSH=no-pwsh-here JB_UNAME_S=Linux JB_UNAME_M=armv7l setup-system.sh -n -s pwsh
	assert_success
	assert_output --partial "linux-arm32.tar.gz"
}

@test 'pwsh step downloads nothing for an architecture with no build' {
	run env JB_PWSH=no-pwsh-here JB_UNAME_S=Linux JB_UNAME_M=riscv64 setup-system.sh -n -s pwsh
	assert_success
	assert_output --partial "no PowerShell build for riscv64"
	assert_output --partial "pwsh:    skipped"
	refute_output --partial "releases/download"
}

@test 'pwsh step links the unpacked tree onto PATH' {
	run env JB_PWSH=no-pwsh-here JB_UNAME_S=Linux JB_UNAME_M=x86_64 setup-system.sh -n -s pwsh
	assert_success
	assert_output --partial "/opt/microsoft/powershell/7"
	# -f, not a bare ln: re-running the step is how an upgrade lands, and a
	# second ln over the existing link is an error rather than a no-op.
	assert_output --regexp "ln -sf .*/pwsh /usr/bin/pwsh"
}

@test 'pwsh step never fetches a linux tarball on macOS' {
	run env JB_PWSH=no-pwsh-here JB_UNAME_S=Darwin JB_UNAME_M=arm64 setup-system.sh -n -s pwsh
	assert_success
	refute_output --partial "linux-arm64.tar.gz"
}

# Homebrew's powershell cask is gone; the step takes Microsoft's macOS
# tarball at the same pin, linked where System Integrity Protection allows.
@test 'pwsh step installs the pinned osx tarball on macOS' {
	run env JB_PWSH=no-pwsh-here JB_UNAME_S=Darwin JB_UNAME_M=arm64 setup-system.sh -n -s pwsh
	assert_success
	assert_output --regexp "releases/download/v[0-9.]+/powershell-[0-9.]+-osx-arm64\.tar\.gz"
	assert_output --regexp "ln -sf .*/pwsh /usr/local/bin/pwsh"
	refute_output --partial "brew install"
}

# A real install on macOS: the link lands in a directory the run's PATH
# lacks (/usr/local/bin, over ssh), and the analyzer install right after
# must still find pwsh by name.
@test 'pwsh step on macOS installs, then finds what it linked' {
	local t="${BATS_TEST_TMPDIR}/pw" stubs="${BATS_TEST_TMPDIR}/pw/stubs"
	mkdir -p "${t}/tree" "${stubs}" "${t}/linkdir"
	cat >"${t}/tree/pwsh" <<-EOF
		#!/bin/bash
		case "\$*" in
		*Get-Module*) exit 1 ;;
		*Install-Module*) echo "installed analyzer" >>"${t}/calls" ;;
		esac
	EOF
	chmod +x "${t}/tree/pwsh"
	tar czf "${t}/pwsh.tar.gz" -C "${t}/tree" pwsh
	cat >"${stubs}/curl" <<-EOF
		#!/bin/bash
		while [[ \$# -gt 0 ]]; do [[ \$1 == -o ]] && { cp "${t}/pwsh.tar.gz" "\$2"; shift; }; shift; done
	EOF
	printf '#!/bin/bash\nexec "$@"\n' >"${stubs}/sudo"
	chmod +x "${stubs}"/*
	# A name no machine has, so a pwsh already on this host (/usr/bin/pwsh
	# on a dev box) cannot answer: the link's directory is the only way.
	PATH="${stubs}:${PATH}" JB_UNAME_S=Darwin JB_UNAME_M=arm64 \
		JB_PWSH=jb-test-pwsh JB_PWSH_DIR="${t}/install" \
		JB_PWSH_LINK_OSX="${t}/linkdir/jb-test-pwsh" \
		run setup-system.sh -s pwsh
	assert_success
	assert_output --partial "pwsh:    ok"
	run cat "${t}/calls"
	assert_output "installed analyzer"
}

# Over `ssh mac cmd` the link's directory is off PATH: a re-run must still
# find the pwsh installed there, not install it again.
@test 'pwsh step on macOS finds an earlier install off PATH' {
	local t="${BATS_TEST_TMPDIR}/pw2"
	mkdir -p "${t}/linkdir"
	printf '#!/bin/bash\nexit 0\n' >"${t}/linkdir/jb-test-pwsh"
	chmod +x "${t}/linkdir/jb-test-pwsh"
	JB_UNAME_S=Darwin JB_UNAME_M=arm64 JB_PWSH=jb-test-pwsh \
		JB_PWSH_LINK_OSX="${t}/linkdir/jb-test-pwsh" \
		run setup-system.sh -n -s pwsh
	assert_success
	assert_output --partial "pwsh already installed"
	refute_output --partial "releases/download"
}

# gh step ---------------------------------------------------------------
# A release fixture laid out as GitHub's archive is. The curl stub copies it
# instead of downloading: it reads the fixture directory from GH_FIXTURE.
# GH_DIGEST is the archive's own digest, handed to the step as JB_GH_SHA256
# (the suite's override of the pinned one). JB_GH names a command that does not exist, so
# the step does not see a real gh on this machine.
_gh_fixture() { # fixture dir, digest (empty = the real one)
	local t="$1" digest="$2" stubs="$1/stubs"
	mkdir -p "${t}/tree/gh_2.106.1_linux_amd64/bin" "${stubs}"
	printf '#!/bin/bash\necho "gh version 2.106.1 (fixture)"\n' \
		>"${t}/tree/gh_2.106.1_linux_amd64/bin/gh"
	chmod +x "${t}/tree/gh_2.106.1_linux_amd64/bin/gh"
	tar czf "${t}/gh.tar.gz" -C "${t}/tree" gh_2.106.1_linux_amd64
	[[ -n ${digest} ]] || digest="$(sha256sum "${t}/gh.tar.gz" | cut -d' ' -f1)"
	GH_DIGEST="${digest}"
	# A tar that notes it ran, so a test can prove nothing was unpacked.
	printf '#!/bin/bash\n: >"%s/tar-ran"\nexec "%s" "$@"\n' "${t}" \
		"$(command -v tar)" >"${stubs}/tar"
	chmod +x "${stubs}/tar"
	cat >"${stubs}/curl" <<'EOF'
#!/bin/bash
out=""
for a in "$@"; do
	[[ ${prev:-} == -o ]] && out=$a
	prev=$a
done
cp "${GH_FIXTURE}/gh.tar.gz" "${out}"
EOF
	chmod +x "${stubs}/curl"
}

@test 'gh step installs the pinned release once its digest matches the pin' {
	local t="${BATS_TEST_TMPDIR}/gh"
	_gh_fixture "${t}" ""
	run env PATH="${t}/stubs:${PATH}" GH_FIXTURE="${t}" JB_GH=jb-test-gh \
		JB_GH_BASE=http://fixture.invalid/gh JB_GH_SHA256="${GH_DIGEST}" \
		JB_UNAME_S=Linux JB_UNAME_M=x86_64 JB_GH_DIR="${t}/bin" \
		setup-system.sh -s gh
	assert_success
	assert_output --partial "gh:      ok (2.106.1, ${t}/bin/gh)"
	assert_output --partial "using JB_GH_SHA256 instead of the pinned digest"
	run "${t}/bin/gh" --version
	assert_output --partial "fixture"
}

# A wrong pin must refuse BEFORE unpacking: the tar stub records that it ran.
@test 'gh step refuses an archive that does not match the pin, unpacking nothing' {
	local t="${BATS_TEST_TMPDIR}/gh-bad"
	_gh_fixture "${t}" ""
	run env PATH="${t}/stubs:${PATH}" GH_FIXTURE="${t}" JB_GH=jb-test-gh \
		JB_GH_BASE=http://fixture.invalid/gh \
		JB_GH_SHA256=0000000000000000000000000000000000000000000000000000000000000000 \
		JB_UNAME_S=Linux JB_UNAME_M=x86_64 JB_GH_DIR="${t}/bin" \
		setup-system.sh -s gh
	assert_success
	assert_output --partial "does not match the pinned SHA-256"
	assert_output --partial "gh:      failed"
	assert [ ! -e "${t}/bin/gh" ]
	assert [ ! -e "${t}/tar-ran" ]
}

# JB_GH_SHA256 is honored only for a non-default JB_GH_BASE: against GitHub's
# own release URL (unset, or set to it) a matching override is ignored, and
# the embedded digest refuses the fixture.
@test 'gh step ignores JB_GH_SHA256 when downloading from the real release' {
	local t="${BATS_TEST_TMPDIR}/gh-real" base
	_gh_fixture "${t}" ""
	for base in "" "https://github.com/cli/cli/releases/download"; do
		run env PATH="${t}/stubs:${PATH}" GH_FIXTURE="${t}" JB_GH=jb-test-gh \
			${base:+JB_GH_BASE="${base}"} JB_GH_SHA256="${GH_DIGEST}" \
			JB_UNAME_S=Linux JB_UNAME_M=x86_64 JB_GH_DIR="${t}/bin${#base}" \
			setup-system.sh -s gh
		assert_success
		assert_output --partial "does not match the pinned SHA-256"
		refute_output --partial "using JB_GH_SHA256"
		assert [ ! -e "${t}/bin${#base}/gh" ]
		assert [ ! -e "${t}/tar-ran" ]
	done
}

# The digests embedded in the script are the ones consulted: with no
# override, a fixture archive (whose bytes are not GitHub's) is refused.
@test 'gh step checks the digest written in the script, not one it fetched' {
	local t="${BATS_TEST_TMPDIR}/gh-pin"
	_gh_fixture "${t}" ""
	run env PATH="${t}/stubs:${PATH}" GH_FIXTURE="${t}" JB_GH=jb-test-gh \
		JB_UNAME_S=Linux JB_UNAME_M=x86_64 JB_GH_DIR="${t}/bin" \
		setup-system.sh -s gh
	assert_success
	assert_output --partial "does not match the pinned SHA-256"
	assert_output --partial "want '1bbab1a7006c882dcfb729ea48dd592958b0a681b38da26692018f941955266d'"
	assert [ ! -e "${t}/tar-ran" ]
}

@test 'gh step downloads nothing on a dry run' {
	run env JB_GH=jb-test-gh JB_UNAME_S=Linux JB_UNAME_M=arm64 \
		JB_GH_DIR="${BATS_TEST_TMPDIR}/gh-dry" setup-system.sh -n -s gh
	assert_success
	assert_output --partial "would download"
	assert_output --partial "gh_2.106.1_linux_arm64.tar.gz"
	assert_output --partial "gh:      ok (dry run: would install 2.106.1 to ${BATS_TEST_TMPDIR}/gh-dry)"
	assert [ ! -e "${BATS_TEST_TMPDIR}/gh-dry" ]
}

# A gh already on PATH is left alone: a distro package or a hand install
# keeps its place, and nothing is downloaded over it.
@test 'gh step leaves an installed gh alone' {
	run env JB_GH=sh JB_UNAME_S=Linux JB_UNAME_M=x86_64 setup-system.sh -n -s gh
	assert_success
	assert_output --partial "gh:      ok (already installed"
	refute_output --partial "would download"
}

@test 'gh step skips a platform without a GitHub release' {
	run env JB_GH=jb-test-gh JB_UNAME_S=FreeBSD JB_UNAME_M=amd64 \
		setup-system.sh -n -s gh
	assert_success
	assert_output --partial "gh:      skipped (no release for FreeBSD"
	refute_output --partial "would download"
}

@test 'pwsh step skips a platform it cannot provision' {
	run env JB_PWSH=no-pwsh-here JB_UNAME_S=MINGW64_NT-10.0 \
		JB_UNAME_M=x86_64 setup-system.sh -n -s pwsh
	assert_success
	assert_output --partial "pwsh:    skipped"
	refute_output --partial "releases/download"
}

@test 'pwsh step installs PSScriptAnalyzer for the current user only' {
	run env JB_PWSH=no-pwsh-here JB_UNAME_S=Linux JB_UNAME_M=x86_64 setup-system.sh -n -s pwsh
	assert_success
	assert_output --partial "Install-Module PSScriptAnalyzer -Scope CurrentUser -Force"
}

@test 'pwsh step downloads nothing during a dry run' {
	# TMPDIR is where the tarball would land, pointed somewhere this test
	# can inspect — otherwise "no file appeared" proves nothing.
	run env TMPDIR="${BATS_TEST_TMPDIR}" JB_PWSH=no-pwsh-here JB_UNAME_S=Linux JB_UNAME_M=x86_64 \
		setup-system.sh -n -s pwsh
	assert_success
	assert_output --partial "${BATS_TEST_TMPDIR}/powershell-$(_ps_ver)-linux-x64.tar.gz"
	assert [ ! -e "${BATS_TEST_TMPDIR}/powershell-$(_ps_ver)-linux-x64.tar.gz" ]
}

# A stub standing in for an interpreter that is already on the machine.
# EXIT decides what its PSScriptAnalyzer probe answers; STARTS (default 0)
# what its `-Command 'exit 0'` start probe answers, so a stub can be on PATH
# and still not run -- the tarball's pwsh without ICU.
_pwsh_stub() {
	local path="${BATS_TEST_TMPDIR}/pwsh-stub" exit_code="$1" starts="${2:-0}"
	cat >"${path}" <<-EOF
		#!/usr/bin/env bash
		[ "\${*: -1}" = "exit 0" ] && exit ${starts}
		[ "\$1" = "--version" ] && { echo "PowerShell 7.9.9"; exit 0; }
		exit ${exit_code}
	EOF
	chmod +x "${path}"
	printf '%s\n' "${path}"
}

@test 'pwsh step installs nothing when an interpreter is already there' {
	local stub
	stub="$(_pwsh_stub 0)"
	run env JB_PWSH="${stub}" JB_UNAME_S=Linux JB_UNAME_M=x86_64 \
		setup-system.sh -n -s pwsh
	assert_success
	assert_output --partial "pwsh already installed (PowerShell 7.9.9)"
	assert_output --partial "PSScriptAnalyzer already installed"
	refute_output --partial "releases/download"
	assert_output --partial "pwsh:    ok"
}

@test 'pwsh step adds the module to an interpreter that lacks it' {
	local stub
	stub="$(_pwsh_stub 1)"
	run env JB_PWSH="${stub}" JB_UNAME_S=Linux JB_UNAME_M=x86_64 \
		setup-system.sh -n -s pwsh
	assert_success
	refute_output --partial "releases/download"
	assert_output --partial "Install-Module PSScriptAnalyzer -Scope CurrentUser -Force"
}

# The tarball's pwsh on a box without ICU: on PATH, and aborting before it
# parses an argument. It was reported "already installed (ok)", and the
# PSScriptAnalyzer install that followed could never succeed.
@test 'pwsh step reports an interpreter that does not start as failed' {
	local stub
	stub="$(_pwsh_stub 0 1)"
	run env JB_PWSH="${stub}" JB_UNAME_S=Linux JB_UNAME_M=x86_64 \
		setup-system.sh -n -s pwsh
	assert_success
	assert_output --partial "pwsh:    failed (does not start)"
	refute_output --partial "pwsh already installed"
	refute_output --partial "pwsh:    ok"
}

@test 'pwsh step installs the ICU runtime on Linux' {
	run env JB_PWSH=no-pwsh-here JB_UNAME_S=Linux JB_UNAME_M=x86_64 \
		setup-system.sh -n -s pwsh
	assert_success
	assert_output --partial "installing packages from the PowerShell runtime (ICU)"
}

# The apt name carries ICU's soname, so it must be derived, never typed.
# Read from apt's lists the same way the step does, so this follows the host.
@test 'pwsh step names the versioned ICU package apt actually has' {
	command -v apt-cache >/dev/null 2>&1 || skip "no apt-cache on this host"
	local want
	want="$(apt-cache pkgnames libicu | grep -E '^libicu[0-9]+$' | sort -V | tail -n 1)"
	[ -n "${want}" ] || skip "apt's lists hold no libicu (never updated?)"
	run env JB_PWSH=no-pwsh-here JB_UNAME_S=Linux JB_UNAME_M=x86_64 \
		setup-system.sh -n -s pwsh
	assert_success
	assert_output --regexp "install .*${want}"
}

@test 'pwsh step installs no ICU on macOS, whose pwsh uses the system ICU' {
	run env JB_PWSH=no-pwsh-here JB_UNAME_S=Darwin JB_UNAME_M=arm64 \
		setup-system.sh -n -s pwsh
	assert_success
	refute_output --partial "(ICU)"
}

# ---------------------------------------------------------------------------
# The step list is declared in four places — the array, the string, --help
# and the docs table. These two keep them from drifting apart; the array and
# the string are already covered by every step running above.
# ---------------------------------------------------------------------------

# The steps this build actually knows, taken from the error the validator
# prints rather than restated here.
_known_steps() {
	setup-system.sh -n -s bogus 2>&1 | sed -n 's/.*known steps: //p'
}

@test 'every known step is described in --help' {
	local steps help_out step
	steps="$(_known_steps)"
	assert [ -n "${steps}" ]
	help_out="$(setup-system.sh --help)"
	for step in ${steps}; do
		echo "${help_out}" | grep -qE "^  ${step}[[:space:]]+[A-Z]" ||
			fail "step '${step}' has no entry in the --help step list"
	done
}

@test 'every known step is in the docs steps table' {
	local steps step
	steps="$(_known_steps)"
	assert [ -n "${steps}" ]
	for step in ${steps}; do
		grep -qE "^\| \`${step}\`" \
			"${PROJECT_ROOT}/docs/setup-system.md" ||
			fail "step '${step}' has no row in docs/setup-system.md"
	done
}

# ---------------------------------------------------------------------------
# sshd — driven entirely through stubs. CI has no Windows desktop to raise a
# UAC prompt on, so the Windows side is faked the way ssh-to-windows.bats
# fakes it. The stub records powershell.exe's argv and the run.ps1 the step
# wrote, so a test reads what Windows would have run rather than assuming it.
# ---------------------------------------------------------------------------
_sshd_stubs() {
	STUBS="${BATS_TEST_TMPDIR}/stubs"
	WINTEMP="${BATS_TEST_TMPDIR}/wintemp"
	CALLS="${BATS_TEST_TMPDIR}/elevated.txt"
	mkdir -p "${STUBS}" "${WINTEMP}"
	export STUBS WINTEMP CALLS

	echo "Linux version 5.15.0-microsoft-standard-WSL2" >"${BATS_TEST_TMPDIR}/proc-version"
	export JB_PROC_VERSION="${BATS_TEST_TMPDIR}/proc-version"
	# Pinned, so the windows runner's own MSYS uname does not decide which
	# platform a test exercises.
	export JB_UNAME_S=Linux

	cat >"${STUBS}/cmd.exe" <<-'EOF'
		#!/bin/bash
		case "$*" in
		*USERNAME*) printf 'tester\r\n' ;;
		*COMPUTERNAME*) printf 'TESTHOST\r\n' ;;
		*) printf 'C:\\Users\\tester\\AppData\\Local\\Temp\r\n' ;;
		esac
	EOF
	# No admin ssh channel by default, so these tests exercise the UAC path;
	# _admin_channel_stub turns one on. Never the real ssh or ip route.
	printf '#!/bin/bash\nexit 255\n' >"${STUBS}/ssh"
	export JB_WIN_HOST=192.0.2.1
	# Not elevated by default either (CI's Windows runners are); the
	# elevated tests set it to 1. Never the real token check (#184).
	export JB_WIN_ELEVATED=0
	cat >"${STUBS}/wslpath" <<-EOF
		#!/bin/bash
		p="\${2//\\\\//}"
		printf '%s\n' "${WINTEMP}\${p#C:/Users/tester/AppData/Local/Temp}"
	EOF
	# Records its argv and the elevated body, then plays the elevated
	# script: writes its log (STUB_LOG, else a success line) and exits with
	# STUB_RC. STUB_NOLOG plays a declined UAC prompt, where the elevated
	# process never starts.
	cat >"${STUBS}/powershell.exe" <<-EOF
		#!/bin/bash
		printf '%s\n' "\$@" >"${CALLS}.argv"
		cp "${WINTEMP}/jb-windows-sshd/run.ps1" "${CALLS}"
		if [ -z "\${STUB_NOLOG:-}" ]; then
			printf '%s\r\n' "\${STUB_LOG:-  ok    sshd running}" >"${WINTEMP}/jb-windows-sshd/log.txt"
		fi
		exit "\${STUB_RC:-0}"
	EOF
	# gh signed in as nobody: the user must come from --github-user.
	printf '#!/bin/bash\nexit 1\n' >"${STUBS}/gh"
	chmod +x "${STUBS}"/*
	PATH="${STUBS}:${PATH}"
}

@test 'sshd: -s sshd selects the opt-in step' {
	_sshd_stubs
	run setup-system.sh -n -s sshd --github-user octocat
	assert_success
	assert_output --partial "sshd —"
}

@test 'sshd: skipped, not failed, off Windows' {
	_sshd_stubs
	echo "Linux version 6.8.0-generic" >"${JB_PROC_VERSION}"
	run setup-system.sh -s sshd --github-user octocat
	assert_success
	assert_output --partial "sshd:    skipped (not Windows)"
	assert [ ! -e "${CALLS}" ]
}

@test 'sshd: runs on native Windows (MSYS2), translating paths with cygpath' {
	_sshd_stubs
	echo "MINGW64_NT-10.0-26100 3.5.4" >"${JB_PROC_VERSION}"
	# No wslpath on native Windows: the step must not need it.
	mv "${STUBS}/wslpath" "${STUBS}/cygpath"
	JB_UNAME_S=MINGW64_NT-10.0-26100 run setup-system.sh -s sshd --github-user octocat
	assert_success
	assert_output --partial "sshd:    ok (keys from github.com/octocat.keys)"
	assert [ -r "${WINTEMP}/jb-windows-sshd/windows-sshd.ps1" ]
}

@test 'sshd: skipped with no GitHub user to take keys from' {
	_sshd_stubs
	run setup-system.sh -s sshd
	assert_success
	assert_output --partial "sshd:    skipped (no GitHub user)"
	assert [ ! -e "${CALLS}" ]
}

@test 'sshd: a user name that could carry a quote is refused' {
	_sshd_stubs
	run setup-system.sh -s sshd --github-user "x';Remove-Item C:\\"
	assert_success
	assert_output --partial "sshd:    failed (bad --github-user)"
	assert [ ! -e "${CALLS}" ]
}

@test 'sshd: an address list that could carry a quote is refused' {
	_sshd_stubs
	run setup-system.sh -s sshd --github-user octocat --sshd-allow "1.2.3.4'"
	assert_success
	assert_output --partial "sshd:    failed (bad --sshd-allow)"
}

@test 'sshd: dry run shows the elevated call and elevates nothing' {
	_sshd_stubs
	run setup-system.sh -n -s sshd --github-user octocat --sshd-allow 100.64.0.0/10,fd7a:115c:a1e0::/48
	assert_success
	assert_output --partial "-GitHubUser 'octocat'"
	assert_output --partial "-RemoteAddress '100.64.0.0/10','fd7a:115c:a1e0::/48'"
	assert_output --partial "sshd:    ok (dry run)"
	assert [ ! -e "${CALLS}" ]
	assert [ ! -e "${WINTEMP}/jb-windows-sshd" ]
}

@test 'sshd: runs the script elevated with the pwsh pin, relays its log' {
	_sshd_stubs
	run setup-system.sh -s sshd --github-user octocat --sshd-allow 100.64.0.0/10
	assert_success
	assert_output --partial "sshd running"
	assert_output --partial "sshd:    ok (keys from github.com/octocat.keys)"
	assert [ -r "${WINTEMP}/jb-windows-sshd/windows-sshd.ps1" ]
	# The pin is setup-system's own, so the two platforms cannot drift.
	pin=$(sed -n 's/^_PS_VER="\(.*\)"$/\1/p' "${PROJECT_ROOT}/src/just_bashit/setup-system.sh")
	run cat "${CALLS}"
	assert_output --partial "'windows-sshd.ps1') -GitHubUser 'octocat' -PwshVersion '${pin}' -RemoteAddress '100.64.0.0/10'"
	# powershell.exe gets one script path and no command string to quote.
	run cat "${CALLS}.argv"
	assert_output "-NoProfile
-ExecutionPolicy
Bypass
-File
C:\\Users\\tester\\AppData\\Local\\Temp\\jb-windows-sshd\\launch.ps1"
}

@test 'sshd: the PowerShell it writes parses, with the address list an array' {
	command -v pwsh >/dev/null 2>&1 || skip "pwsh not installed (setup-system -s pwsh)"
	_sshd_stubs
	run setup-system.sh -s sshd --github-user octocat --sshd-allow 100.64.0.0/10,fd7a:115c:a1e0::/48
	assert_success
	local d="${WINTEMP}/jb-windows-sshd" f
	for f in run.ps1 launch.ps1; do
		command -v cygpath >/dev/null 2>&1 && f="$(cygpath -w "${d}/${f}")" || f="${d}/${f}"
		run pwsh -NoProfile -Command "\$e = \$null; [void][System.Management.Automation.Language.Parser]::ParseFile('${f}', [ref]\$null, [ref]\$e); \$e.Count"
		assert_output "0"
	done
	# The value bound to -RemoteAddress is a two-element array literal.
	f="${d}/run.ps1"
	command -v cygpath >/dev/null 2>&1 && f="$(cygpath -w "${f}")"
	run pwsh -NoProfile -Command "\$a = [System.Management.Automation.Language.Parser]::ParseFile('${f}', [ref]\$null, [ref]\$null); \$c = \$a.FindAll({ \$args[0] -is [System.Management.Automation.Language.CommandAst] }, \$true) | Where-Object { \$_.CommandElements.Extent.Text -contains '-RemoteAddress' }; \$i = [array]::IndexOf([string[]]\$c.CommandElements.Extent.Text, '-RemoteAddress'); \$c.CommandElements[\$i + 1].Elements.Value -join '|'"
	assert_output "100.64.0.0/10|fd7a:115c:a1e0::/48"
}

# The stubbed powershell.exe above never runs launch.ps1, so it cannot see
# what launch.ps1 does with a declined prompt. This runs the real file under
# pwsh with Start-Process replaced: declined must exit non-zero, and an
# elevated run's exit code must come back unchanged.
@test 'sshd: launch.ps1 fails on a declined UAC prompt and relays the exit code' {
	command -v pwsh >/dev/null 2>&1 || skip "pwsh not installed (setup-system -s pwsh)"
	_sshd_stubs
	run setup-system.sh -s sshd --github-user octocat
	assert_success
	local f="${WINTEMP}/jb-windows-sshd/launch.ps1"
	command -v cygpath >/dev/null 2>&1 && f="$(cygpath -w "${f}")"
	run pwsh -NoProfile -Command "function Start-Process { Write-Error 'The operation was canceled by the user.' }; & '${f}'; exit \$LASTEXITCODE"
	assert_failure
	run pwsh -NoProfile -Command "function Start-Process { [pscustomobject]@{ ExitCode = 3 } | Add-Member -PassThru ScriptMethod WaitForExit { } }; & '${f}'; exit \$LASTEXITCODE"
	assert_equal "${status}" 3
}

@test 'sshd: a declined UAC prompt reports failure, not success' {
	_sshd_stubs
	STUB_RC=1 STUB_NOLOG=1 run setup-system.sh -s sshd --github-user octocat
	assert_success
	assert_output --partial "was the UAC prompt declined?"
	assert_output --partial "sshd:    failed (not elevated)"
}

@test 'sshd: a failing elevated script reports failure' {
	_sshd_stubs
	STUB_RC=1 run setup-system.sh -s sshd --github-user octocat
	assert_success
	assert_output --partial "sshd:    failed (see the log above)"
}

@test 'sshd: finds powershell.exe under the C: mount when PATH lacks it' {
	# Linux only: this fakes WSL with Windows' PATH left out. On a real
	# Windows runner the genuine powershell.exe is on PATH, so hiding the
	# stub would hand the test a real elevated run of the script.
	[[ $(uname -s) == Linux ]] || skip "fakes WSL; needs a Linux host"
	_sshd_stubs
	# appendWindowsPath=false: interop works, Windows PATH is absent.
	local root="${BATS_TEST_TMPDIR}/c"
	mkdir -p "${root}/Windows/System32/WindowsPowerShell/v1.0"
	mv "${STUBS}/powershell.exe" "${root}/Windows/System32/WindowsPowerShell/v1.0/"
	mv "${STUBS}/cmd.exe" "${root}/Windows/System32/"
	printf 'C:\\134 %s 9p rw,aname=drvfs;path=C:\\ 0 0\n' "${root}" >"${BATS_TEST_TMPDIR}/mounts"
	export JB_PROC_MOUNTS="${BATS_TEST_TMPDIR}/mounts"
	_hide_windows_path powershell.exe cmd.exe
	run setup-system.sh -s sshd --github-user octocat
	assert_success
	assert_output --partial "sshd:    ok (keys from github.com/octocat.keys)"
	assert [ -e "${CALLS}" ]
}

# An installed jbx co-fetches the libraries on ITS OWN list, and nothing
# updates an install: zen-ai445's 0.4.1 jbx fetched no windows.sh, and
# setup-system died sourcing it (#75). The script now fetches a missing
# library from the mirror, so an old client still runs it.
@test 'a library missing beside setup-system is fetched from the mirror (old jbx)' {
	local old="${BATS_TEST_TMPDIR}/jbx-cache" mirror="${BATS_TEST_TMPDIR}/mirror"
	mkdir -p "${old}" "${mirror}"
	# What a pre-windows.sh jbx leaves in its cache: the script and the
	# libraries it knew about. The mirror holds every library setup-system
	# loads -- read from its own `for _lib in` line, not restated here, so a
	# library added there (jbx-shell.sh) is in the mirror too.
	cp "${PROJECT_ROOT}"/src/just_bashit/{setup-system,toml,file}.sh "${old}/"
	local libs lib
	libs="$(sed -n 's/^for _lib in \(.*\); do$/\1/p' \
		"${PROJECT_ROOT}/src/just_bashit/setup-system.sh")"
	[[ -n ${libs} ]]
	for lib in ${libs}; do
		cp "${PROJECT_ROOT}/src/just_bashit/${lib}" "${mirror}/"
	done
	JB_JBS_BASE="file://${mirror}" run bash "${old}/setup-system.sh" -n -s git
	assert_success
	# Every library the old cache lacked was fetched beside the script.
	for lib in ${libs}; do
		assert [ -r "${old}/${lib}" ]
	done
}

# The sshd step turns MSYS path conversion off for its Windows programs, and
# fetches windows-sshd.ps1 after it has: Git for Windows' curl is a Windows
# program too, and given `-o /tmp/...` unconverted it failed to write
# (curl: (23)), so every jbx run of the step on native Windows failed. The
# curl stub refuses to run with conversion off, as that curl effectively did.
@test 'sshd: windows-sshd.ps1 is fetched with MSYS path conversion on' {
	_native_stubs
	local old="${BATS_TEST_TMPDIR}/jbx-cache" mirror="${BATS_TEST_TMPDIR}/mirror" f
	mkdir -p "${old}" "${mirror}"
	cp "${PROJECT_ROOT}"/src/just_bashit/*.sh "${old}/"
	cp "${PROJECT_ROOT}/src/just_bashit/windows-sshd.ps1" "${mirror}/"
	cat >"${STUBS}/curl" <<-'EOF'
		#!/bin/bash
		if [ -n "${MSYS2_ARG_CONV_EXCL+x}${MSYS_NO_PATHCONV+x}" ]; then
			echo "curl: (23) client returned ERROR on write" >&2
			exit 23
		fi
		# Plays the fetch: copies the file:// URL (the last argument) to -o.
		while [ $# -gt 1 ]; do
			[ "$1" = -o ] && out="$2"
			shift
		done
		cp "${1#file://}" "${out}"
	EOF
	chmod +x "${STUBS}/curl"
	JB_JBS_BASE="file://${mirror}" run bash "${old}/setup-system.sh" -s sshd --github-user octocat
	assert_success
	refute_output --partial "windows-sshd.ps1 unavailable"
	assert_output --partial "sshd:    ok (keys from github.com/octocat.keys)"
	assert [ -r "${old}/windows-sshd.ps1" ]
}

# An admin ssh channel to this machine's own sshd: answers the probe as
# TESTHOST, elevated, and records (then plays) the one real command sent.
_admin_channel_stub() {
	cat >"${STUBS}/ssh" <<-EOF
		#!/bin/bash
		case "\$*" in
		*COMPUTERNAME*) printf 'TESTHOST\\r\\nTrue\\r\\n' ;;
		*) printf '%s\\n' "\${@: -1}" >"${CALLS}.ssh"
		   if [ -n "\${STUB_LOG:-}" ]; then printf '%s\\r\\n' "\${STUB_LOG}" >&2
		   else printf '  ok    sshd running\\r\\n'; fi
		   exit "\${STUB_RC:-0}" ;;
		esac
	EOF
	chmod +x "${STUBS}/ssh"
}

@test 'sshd: over an admin ssh channel, no UAC prompt is raised' {
	_sshd_stubs
	_admin_channel_stub
	run setup-system.sh -s sshd --github-user octocat --sshd-allow 100.64.0.0/10
	assert_success
	assert_output --partial "no UAC prompt"
	assert_output --partial "sshd running"
	assert_output --partial "sshd:    ok (keys from github.com/octocat.keys, over ssh)"
	# powershell.exe -- the UAC path -- never ran.
	assert [ ! -e "${CALLS}" ]
	run cat "${CALLS}.ssh"
	assert_output --partial "jb-windows-sshd\\windows-sshd.ps1') -GitHubUser 'octocat'"
	assert_output --partial "-RemoteAddress '100.64.0.0/10'"
}

@test 'sshd: a failing run over the channel reports failure' {
	_sshd_stubs
	_admin_channel_stub
	STUB_RC=1 run setup-system.sh -s sshd --github-user octocat
	assert_success
	assert_output --partial "sshd:    failed (see above)"
	assert [ ! -e "${CALLS}" ]
}

# An elevated token, and --yes, decide how the step elevates (#184).
@test 'sshd: already elevated, it runs run.ps1 directly, no UAC prompt' {
	_sshd_stubs
	JB_WIN_ELEVATED=1 run setup-system.sh -s sshd --github-user octocat
	assert_success
	assert_output --partial "already elevated -- running it here, no UAC prompt"
	refute_output --partial "approve the UAC prompt"
	assert_output --partial "sshd:    ok (keys from github.com/octocat.keys)"
	# powershell.exe got run.ps1 -- not launch.ps1, the -Verb RunAs hop.
	run cat "${CALLS}.argv"
	assert_output --partial "jb-windows-sshd\\run.ps1"
	refute_output --partial "launch.ps1"
}

@test 'sshd: already elevated, the dry run says so' {
	_sshd_stubs
	JB_WIN_ELEVATED=1 run setup-system.sh -n -s sshd --github-user octocat
	assert_success
	assert_output --partial "run it here, already elevated, no prompt"
	assert [ ! -e "${CALLS}" ]
}

@test 'sshd: --yes, not elevated and no channel, skips without a prompt' {
	_sshd_stubs
	run setup-system.sh -y -s sshd --github-user octocat
	assert_success
	assert_output --partial "sshd:    skipped (needs admin -- re-run from an admin PowerShell)"
	refute_output --partial "approve the UAC prompt"
	assert [ ! -e "${CALLS}" ]
	run setup-system.sh -y -n -s sshd --github-user octocat
	assert_success
	assert_output --partial "would skip it under --yes: needs admin"
}

@test 'sshd: --yes with an admin channel still runs, over ssh' {
	_sshd_stubs
	_admin_channel_stub
	run setup-system.sh -y -s sshd --github-user octocat
	assert_success
	assert_output --partial "sshd:    ok (keys from github.com/octocat.keys, over ssh)"
	assert [ ! -e "${CALLS}" ]
}

# The refusal windows-sshd.ps1 raises with a servicing reboot pending
# (Install-SshdCapability), as each path relays it: the UAC path through
# log.txt, the ssh path on stderr.
_REBOOT_REFUSAL="windows-sshd.ps1 : reboot pending: Windows is waiting on a reboot to finish servicing (RebootPending)"

@test 'sshd: a pending Windows reboot is named in the summary (UAC path)' {
	_sshd_stubs
	STUB_RC=1 STUB_LOG="${_REBOOT_REFUSAL}" run setup-system.sh -s sshd --github-user octocat
	assert_success
	assert_output --partial "${_REBOOT_REFUSAL}"
	assert_output --partial "sshd:    failed (Windows reboot pending: reboot, then re-run setup-system -s sshd)"
}

@test 'sshd: a pending Windows reboot is named in the summary (ssh path)' {
	_sshd_stubs
	_admin_channel_stub
	STUB_RC=1 STUB_LOG="${_REBOOT_REFUSAL}" run setup-system.sh -s sshd --github-user octocat
	assert_success
	assert_output --partial "${_REBOOT_REFUSAL}"
	assert_output --partial "sshd:    failed (Windows reboot pending: reboot, then re-run setup-system -s sshd)"
}

@test 'sshd: the dry run names the channel it would use' {
	_sshd_stubs
	_admin_channel_stub
	run setup-system.sh -n -s sshd --github-user octocat
	assert_success
	assert_output --partial "over the admin ssh channel (tester@192.0.2.1), no UAC prompt"
	assert [ ! -e "${CALLS}.ssh" ]
}

# ---------------------------------------------------------------------------
# Native Windows (#190): sshd is a default step there, its elevated run also
# turns on the ssh-agent service (-SshAgent), and the box key goes into that
# agent with Windows' own ssh-add.exe. _native_stubs plays Git Bash on top of
# _sshd_stubs: a MINGW uname, a cygpath that marks the spelling it was asked
# for (W: for -w, M: for -m), and a System32\OpenSSH directory of stubs.
# ssh-add.exe answers -l from AGENT (down: no service, empty, has: the box
# key is listed) and records any other call; ssh-keygen.exe fingerprints the
# key and refuses an empty passphrase when PASSPHRASE is set.
# ---------------------------------------------------------------------------
_native_stubs() {
	_sshd_stubs
	echo "MINGW64_NT-10.0-26100 3.5.4" >"${JB_PROC_VERSION}"
	export JB_UNAME_S=MINGW64_NT-10.0-26100
	rm -f "${STUBS}/wslpath"
	cat >"${STUBS}/cygpath" <<-EOF
		#!/bin/bash
		case "\$1" in
		-w) printf 'W:%s\n' "\$2" ;;
		-m) printf 'M:%s\n' "\$2" ;;
		*) p="\${2//\\\\//}"
		   printf '%s\n' "${WINTEMP}\${p#C:/Users/tester/AppData/Local/Temp}" ;;
		esac
	EOF
	OPENSSH="${BATS_TEST_TMPDIR}/openssh"
	mkdir -p "${OPENSSH}"
	export JB_WIN_OPENSSH="${OPENSSH}" OPENSSH
	cat >"${OPENSSH}/ssh-add.exe" <<-EOF
		#!/bin/bash
		if [ "\$1" = -l ]; then
			case "\${AGENT:-empty}" in
			down) echo "Error connecting to agent: No such file or directory" >&2; exit 2 ;;
			empty) printf 'The agent has no identities.\r\n'; exit 1 ;;
			has) printf '256 SHA256:boxfp tester@box (ED25519)\r\n'; exit 0 ;;
			esac
		fi
		printf '%s\n' "\$*" >>"${CALLS}.add"
		exit "\${ADD_RC:-0}"
	EOF
	cat >"${OPENSSH}/ssh-keygen.exe" <<-'EOF'
		#!/bin/bash
		case "$1" in
		-lf) printf '256 SHA256:boxfp tester@box (ED25519)\r\n' ;;
		-y) [ -z "${PASSPHRASE:-}" ] ;;
		esac
	EOF
	printf '#!/bin/bash\nexit 0\n' >"${OPENSSH}/ssh.exe"
	chmod +x "${STUBS}"/* "${OPENSSH}"/*
	export HOSTNAME=box
	mkdir -p "${HOME}/.ssh"
	printf 'PRIVATE\n' >"${HOME}/.ssh/box"
	printf 'ssh-ed25519 AAAA tester@box\n' >"${HOME}/.ssh/box.pub"
}

# _default_steps -- the step list a plain run resolves, read from -v's log
# with every step skipped, so nothing runs.
_default_steps() {
	setup-system.sh -n -v -x "deps,certs,shell,ssh,sshd,git,tools,pwsh,claude" 2>&1 |
		sed -n 's/^ *steps: *//p'
}

@test 'sshd is a default step on native Windows' {
	_native_stubs
	run _default_steps
	assert_output "deps,gh,folders,shell,ssh,sshd,git,tools,pwsh,claude"
}

@test 'sshd stays opt-in on Linux and from WSL' {
	_sshd_stubs
	run _default_steps
	assert_output "deps,gh,folders,shell,ssh,git,tools,pwsh,claude"
	echo "Linux version 6.8.0-generic" >"${JB_PROC_VERSION}"
	run _default_steps
	assert_output "deps,gh,folders,shell,ssh,git,tools,pwsh,claude"
}

@test 'sshd: native Windows asks the elevated run for the ssh-agent service too' {
	_native_stubs
	run setup-system.sh -s sshd --github-user octocat
	assert_success
	run cat "${CALLS}"
	assert_output --partial "-GitHubUser 'octocat' -PwshVersion '"
	assert_output --partial " -SshAgent"
}

@test 'sshd: from WSL the agent is left alone' {
	_sshd_stubs
	run setup-system.sh -s sshd --github-user octocat
	assert_success
	refute_output --partial "agent:"
	run cat "${CALLS}"
	refute_output --partial "SshAgent"
}

@test 'agent: the box key is added with Windows ssh-add.exe' {
	_native_stubs
	run setup-system.sh -s sshd
	assert_success
	assert_output --partial "agent:   ok (box added to the Windows agent)"
	run cat "${CALLS}.add"
	assert_output "W:${HOME}/.ssh/box"
}

@test 'agent: a key already listed is not added again' {
	_native_stubs
	AGENT=has run setup-system.sh -s sshd
	assert_success
	assert_output --partial "agent:   ok (box already in the Windows agent)"
	assert [ ! -e "${CALLS}.add" ]
}

@test 'agent: no running service is reported, nothing added' {
	_native_stubs
	AGENT=down run setup-system.sh -s sshd
	assert_success
	assert_output --partial "agent:   skipped (ssh-agent service not running)"
	assert [ ! -e "${CALLS}.add" ]
}

@test 'agent: a passphrase key under --yes is reported, never prompted for' {
	_native_stubs
	PASSPHRASE=1 run setup-system.sh -y -s sshd
	assert_success
	assert_output --partial "agent:   skipped (passphrase key: run ssh-add 'W:${HOME}/.ssh/box')"
	assert [ ! -e "${CALLS}.add" ]
}

@test 'agent: a failing ssh-add reports failure' {
	_native_stubs
	ADD_RC=1 run setup-system.sh -s sshd
	assert_success
	assert_output --partial "agent:   failed (ssh-add 'W:${HOME}/.ssh/box')"
}

@test 'agent: no box key is a skip' {
	_native_stubs
	rm -f "${HOME}/.ssh/box" "${HOME}/.ssh/box.pub"
	run setup-system.sh -s sshd
	assert_success
	assert_output --partial "agent:   skipped (no key ${HOME}/.ssh/box)"
	assert [ ! -e "${CALLS}.add" ]
}

@test 'agent: a dry run asks the agent nothing and adds nothing' {
	_native_stubs
	# An ssh-add that fails the test on any call at all, -l included.
	printf '#!/bin/bash\necho called >>"%s"\n' "${CALLS}.add" >"${OPENSSH}/ssh-add.exe"
	run setup-system.sh -n -s sshd
	assert_success
	assert_output --partial "would add W:${HOME}/.ssh/box to the Windows ssh-agent service"
	assert_output --partial "agent:   ok (dry run)"
	assert [ ! -e "${CALLS}.add" ]
}

# core.sshCommand (#190): Windows' own ssh.exe, the client that talks to the
# Windows ssh-agent service. Decided on the GLOBAL value only: a system
# gitconfig (Git for Windows' installer can set one) must not block it.
_win_ssh="C:/Windows/System32/OpenSSH/ssh.exe"

@test 'git step on native Windows points core.sshCommand at Windows ssh.exe' {
	command -v git >/dev/null 2>&1 || skip "git not installed"
	_native_stubs
	run setup-system.sh -s git </dev/null
	assert_success
	assert_equal "$(git config --global --get core.sshCommand)" "${_win_ssh}"
	assert_output --partial "git:     ok ("
	assert_output --partial "; core.sshCommand set: ${_win_ssh})"
}

@test 'git step: a core.sshCommand in the system gitconfig does not block the global one' {
	command -v git >/dev/null 2>&1 || skip "git not installed"
	_native_stubs
	printf '[core]\n\tsshCommand = ssh-from-the-installer\n' >"${BATS_TEST_TMPDIR}/system-gitconfig"
	export GIT_CONFIG_SYSTEM="${BATS_TEST_TMPDIR}/system-gitconfig"
	run setup-system.sh -s git </dev/null
	assert_success
	assert_equal "$(git config --global --get core.sshCommand)" "${_win_ssh}"
	assert_output --partial "core.sshCommand set: ${_win_ssh}"
}

@test 'git step keeps and reports a global core.sshCommand of its own' {
	command -v git >/dev/null 2>&1 || skip "git not installed"
	_native_stubs
	git config --global core.sshCommand "ssh -i mine"
	run setup-system.sh -s git </dev/null
	assert_success
	assert_equal "$(git config --global --get core.sshCommand)" "ssh -i mine"
	assert_output --partial "core.sshCommand kept: ssh -i mine"
	assert_output --partial "; core.sshCommand kept: ssh -i mine)"
}

@test 'git step with no Windows ssh.exe sets nothing and says so' {
	command -v git >/dev/null 2>&1 || skip "git not installed"
	_native_stubs
	rm -f "${OPENSSH}/ssh.exe"
	run setup-system.sh -s git </dev/null
	assert_success
	run git config --global --get core.sshCommand
	assert_failure
	run setup-system.sh -s git </dev/null
	assert_output --partial "; core.sshCommand not set: no ${_win_ssh})"
}

@test 'git step dry run names the core.sshCommand it would set, and sets none' {
	command -v git >/dev/null 2>&1 || skip "git not installed"
	_native_stubs
	run setup-system.sh -n -s git </dev/null
	assert_success
	assert_output --partial "would run: git config --global core.sshCommand ${_win_ssh}"
	assert [ ! -e "${HOME}/.gitconfig" ]
}

@test 'git step off native Windows sets no core.sshCommand' {
	command -v git >/dev/null 2>&1 || skip "git not installed"
	_sshd_stubs
	export JB_WIN_OPENSSH="${BATS_TEST_TMPDIR}" && touch "${BATS_TEST_TMPDIR}/ssh.exe" && chmod +x "${BATS_TEST_TMPDIR}/ssh.exe"
	run setup-system.sh -s git </dev/null
	assert_success
	run git config --global --get core.sshCommand
	assert_failure
}

# ---------------------------------------------------------------------------
# certs — Windows trusted roots into the WSL trust store
# ---------------------------------------------------------------------------

# Two thumbprints, and the file each root lands in.
_TP_A="AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
_TP_B="BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB"

# _certs_export TP... -- what _CERTS_PS prints for these roots, CRLF and all.
_certs_export() {
	local tp
	for tp in "$@"; do
		printf '# %s\r\n-----BEGIN CERTIFICATE-----\r\n%s\r\n-----END CERTIFICATE-----\r\n' \
			"${tp}" "${tp:0:4}"
	done
}

# _certs_fixture [STORE_DIR] -- a fake WSL whose Windows root store holds
# roots A and B, a trust-store tree under JB_CERTS_ROOT holding STORE_DIR
# (default Debian's), and stubs for powershell.exe, sudo and both updaters
# that record each call in ${CALLS}. CERTS_UPDATER_EXIT sets the updaters'
# exit status; CERTS_PS_OUT replaces what powershell.exe prints.
_certs_fixture() {
	local store="${1:-/usr/local/share/ca-certificates}" u
	echo "Linux version 5.15.153.1-microsoft-standard-WSL2" >"${JB_PROC_VERSION}"
	export JB_CERTS_ROOT="${BATS_TEST_TMPDIR}/root"
	export CERTS_DIR="${JB_CERTS_ROOT}${store}"
	mkdir -p "${CERTS_DIR}"
	export CALLS="${BATS_TEST_TMPDIR}/calls"
	: >"${CALLS}"
	CERTS_PS_OUT="$(_certs_export "${_TP_A}" "${_TP_B}")"
	export CERTS_PS_OUT
	local stubs="${BATS_TEST_TMPDIR}/certs-stubs"
	mkdir -p "${stubs}"
	cat >"${stubs}/powershell.exe" <<-'EOF2'
		#!/usr/bin/env bash
		echo "powershell.exe" >>"${CALLS}"
		printf '%s' "${CERTS_PS_OUT}"
	EOF2
	cat >"${stubs}/sudo" <<-'EOF2'
		#!/usr/bin/env bash
		exec "$@"
	EOF2
	for u in update-ca-certificates update-ca-trust; do
		cat >"${stubs}/${u}" <<-EOF2
			#!/usr/bin/env bash
			echo "${u} \$*" >>"\${CALLS}"
			exit "\${CERTS_UPDATER_EXIT:-0}"
		EOF2
	done
	chmod +x "${stubs}"/*
	export PATH="${stubs}:${PATH}"
}

# _certs_ls -- the anchor directory's file names, sorted, on one line.
_certs_ls() {
	(cd "${CERTS_DIR}" && ls | sort | tr '\n' ' ')
}

_crt() { printf 'jb-windows-root-%s.crt' "$(tr 'A-F' 'a-f' <<<"$1")"; }

@test 'certs: a default run leaves the trust store alone' {
	_certs_fixture
	# folders left out too: on the Windows runner it is a default step that
	# runs powershell.exe, which this fixture's call log would record (#204).
	run setup-system.sh -x deps,gh,folders,tools,pwsh,claude
	assert_success
	refute_output --partial "certs —"
	run cat "${CALLS}"
	assert_output ""
}

@test 'certs: skipped when not running on WSL' {
	run setup-system.sh -s certs
	assert_success
	assert_output --partial "certs:   skipped (not WSL)"
}

@test 'certs: installs one file per Windows root and runs the updater once' {
	_certs_fixture
	run setup-system.sh -s certs
	assert_success
	assert_output --partial "certs:   ok (2 Windows roots in ${CERTS_DIR})"
	assert_equal "$(_certs_ls)" "$(_crt "${_TP_A}") $(_crt "${_TP_B}") "
	# Exactly one certificate each, so openssl rehash links every one.
	run grep -c -- '-----BEGIN CERTIFICATE-----' "${CERTS_DIR}/$(_crt "${_TP_A}")"
	assert_output "1"
	# Carriage returns from PowerShell are gone, or the PEM does not parse.
	run grep -c $'\r' "${CERTS_DIR}/$(_crt "${_TP_B}")"
	assert_output "0"
	run cat "${CALLS}"
	assert_output "$(printf 'powershell.exe\nupdate-ca-certificates ')"
}

@test 'certs: a re-run with nothing new neither writes nor updates' {
	_certs_fixture
	run setup-system.sh -s certs
	assert_success
	: >"${CALLS}"
	run setup-system.sh -s certs
	assert_success
	assert_output --partial "certs:   ok (2 Windows roots, unchanged)"
	run cat "${CALLS}"
	assert_output "powershell.exe"
}

@test 'certs: a root Windows no longer exports is removed, and only ours' {
	_certs_fixture
	run setup-system.sh -s certs
	assert_success
	echo "the author's own" >"${CERTS_DIR}/corp-extra.crt"
	CERTS_PS_OUT="$(_certs_export "${_TP_A}")"
	: >"${CALLS}"
	run setup-system.sh -s certs
	assert_success
	assert_output --partial "certs:   ok (1 Windows roots in ${CERTS_DIR})"
	assert_equal "$(_certs_ls)" "corp-extra.crt $(_crt "${_TP_A}") "
	run cat "${CALLS}"
	assert_output "$(printf 'powershell.exe\nupdate-ca-certificates ')"
}

@test 'certs: a failed update puts the previous roots back and the run goes on' {
	_certs_fixture
	run setup-system.sh -s certs
	assert_success
	local before
	before="$(_certs_ls)"
	# B dropped and a new C added, then the updater fails.
	CERTS_PS_OUT="$(_certs_export "${_TP_A}" CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC)"
	CERTS_UPDATER_EXIT=1 run setup-system.sh -s certs,git
	assert_success
	assert_output --partial "certs:   failed (update-ca-certificates)"
	# The step after it still ran, and the summary was printed.
	assert_output --partial "git:"
	assert_equal "$(_certs_ls)" "${before}"
	# So the next run retries rather than calling it unchanged.
	run setup-system.sh -s certs
	assert_output --partial "certs:   ok (2 Windows roots in ${CERTS_DIR})"
	assert_equal "$(_certs_ls)" \
		"$(_crt "${_TP_A}") $(_crt CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC) "
}

@test 'certs: a failed first install leaves no Windows root behind' {
	_certs_fixture
	CERTS_UPDATER_EXIT=1 run setup-system.sh -s certs
	assert_success
	assert_output --partial "certs:   failed (update-ca-certificates)"
	assert_equal "$(_certs_ls)" ""
}

@test 'certs: an empty export writes nothing' {
	_certs_fixture
	CERTS_PS_OUT="" run setup-system.sh -s certs
	assert_success
	assert_output --partial "certs:   failed (empty export)"
	assert_equal "$(_certs_ls)" ""
	run cat "${CALLS}"
	assert_output "powershell.exe"
}

@test 'certs: the anchor directory picks the store, not the updater on PATH' {
	# Arch: update-ca-certificates may be on PATH too (as on openSUSE), but
	# Arch reads only its own anchors directory.
	_certs_fixture /etc/ca-certificates/trust-source/anchors
	run setup-system.sh -s certs
	assert_success
	assert [ -e "${CERTS_DIR}/$(_crt "${_TP_A}")" ]
	assert [ ! -e "${JB_CERTS_ROOT}/usr/local/share/ca-certificates" ]
	run cat "${CALLS}"
	assert_output "$(printf 'powershell.exe\nupdate-ca-trust extract')"
}

@test 'certs: skipped on a distro with no trust store it knows' {
	_certs_fixture
	rm -rf "${JB_CERTS_ROOT}"
	run setup-system.sh -s certs
	assert_success
	assert_output --partial "certs:   skipped (no known trust store)"
	run cat "${CALLS}"
	assert_output ""
}

@test 'certs: dry run prints the commands and changes nothing' {
	_certs_fixture
	run setup-system.sh -n -s certs
	assert_success
	assert_output --regexp "would run: (sudo )?install -m 0644 <each exported root> ${CERTS_DIR}/jb-windows-root-<thumbprint>.crt"
	assert_output --regexp "would run: (sudo )?update-ca-certificates"
	assert_output --partial "certs:   ok (dry run)"
	assert_equal "$(_certs_ls)" ""
	run cat "${CALLS}"
	assert_output ""
}

@test 'certs: skipped on WSL when powershell.exe is absent' {
	_certs_fixture
	rm "${BATS_TEST_TMPDIR}/certs-stubs/powershell.exe"
	local p
	p="$(_path_without powershell.exe)"
	PATH="${p}" run setup-system.sh -s certs
	assert_success
	assert_output --partial "powershell.exe not found"
	assert_output --partial "certs:   skipped (no powershell.exe)"
}

# _profile_ssl -- SSL_CERT_FILE as a shell sourcing the installed profile
# sees it, with a system bundle under JB_CERTS_ROOT.
_profile_ssl() {
	setup-system.sh -s shell >/dev/null
	export JB_CERTS_ROOT="${BATS_TEST_TMPDIR}/root"
	mkdir -p "${JB_CERTS_ROOT}/etc/ssl/certs"
	: >"${JB_CERTS_ROOT}/etc/ssl/certs/ca-certificates.crt"
	run bash -c ". '${HOME}/.config/just-bashit/profile.sh'; echo \"ssl=\${SSL_CERT_FILE:-unset}\""
}

@test 'profile points SSL_CERT_FILE at the system bundle on WSL' {
	echo "Linux version 5.15.153.1-microsoft-standard-WSL2" >"${JB_PROC_VERSION}"
	unset SSL_CERT_FILE
	_profile_ssl
	assert_success
	assert_output --partial "ssl=${JB_CERTS_ROOT}/etc/ssl/certs/ca-certificates.crt"
}

@test 'profile leaves SSL_CERT_FILE alone off WSL' {
	unset SSL_CERT_FILE
	_profile_ssl
	assert_success
	assert_output --partial "ssl=unset"
}

@test 'profile keeps an SSL_CERT_FILE already set on WSL' {
	echo "Linux version 5.15.153.1-microsoft-standard-WSL2" >"${JB_PROC_VERSION}"
	SSL_CERT_FILE=/the/users/own.pem _profile_ssl
	assert_success
	assert_output --partial "ssl=/the/users/own.pem"
}

# ---------------------------------------------------------------------------
# The tools step installs uv through pkg.sh's install-uv (#171): winget on
# Windows, which picks the machine's native build even from an emulated x64
# Git Bash. winget is a stub that links uv into LOCALAPPDATA's
# Microsoft/WinGet/Links, as the real one does -- a directory that reaches
# the USER PATH and so only new shells.
# ---------------------------------------------------------------------------
_tools_winget_stub() {
	export LOCALAPPDATA="${BATS_TEST_TMPDIR}/lad"
	UV_LINKS="${LOCALAPPDATA}/Microsoft/WinGet/Links"
	cat >"${BATS_TEST_TMPDIR}/winget" <<-EOF
		#!/usr/bin/env bash
		echo "\$*" >>'${BATS_TEST_TMPDIR}/winget.log'
		case "\$1" in
		list) [ -e '${UV_LINKS}/uv' ] || exit 20 ;;
		install)
			mkdir -p '${UV_LINKS}'
			printf '#!/bin/sh\necho "uv 0.13.6 (aarch64-pc-windows-msvc)"\n' >'${UV_LINKS}/uv'
			chmod +x '${UV_LINKS}/uv'
			;;
		esac
	EOF
	chmod +x "${BATS_TEST_TMPDIR}/winget"
	export JB_WINGET="${BATS_TEST_TMPDIR}/winget"
}

@test 'tools: a dry run on Windows names the winget install of uv' {
	_tools_winget_stub
	JB_UNAME_S=MINGW64_NT-10.0-26100 PATH="$(_path_without uv)" \
		run setup-system.sh -n -s tools
	assert_success
	assert_output --partial "would run: ${JB_WINGET} install --id astral-sh.uv --exact --source winget"
	refute [ -e "${BATS_TEST_TMPDIR}/winget.log" ]
}

@test "tools: uv from winget is used by this run and put on the caller's PATH" {
	_tools_winget_stub
	JB_UNAME_S=MINGW64_NT-10.0-26100 JB_INSTALLED_REPORT=1 JB_CALLER_APPLIES=1 \
		PATH="$(_path_without uv)" run setup-system.sh -s tools
	assert_success
	assert_output --partial "uv installed in ${UV_LINKS}"
	# The rest of the run finds it: the installed report reads its version.
	assert_output --regexp "    uv +0\.13\.6 .*${UV_LINKS}/uv"
	assert_output --partial "(${UV_LINKS} is not on this shell's PATH)"
	run cat "${XDG_STATE_HOME:-${HOME}/.local/state}/just-bashit/reload"
	assert_line "path ${UV_LINKS}"
}

# ---------------------------------------------------------------------------
# claude on native Windows (#189). Anthropic's install.sh refuses a
# MINGW/MSYS/CYGWIN uname, so there the step uses winget
# (Anthropic.ClaudeCode), the same shape as install-uv, and falls back to
# install.ps1 through Windows PowerShell when winget is absent. curl is a
# logging stub: it must never run there. No test reaches the network.
# ---------------------------------------------------------------------------
_claude_win_stubs() {
	export LOCALAPPDATA="${BATS_TEST_TMPDIR}/lad"
	CLAUDE_LINKS="${LOCALAPPDATA}/Microsoft/WinGet/Links"
	mkdir -p "${BATS_TEST_TMPDIR}/cbin"
	# Only a fetch is logged: the installed report runs `curl --version`.
	cat >"${BATS_TEST_TMPDIR}/cbin/curl" <<-EOF
		#!/usr/bin/env bash
		case "\$*" in *--version*) echo "curl 8.0.0"; exit 0 ;; esac
		echo "\$*" >>'${BATS_TEST_TMPDIR}/curl.log'
		exit 1
	EOF
	cat >"${BATS_TEST_TMPDIR}/winget" <<-EOF
		#!/usr/bin/env bash
		echo "\$*" >>'${BATS_TEST_TMPDIR}/winget.log'
		case "\$1" in
		list) [ -e '${CLAUDE_LINKS}/claude' ] || exit 20 ;;
		install)
			mkdir -p '${CLAUDE_LINKS}'
			printf '#!/bin/sh\necho "2.1.302 (Claude Code)"\n' >'${CLAUDE_LINKS}/claude'
			chmod +x '${CLAUDE_LINKS}/claude'
			;;
		esac
	EOF
	chmod +x "${BATS_TEST_TMPDIR}/cbin/curl" "${BATS_TEST_TMPDIR}/winget"
	# The PowerShell that runs is pwsh on this runner, so the path handed to
	# it must be one THIS pwsh opens: the real cygpath's Windows spelling on
	# the MSYS runner, the path unchanged elsewhere -- including on a WSL
	# developer's box, whose real wslpath (which _win_path prefers) would
	# hand Linux pwsh a \\wsl.localhost path it cannot open.
	if command -v cygpath >/dev/null 2>&1; then
		CLAUDE_WIN_PATH="cygpath -w"
	else
		CLAUDE_WIN_PATH="printf %s"
		printf '#!/bin/sh\nprintf "%%s\\n" "$2"\n' >"${BATS_TEST_TMPDIR}/cbin/cygpath"
		cp "${BATS_TEST_TMPDIR}/cbin/cygpath" "${BATS_TEST_TMPDIR}/cbin/wslpath"
		chmod +x "${BATS_TEST_TMPDIR}/cbin/cygpath" "${BATS_TEST_TMPDIR}/cbin/wslpath"
	fi
	export JB_WINGET="${BATS_TEST_TMPDIR}/winget"
	CLAUDE_PATH="${BATS_TEST_TMPDIR}/cbin:$(_path_without claude)"
}

@test 'claude: a dry run on Windows names the winget install, not install.sh' {
	_claude_win_stubs
	JB_UNAME_S=MINGW64_NT-10.0-26100 PATH="${CLAUDE_PATH}" \
		run setup-system.sh -n -s claude
	assert_success
	assert_output --partial "would run: ${JB_WINGET} install --id Anthropic.ClaudeCode --exact --source winget"
	refute_output --partial "install.sh"
	assert_output --partial "claude:  ok (dry run)"
	refute [ -e "${BATS_TEST_TMPDIR}/winget.log" ]
	refute [ -e "${BATS_TEST_TMPDIR}/curl.log" ]
}

@test "claude: winget's install is used by this run and put on the caller's PATH" {
	_claude_win_stubs
	JB_UNAME_S=MINGW64_NT-10.0-26100 JB_INSTALLED_REPORT=1 JB_CALLER_APPLIES=1 \
		PATH="${CLAUDE_PATH}" run setup-system.sh -s claude
	assert_success
	assert_output --partial "claude installed in ${CLAUDE_LINKS}"
	assert_output --partial "claude:  ok (installed)"
	assert_output --regexp "    claude +2\.1\.302 .*${CLAUDE_LINKS}/claude"
	assert_output --partial "(${CLAUDE_LINKS} is not on this shell's PATH)"
	refute [ -e "${BATS_TEST_TMPDIR}/curl.log" ]
	run cat "${XDG_STATE_HOME}/just-bashit/reload"
	assert_line "path ${CLAUDE_LINKS}"
}

@test 'claude: off Windows the step still runs install.sh' {
	_claude_win_stubs
	JB_UNAME_S=Linux PATH="${CLAUDE_PATH}" run setup-system.sh -n -s claude
	assert_success
	assert_output --partial "would run: curl -fsSL https://claude.ai/install.sh | bash"
}

# The fallback, with winget absent (JB_WINGET empty). powershell is a stub;
# for a real run it hands the command to Linux pwsh with the registry read
# answering ARM64 while this process says AMD64 -- an emulated x64 shell on
# ARM64 Windows -- and Invoke-RestMethod shadowed by a function whose
# "installer" prints the architecture install.ps1 would choose from, or
# fails. Not `function irm`: PowerShell resolves an alias before a function,
# so that shadow is ignored and the real installer is fetched. irm is an
# alias for the cmdlet, and a function does shadow a cmdlet.
_claude_ps_stub() {
	# $1: the script the shadowed Invoke-RestMethod returns.
	export JB_WINGET=""
	local installer
	printf '%s\n' "$1" >"${BATS_TEST_TMPDIR}/installer.ps1"
	installer="$(${CLAUDE_WIN_PATH} "${BATS_TEST_TMPDIR}/installer.ps1")"
	printf '%s' "function Get-ItemProperty { [pscustomobject]@{ PROCESSOR_ARCHITECTURE = 'ARM64' } }; function Invoke-RestMethod { Get-Content -Raw '${installer}' }; \$env:PROCESSOR_ARCHITECTURE = 'AMD64'; " >"${BATS_TEST_TMPDIR}/prelude.ps1"
	# A dead proxy as well: should the shadow ever stop shadowing, the real
	# installer's fetch fails fast instead of reaching the network (#157).
	cat >"${BATS_TEST_TMPDIR}/cbin/powershell" <<-EOF
		#!/usr/bin/env bash
		echo "\$*" >>'${BATS_TEST_TMPDIR}/powershell.log'
		export HTTPS_PROXY=http://127.0.0.1:9 HTTP_PROXY=http://127.0.0.1:9
		for a; do cmd="\$a"; done
		exec pwsh -NoProfile -Command "\$(cat '${BATS_TEST_TMPDIR}/prelude.ps1')\${cmd}"
	EOF
	chmod +x "${BATS_TEST_TMPDIR}/cbin/powershell"
}

@test 'claude: with no winget, a dry run names install.ps1 and the machine arch' {
	_claude_win_stubs
	_claude_ps_stub 'exit 0'
	JB_UNAME_S=MINGW64_NT-10.0-26100 PATH="${CLAUDE_PATH}" \
		run setup-system.sh -n -s claude
	assert_success
	assert_output --partial "would run: powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command"
	assert_output --partial "windows-sshd.ps1'; \$env:PROCESSOR_ARCHITECTURE = @{ arm64 = 'ARM64'; x64 = 'AMD64' }[(Get-MachineArch)]; irm 'https://claude.ai/install.ps1' | iex"
	refute [ -e "${BATS_TEST_TMPDIR}/powershell.log" ]
	refute [ -e "${BATS_TEST_TMPDIR}/curl.log" ]
}

@test 'claude: install.ps1 sees the machine arch, not the emulated process' {
	command -v pwsh >/dev/null 2>&1 || skip "pwsh not installed (setup-system -s pwsh)"
	_claude_win_stubs
	_claude_ps_stub 'Write-Output "install.ps1 saw $env:PROCESSOR_ARCHITECTURE"'
	JB_UNAME_S=MINGW64_NT-10.0-26100 PATH="${CLAUDE_PATH}" \
		run setup-system.sh -s claude
	assert_success
	assert_output --partial "install.ps1 saw ARM64"
	assert_output --partial "claude:  ok (installed)"
	refute [ -e "${BATS_TEST_TMPDIR}/curl.log" ]
}

@test 'claude: a failed install.ps1 is reported as failed' {
	command -v pwsh >/dev/null 2>&1 || skip "pwsh not installed (setup-system -s pwsh)"
	_claude_win_stubs
	_claude_ps_stub 'exit 3'
	JB_UNAME_S=MINGW64_NT-10.0-26100 PATH="${CLAUDE_PATH}" \
		run setup-system.sh -s claude
	assert_success
	assert_output --partial "install.ps1, exit 3"
	assert_output --partial "claude:  failed"
}

# ---------------------------------------------------------------------------
# folders (#204): Documents and the other known folders back from OneDrive.
# A default step, which only native Windows acts on; the work is
# windows-folders.ps1's (test/windows-folders.bats). Here: the wiring --
# which platforms run it, the opt-out, what reaches Windows PowerShell, and
# the result line relayed into the summary. powershell is a stub that
# records its argv and prints what the script would.
# ---------------------------------------------------------------------------
_folders_stubs() {
	# $@: the lines the stub prints, one argument each.
	mkdir -p "${BATS_TEST_TMPDIR}/fbin"
	printf '%s\n' "$@" >"${BATS_TEST_TMPDIR}/ps-out"
	if ! command -v cygpath >/dev/null 2>&1; then
		printf '#!/bin/sh\nprintf "%%s\\n" "$2"\n' >"${BATS_TEST_TMPDIR}/fbin/cygpath"
		cp "${BATS_TEST_TMPDIR}/fbin/cygpath" "${BATS_TEST_TMPDIR}/fbin/wslpath"
		chmod +x "${BATS_TEST_TMPDIR}/fbin/cygpath" "${BATS_TEST_TMPDIR}/fbin/wslpath"
	fi
	cat >"${BATS_TEST_TMPDIR}/fbin/powershell" <<-EOF
		#!/usr/bin/env bash
		echo "\$*" >>'${BATS_TEST_TMPDIR}/powershell.log'
		while [ \$# -gt 0 ]; do
			[ "\$1" = -File ] && f="\$2"
			shift
		done
		command -v cygpath >/dev/null 2>&1 && f="\$(cygpath -u "\${f}")"
		# The script dot-sources get-jb.ps1 from its own directory.
		[ -r "\${f%/*}/get-jb.ps1" ] && echo "beside: get-jb.ps1"
		cat '${BATS_TEST_TMPDIR}/ps-out'
	EOF
	chmod +x "${BATS_TEST_TMPDIR}/fbin/powershell"
	FOLDERS_PATH="${BATS_TEST_TMPDIR}/fbin:${PATH}"
}

@test 'folders: a default step, reported skipped off Windows' {
	# Pinned: the Windows runner's own uname is MINGW.
	JB_UNAME_S=Linux run setup-system.sh -n -x deps,tools,pwsh,claude
	assert_success
	assert_output --partial "folders —"
	assert_output --partial "folders: skipped (not Windows)"
}

@test 'folders: under WSL it points at the Windows side and touches nothing' {
	echo "Linux version 5.15.0-microsoft-standard-WSL2" >"${JB_PROC_VERSION}"
	_folders_stubs 'result: ok (local)'
	JB_UNAME_S=Linux PATH="${FOLDERS_PATH}" run setup-system.sh -s folders
	assert_success
	assert_output --partial "folders: skipped (WSL: run it from Windows)"
	refute [ -e "${BATS_TEST_TMPDIR}/powershell.log" ]
}

@test 'folders: on native Windows it runs windows-folders.ps1 beside get-jb.ps1 and relays its result' {
	_folders_stubs 'Documents: moved 3 files to C:\Users\me\Documents' \
		'result: ok (restored Documents; sign out to finish)'
	JB_UNAME_S=MINGW64_NT-10.0-26100 PATH="${FOLDERS_PATH}" \
		run setup-system.sh -s folders
	assert_success
	assert_line "    beside: get-jb.ps1"
	assert_line '    Documents: moved 3 files to C:\Users\me\Documents'
	assert_line "    folders: ok (restored Documents; sign out to finish)"
	run cat "${BATS_TEST_TMPDIR}/powershell.log"
	assert_output --regexp '^-NoProfile -NonInteractive -ExecutionPolicy Bypass -File .*windows-folders\.ps1$'
}

@test 'folders: a dry run passes -DryRun' {
	_folders_stubs 'result: ok (would restore Documents) (dry run)'
	JB_UNAME_S=MINGW64_NT-10.0-26100 PATH="${FOLDERS_PATH}" \
		run setup-system.sh -n -s folders
	assert_success
	assert_output --partial "folders: ok (would restore Documents) (dry run)"
	run cat "${BATS_TEST_TMPDIR}/powershell.log"
	assert_output --regexp 'windows-folders\.ps1 -DryRun$'
}

@test 'folders: a run that ends with no result line is a failure' {
	_folders_stubs 'something broke'
	JB_UNAME_S=MINGW64_NT-10.0-26100 PATH="${FOLDERS_PATH}" \
		run setup-system.sh -s folders
	assert_success
	assert_output --partial "    something broke"
	assert_output --partial "folders: failed (windows-folders.ps1 gave no result; see above)"
}

@test 'folders: default on native Windows, and -x folders leaves it out' {
	_folders_stubs 'result: ok (local)'
	JB_UNAME_S=MINGW64_NT-10.0-26100 PATH="${FOLDERS_PATH}" \
		run setup-system.sh -n -x deps,shell,ssh,sshd,git,tools,pwsh,claude
	assert_success
	assert_output --partial "folders: ok (local)"
	rm -f "${BATS_TEST_TMPDIR}/powershell.log"
	JB_UNAME_S=MINGW64_NT-10.0-26100 PATH="${FOLDERS_PATH}" \
		run setup-system.sh -n -x folders,deps,ssh,sshd,git,tools,pwsh,claude
	assert_success
	refute_output --partial "folders —"
	refute [ -e "${BATS_TEST_TMPDIR}/powershell.log" ]
}

# The real script through the step, Linux pwsh standing in for Windows
# PowerShell: the key is the suite's absent scratch one, so nothing is
# redirected.
@test 'folders: the real windows-folders.ps1 runs through the step' {
	command -v pwsh >/dev/null 2>&1 || skip "pwsh not installed (setup-system -s pwsh)"
	_folders_stubs ''
	printf '#!/usr/bin/env bash\nexec pwsh "$@"\n' >"${BATS_TEST_TMPDIR}/fbin/powershell"
	JB_UNAME_S=MINGW64_NT-10.0-26100 PATH="${FOLDERS_PATH}" \
		run setup-system.sh -s folders
	assert_success
	assert_line "    Documents: ok (not redirected)"
	assert_line "    folders: ok (local)"
}

# ---------------------------------------------------------------------------
# macOS (#223): Homebrew, ~/.zprofile and Remote Login.
# ---------------------------------------------------------------------------

# _mac_stubs -- a Mac for setup-system to find. No brew on PATH (CI's macOS
# runner has a real one, and the test is "a fresh Mac"), a scratch Homebrew
# root, and stub sudo, launchctl, systemsetup and sshd that record their
# calls. MAC_RL=on|off is Remote Login's state as launchctl reports it;
# systemsetup turns it on unless MAC_RL_STUCK=1 (no Full Disk Access).
_mac_stubs() {
	MAC="${BATS_TEST_TMPDIR}/mac"
	mkdir -p "${MAC}/bin" "${MAC}/brewroot" "${MAC}/sshd_config.d" "${MAC}/keys"
	local dir kept=""
	local IFS=:
	for dir in ${PATH}; do
		[[ -x ${dir}/brew ]] || kept="${kept:+${kept}:}${dir}"
	done
	IFS=$' \t\n'
	export PATH="${MAC}/bin:${kept}"
	export JB_UNAME_S=Darwin JB_UNAME_M=arm64 JB_BREW_ROOT="${MAC}/brewroot"
	export JB_SSHD_CONFIG_D="${MAC}/sshd_config.d" JB_SSHD_BIN="${MAC}/bin/sshd"
	export JB_GITHUB_KEYS_BASE="file://${MAC}/keys" MAC MAC_RL=on
	printf '#!/bin/bash\necho "sudo $*" >>"%s/calls"\nexec "$@"\n' "${MAC}" >"${MAC}/bin/sudo"
	cat >"${MAC}/bin/launchctl" <<-EOF
		#!/bin/bash
		state=\${MAC_RL}
		[[ -e "${MAC}/rl-on" ]] && state=on
		if [[ \${MAC_RL_OLD:-0} == 1 ]]; then
			[[ \${state} == on ]] && v=false || v=true
		else
			[[ \${state} == on ]] && v=enabled || v=disabled
		fi
		printf 'disabled services = {\n\t"com.openssh.sshd" => %s\n}\n' "\${v}"
	EOF
	cat >"${MAC}/bin/systemsetup" <<-EOF
		#!/bin/bash
		echo "systemsetup \$*" >>"${MAC}/calls"
		[[ \${MAC_RL_STUCK:-0} == 1 ]] || touch "${MAC}/rl-on"
	EOF
	printf '#!/bin/bash\necho "sshd $*" >>"%s/calls"\nexit "${MAC_SSHD_RC:-0}"\n' "${MAC}" >"${MAC}/bin/sshd"
	# scutil: HostName is unset unless MAC_HOSTNAME says otherwise, as on a
	# fresh Mac; LocalHostName is the Bonjour name from the Computer Name.
	cat >"${MAC}/bin/scutil" <<-EOF
		#!/bin/bash
		case "\$1 \$2" in
		"--get HostName")
			[[ -n \${MAC_HOSTNAME:-} ]] || { echo "HostName: not set"; exit 1; }
			echo "\${MAC_HOSTNAME}" ;;
		"--get LocalHostName") echo Matthews-Mac-mini ;;
		"--set HostName") echo "scutil \$*" >>"${MAC}/calls" ;;
		*) exit 1 ;;
		esac
	EOF
	chmod +x "${MAC}/bin"/*
	# Real keys: the step adds only what ssh-keygen reads as one.
	ssh-keygen -q -t ed25519 -N '' -C one -f "${MAC}/k1"
	ssh-keygen -q -t ed25519 -N '' -C two -f "${MAC}/k2"
	cat "${MAC}/k1.pub" "${MAC}/k2.pub" >"${MAC}/keys/octo.keys"
	# GitHub accepts whatever key is offered unless STUB_GH says otherwise:
	# the ssh step names a key for github.com only once it is accepted.
	_github_ssh_stub
	printf 'UsePAM yes\n' >"${MAC}/sshd_config.d/100-macos.conf"
}

@test 'macos deps: a Mac without Homebrew installs it before any brew install' {
	_mac_stubs
	run setup-system.sh -n -s deps
	assert_success
	assert_output --partial "Homebrew not installed"
	assert_output --partial "Homebrew/install/HEAD/install.sh"
	# The installer comes first: brew install with no brew is the bug.
	local out="${output}"
	[[ ${out%%Homebrew/install*} != *"brew install"* ]]
}

@test 'macos deps: a brew under a Homebrew prefix is used, not reinstalled' {
	_mac_stubs
	mkdir -p "${MAC}/brewroot/opt/homebrew/bin"
	printf '#!/bin/bash\necho "brew $*" >>"%s/calls"\n' "${MAC}" \
		>"${MAC}/brewroot/opt/homebrew/bin/brew"
	chmod +x "${MAC}/brewroot/opt/homebrew/bin/brew"
	run setup-system.sh -s deps
	assert_success
	refute_output --partial "Homebrew not installed"
	assert_output --partial "deps:    ok"
	# Found off PATH, so it was put on this run's PATH for install-deps.
	run grep -x 'brew install cmake pkg-config gnupg age' "${MAC}/calls"
	assert_success
}

@test 'macos deps: a real run installs Homebrew, non-interactively under --yes' {
	_mac_stubs
	# curl stands in for the download: the "installer" it writes records
	# NONINTERACTIVE and creates brew where the real one would be.
	cat >"${MAC}/bin/curl" <<-EOF
		#!/bin/bash
		while [[ \$# -gt 0 ]]; do [[ \$1 == -o ]] && { out=\$2; shift; }; shift; done
		cat >"\${out}" <<-'INNER'
			echo "installer NONINTERACTIVE=\${NONINTERACTIVE:-}" >>"${MAC}/calls"
			mkdir -p "${MAC}/brewroot/opt/homebrew/bin"
			printf '#!/bin/bash\necho "brew \$*" >>"${MAC}/calls"\n' >"${MAC}/brewroot/opt/homebrew/bin/brew"
			chmod +x "${MAC}/brewroot/opt/homebrew/bin/brew"
		INNER
	EOF
	chmod +x "${MAC}/bin/curl"
	run setup-system.sh -y -s deps
	assert_success
	assert_output --partial "deps:    ok"
	run cat "${MAC}/calls"
	assert_line 'installer NONINTERACTIVE=1'
	assert_line 'brew install cmake pkg-config gnupg age'
}

@test 'macos deps: a failed Homebrew install fails the step, and installs nothing' {
	_mac_stubs
	printf '#!/bin/bash\nexit 22\n' >"${MAC}/bin/curl"
	chmod +x "${MAC}/bin/curl"
	run setup-system.sh -y -s deps
	assert_success
	assert_output --partial "deps:    failed (no Homebrew)"
	refute [ -e "${MAC}/calls" ]
}

@test 'shell step wires ~/.zprofile on macOS, where zsh is the login shell' {
	_mac_stubs
	run setup-system.sh -s shell
	assert_success
	run grep -qxF "${PF_LINE}" "${HOME}/.zprofile"
	assert_success
	# bash's own rc file is not offered to zsh.
	run grep -qF "bashrc.sh" "${HOME}/.zprofile"
	assert_failure
}

@test 'shell step leaves ~/.zprofile alone off macOS unless it exists' {
	# Linux by name: the suite also runs on a macOS runner.
	JB_UNAME_S=Linux run setup-system.sh -s shell
	assert_success
	assert [ ! -e "${HOME}/.zprofile" ]
	touch "${HOME}/.zprofile"
	JB_UNAME_S=Linux run setup-system.sh -s shell
	assert_success
	run grep -qxF "${PF_LINE}" "${HOME}/.zprofile"
	assert_success
}

@test 'installed profile puts Homebrew on PATH, behind the user directories' {
	setup-system.sh -s shell >/dev/null
	local root="${BATS_TEST_TMPDIR}/brewroot"
	mkdir -p "${root}/opt/homebrew/bin" "${root}/opt/homebrew/sbin" "${HOME}/.local/bin"
	printf '#!/bin/sh\n' >"${root}/opt/homebrew/bin/brew"
	chmod +x "${root}/opt/homebrew/bin/brew"
	run env JB_BREW_ROOT="${root}" sh -c \
		". '${HOME}/.config/just-bashit/profile.sh'; echo \"\${HOMEBREW_PREFIX}|\${PATH}\""
	assert_success
	assert_output --partial "${root}/opt/homebrew|${HOME}/.local/bin:${root}/opt/homebrew/bin:${root}/opt/homebrew/sbin:"
}

# The Homebrew installer lists its bin in /etc/paths.d, which path_helper
# appends behind /usr/bin; found on a fresh Mac, where Apple's git won.
@test 'installed profile moves a Homebrew already on PATH ahead of /usr/bin' {
	setup-system.sh -s shell >/dev/null
	local root="${BATS_TEST_TMPDIR}/brewroot" hb
	hb="${root}/opt/homebrew/bin"
	mkdir -p "${hb}"
	printf '#!/bin/sh\n' >"${hb}/brew"
	chmod +x "${hb}/brew"
	run env JB_BREW_ROOT="${root}" PATH="/usr/bin:/bin:${hb}:/usr/sbin:${hb}" sh -c \
		". '${HOME}/.config/just-bashit/profile.sh'; echo \"\${PATH}\""
	assert_success
	assert_output --partial "${hb}:/usr/bin:/bin:/usr/sbin"
	# Moved, not duplicated.
	[[ $(grep -o "${hb}" <<<"${output}" | wc -l) -eq 1 ]]
}

@test 'installed profile moves a Homebrew directly behind /usr/bin' {
	setup-system.sh -s shell >/dev/null
	local root="${BATS_TEST_TMPDIR}/brewroot" hb
	hb="${root}/opt/homebrew/bin"
	mkdir -p "${hb}"
	printf '#!/bin/sh\n' >"${hb}/brew"
	chmod +x "${hb}/brew"
	# /bin after brew: sh lives there on macOS and Alpine, not in /usr/bin.
	run env JB_BREW_ROOT="${root}" PATH="/usr/bin:${hb}:/bin" sh -c \
		". '${HOME}/.config/just-bashit/profile.sh'; echo \"\${PATH}\""
	assert_success
	assert_output --partial "${hb}:/usr/bin:/bin"
}

# A nested shell sources profile.sh again (JB_PROFILE is not exported):
# the second pass must keep the user's directories ahead of Homebrew.
@test 'installed profile keeps its order when sourced twice' {
	setup-system.sh -s shell >/dev/null
	local root="${BATS_TEST_TMPDIR}/brewroot" hb
	hb="${root}/opt/homebrew/bin"
	mkdir -p "${hb}" "${HOME}/.local/bin"
	printf '#!/bin/sh\n' >"${hb}/brew"
	chmod +x "${hb}/brew"
	run env JB_BREW_ROOT="${root}" PATH="/usr/bin:/bin" sh -c \
		". '${HOME}/.config/just-bashit/profile.sh'; unset JB_PROFILE; \
		. '${HOME}/.config/just-bashit/profile.sh'; echo \"\${PATH}\""
	assert_success
	assert_output --partial "${HOME}/.local/bin:${hb}:"
}

@test 'installed profile sources under zsh' {
	command -v zsh >/dev/null 2>&1 || skip "zsh not installed"
	setup-system.sh -s shell >/dev/null
	local root="${BATS_TEST_TMPDIR}/brewroot"
	mkdir -p "${root}/opt/homebrew/bin"
	printf '#!/bin/sh\n' >"${root}/opt/homebrew/bin/brew"
	chmod +x "${root}/opt/homebrew/bin/brew"
	run env JB_BREW_ROOT="${root}" zsh -fc \
		". '${HOME}/.config/just-bashit/profile.sh'; echo \"rc=\$? \${PATH}\""
	assert_success
	assert_output --partial "rc=0 ${root}/opt/homebrew/bin:"
}

@test 'macos sshd: keys, Remote Login and key-only, then a re-run changes nothing' {
	_mac_stubs
	MAC_RL=off run setup-system.sh -s sshd --github-user octo
	assert_success
	assert_output --partial "github.com/octo.keys: 2 added"
	assert_output --partial "sshd:    ok (Remote Login, keys from github.com/octo.keys, key-only)"
	run grep -c . "${HOME}/.ssh/authorized_keys"
	assert_output 2
	run cat "${MAC}/calls"
	assert_line --partial "systemsetup -setremotelogin on"
	assert_line --partial "sshd -t"
	# Every change to the system goes through sudo: the real /etc/ssh is
	# root's (found on a real Mac, where the drop-in install was refused).
	# A root runner needs no prefix, and gets none.
	if [[ $(id -u) -ne 0 ]]; then
		assert_line "sudo systemsetup -setremotelogin on"
		assert_line --regexp "^sudo install -m 0644 .* ${MAC}/sshd_config.d/050-just-bashit.conf$"
		assert_line "sudo ${MAC}/bin/sshd -t"
	fi
	run cat "${MAC}/sshd_config.d/050-just-bashit.conf"
	assert_line 'PasswordAuthentication no'
	assert_line 'KbdInteractiveAuthentication no'
	# Sorts before macOS's own drop-in: sshd keeps the first value it reads.
	run ls "${MAC}/sshd_config.d"
	assert_line --index 0 '050-just-bashit.conf'
	run setup-system.sh -s sshd --github-user octo
	assert_success
	assert_output --partial "github.com/octo.keys: 0 added"
	assert_output --partial "Remote Login already on"
	assert_output --partial "password login already off"
}

# Monterey and earlier print "=> false" for a service that is NOT disabled.
@test 'macos sshd: reads Remote Login from an older launchctl' {
	_mac_stubs
	MAC_RL_OLD=1 run setup-system.sh -s sshd --github-user octo
	assert_success
	assert_output --partial "Remote Login already on"
	refute_output --partial "still off"
	run grep -q systemsetup "${MAC}/calls"
	assert_failure
}

# A captive portal or an error page answering 200 passes curl -f. Its lines
# are not keys, and must not count as something to log in with.
@test 'macos sshd: a keys download that is not keys turns nothing off' {
	_mac_stubs
	printf '<html>\n<body>captive portal</body>\n</html>\n' >"${MAC}/keys/octo.keys"
	run setup-system.sh -s sshd --github-user octo
	assert_success
	assert_output --partial "not a public key, skipped"
	assert_output --partial "github.com/octo.keys: 0 added"
	assert_output --partial "password login left on"
	refute [ -e "${MAC}/sshd_config.d/050-just-bashit.conf" ]
}

@test 'macos sshd: an authorized_keys of blanks and comments is no key' {
	_mac_stubs
	mkdir -p "${HOME}/.ssh"
	printf '\n# a comment\n\n' >"${HOME}/.ssh/authorized_keys"
	run setup-system.sh -s sshd
	assert_success
	assert_output --partial "password login left on"
	refute [ -e "${MAC}/sshd_config.d/050-just-bashit.conf" ]
}

@test 'macos sshd: each added key is named by its fingerprint' {
	_mac_stubs
	run setup-system.sh -s sshd --github-user octo
	assert_success
	assert_output --partial "added $(ssh-keygen -l -f "${MAC}/k1.pub")"
	assert_output --partial "added $(ssh-keygen -l -f "${MAC}/k2.pub")"
}

@test 'macos sshd: no key to log in with leaves password login on' {
	_mac_stubs
	run setup-system.sh -s sshd
	assert_success
	assert_output --partial "password login left on"
	refute [ -e "${MAC}/sshd_config.d/050-just-bashit.conf" ]
}

@test 'macos sshd: Remote Login that stays off is a failure naming the switch' {
	_mac_stubs
	MAC_RL=off MAC_RL_STUCK=1 run setup-system.sh -s sshd --github-user octo
	assert_success
	assert_output --partial "System Settings > General > Sharing > Remote Login"
	assert_output --partial "sshd:    failed (Remote Login still off)"
	refute [ -e "${MAC}/sshd_config.d/050-just-bashit.conf" ]
}

@test 'macos sshd: a drop-in that cannot be written fails the step, not the run' {
	_mac_stubs
	# A directory that is a FILE: the write fails everywhere, as root too
	# and on MSYS, where a 0555 directory is still writable.
	: >"${MAC}/notadir"
	JB_SSHD_CONFIG_D="${MAC}/notadir/sshd_config.d" \
		run setup-system.sh -s sshd,git --github-user octo
	assert_success
	assert_output --partial "sshd:    failed (could not write ${MAC}/notadir/sshd_config.d/050-just-bashit.conf)"
	# The run went on to the next step.
	assert_output --partial "git:     "
}

@test 'macos sshd: a drop-in sshd rejects is removed again' {
	_mac_stubs
	MAC_SSHD_RC=255 run setup-system.sh -s sshd --github-user octo
	assert_success
	assert_output --partial "sshd:    failed (sshd -t rejected the drop-in)"
	refute [ -e "${MAC}/sshd_config.d/050-just-bashit.conf" ]
}

@test 'macos sshd: a dry run changes nothing and says --sshd-allow is Windows-only' {
	_mac_stubs
	MAC_RL=off run setup-system.sh -n -s sshd --github-user octo --sshd-allow 100.64.0.0/10
	assert_success
	assert_output --partial "--sshd-allow is Windows-only"
	assert_output --partial "would add github.com/octo.keys"
	assert_output --partial "would run: "
	assert_output --partial "systemsetup -setremotelogin on"
	assert_output --partial "sshd:    ok (dry run)"
	refute [ -e "${HOME}/.ssh/authorized_keys" ]
	refute [ -e "${MAC}/calls" ]
}

# #225: a Mac with no HostName takes its name from the network, so the box
# key and ssh's %l stopped agreeing. The ssh step pins it first.
@test 'macos ssh: an unset HostName is pinned to LocalHostName, lowercased' {
	command -v ssh-keygen >/dev/null 2>&1 || skip "ssh-keygen not installed"
	_mac_stubs
	run env HOSTNAME=mac-mini.lan setup-system.sh -y -s ssh
	assert_success
	grep -qx "scutil --set HostName matthews-mac-mini" "${MAC}/calls"
	[[ -r "${HOME}/.ssh/matthews-mac-mini.pub" ]]
	[[ ! -e "${HOME}/.ssh/mac-mini" ]]
}

@test 'macos ssh: a HostName already set is kept and names the key' {
	_mac_stubs
	export MAC_HOSTNAME=studio.example.org
	run setup-system.sh -n -s ssh
	assert_success
	assert_output --partial "generating ed25519 key ${HOME}/.ssh/studio"
	# A real run with that key present: nothing is re-pinned.
	mkdir -p "${HOME}/.ssh"
	touch "${HOME}/.ssh/id_ed25519" "${HOME}/.ssh/id_ed25519.pub" \
		"${HOME}/.ssh/studio" "${HOME}/.ssh/studio.pub"
	run setup-system.sh -s ssh
	assert_success
	grep -qxF "    IdentityFile \"${HOME}/.ssh/studio\"" "${HOME}/.ssh/config"
	run grep -q 'scutil --set' "${MAC}/calls"
	assert_failure
}

# zsh never reads bashrc.sh, so the box key reached no agent and git over ssh
# failed on the Mac. ~/.ssh/config names it for github.com instead.
@test 'macos ssh: github.com is pointed at the box key, once' {
	command -v ssh-keygen >/dev/null 2>&1 || skip "ssh-keygen not installed"
	_mac_stubs
	mkdir -p "${HOME}/.ssh"
	printf 'Host box\n    User me\n' >"${HOME}/.ssh/config"
	local cfg="${HOME}/.ssh/config"
	run setup-system.sh -y -s ssh
	assert_success
	grep -qxF "    IdentityFile \"${HOME}/.ssh/matthews-mac-mini\"" "${cfg}"
	run setup-system.sh -y -s ssh
	assert_success
	assert_equal "$(grep -c '^Host github.com$' "${cfg}")" 1
	grep -qxF "    IdentityFile \"${HOME}/.ssh/matthews-mac-mini\"" "${cfg}"
	grep -qx 'Host box' "${cfg}"
	# MSYS has no Unix modes to read back.
	case "${OSTYPE:-}" in
	msys* | cygwin*) ;;
	*) assert_equal "$(stat -c %a "${cfg}" 2>/dev/null || stat -f %Lp "${cfg}")" 600 ;;
	esac
}

@test 'macos ssh: an existing key is the one github.com is pointed at' {
	_mac_stubs
	mkdir -p "${HOME}/.ssh"
	touch "${HOME}/.ssh/id_ed25519" "${HOME}/.ssh/id_ed25519.pub"
	run setup-system.sh -s ssh
	assert_success
	grep -qxF "    IdentityFile \"${HOME}/.ssh/id_ed25519\"" "${HOME}/.ssh/config"
	# Named once, not again as a default.
	assert_equal "$(grep -c IdentityFile "${HOME}/.ssh/config")" 1
	# The box key arriving later replaces the line in place.
	touch "${HOME}/.ssh/matthews-mac-mini" "${HOME}/.ssh/matthews-mac-mini.pub"
	run setup-system.sh -s ssh
	assert_success
	run grep -m1 IdentityFile "${HOME}/.ssh/config"
	assert_output "    IdentityFile \"${HOME}/.ssh/matthews-mac-mini\""
	assert_equal "$(grep -c '^Host github.com$' "${HOME}/.ssh/config")" 1
}

@test 'macos ssh: a Host github.com the user wrote is left alone' {
	_mac_stubs
	mkdir -p "${HOME}/.ssh"
	touch "${HOME}/.ssh/id_ed25519" "${HOME}/.ssh/id_ed25519.pub"
	printf 'Host gitlab.com github.com\n    IdentityFile ~/.ssh/mine\n' >"${HOME}/.ssh/config"
	local before
	before="$(cat "${HOME}/.ssh/config")"
	run setup-system.sh -s ssh
	assert_success
	assert_output --partial "already has a Host github.com entry"
	assert_equal "$(cat "${HOME}/.ssh/config")" "${before}"
}

@test 'macos ssh: a dry run pins nothing and writes no config' {
	_mac_stubs
	mkdir -p "${HOME}/.ssh"
	touch "${HOME}/.ssh/id_ed25519" "${HOME}/.ssh/id_ed25519.pub"
	run setup-system.sh -n -s ssh
	assert_success
	assert_output --partial "scutil --set HostName matthews-mac-mini"
	[[ ! -e "${HOME}/.ssh/config" ]]
	run grep -q 'scutil --set' "${MAC}/calls"
	assert_failure
}

# An IdentityFile for github.com replaces ssh's id_* defaults there, so the
# defaults that exist are listed after the box key: an id_ed25519 GitHub
# knows keeps working whether or not the box key is registered.
@test 'macos ssh: the default keys stay offered to github.com' {
	_mac_stubs
	mkdir -p "${HOME}/.ssh"
	touch "${HOME}/.ssh/id_ed25519" "${HOME}/.ssh/id_ed25519.pub" \
		"${HOME}/.ssh/id_rsa" "${HOME}/.ssh/id_rsa.pub" \
		"${HOME}/.ssh/matthews-mac-mini" "${HOME}/.ssh/matthews-mac-mini.pub"
	STUB_GH=denied run setup-system.sh -s ssh
	assert_success
	run grep IdentityFile "${HOME}/.ssh/config"
	assert_output "$(printf '    IdentityFile "%s"\n' \
		"${HOME}/.ssh/matthews-mac-mini" "${HOME}/.ssh/id_rsa" "${HOME}/.ssh/id_ed25519")"
}

# A dotfile manager's link stays a link: mv would put a plain file there.
@test 'macos ssh: a symlinked ~/.ssh/config is left alone' {
	case "${OSTYPE:-}" in
	msys* | cygwin*) skip "MSYS ln -s copies the file: no symlink to keep" ;;
	*) ;;
	esac
	_mac_stubs
	mkdir -p "${HOME}/.ssh" "${HOME}/dotfiles"
	touch "${HOME}/.ssh/id_ed25519" "${HOME}/.ssh/id_ed25519.pub"
	printf 'Host box\n' >"${HOME}/dotfiles/ssh_config"
	ln -s "${HOME}/dotfiles/ssh_config" "${HOME}/.ssh/config"
	run setup-system.sh -s ssh
	assert_success
	assert_output --partial "is a symlink"
	[[ -L "${HOME}/.ssh/config" ]]
	assert_equal "$(cat "${HOME}/dotfiles/ssh_config")" "Host box"
}

# An orphan begin marker would have the rewrite drop every line after it.
@test 'macos ssh: markers out of order leave ~/.ssh/config as it is' {
	_mac_stubs
	mkdir -p "${HOME}/.ssh"
	touch "${HOME}/.ssh/id_ed25519" "${HOME}/.ssh/id_ed25519.pub"
	local b="# >>> just-bashit: github.com key (setup-system) >>>"
	local e="# <<< just-bashit: github.com key (setup-system) <<<"
	printf '%s\nHost box\n%s\nHost github.com\n%s\n    User me\n' \
		"${e}" "${b}" "${e}" >"${HOME}/.ssh/config"
	local before
	before="$(cat "${HOME}/.ssh/config")"
	run setup-system.sh -s ssh
	assert_success
	assert_output --partial "unpaired just-bashit marker"
	assert_equal "$(cat "${HOME}/.ssh/config")" "${before}"
}

@test 'macos ssh: an unpaired marker leaves ~/.ssh/config as it is' {
	_mac_stubs
	mkdir -p "${HOME}/.ssh"
	touch "${HOME}/.ssh/id_ed25519" "${HOME}/.ssh/id_ed25519.pub"
	printf '%s\nHost github.com\n    IdentityFile x\nHost box\n    User me\n' \
		"# >>> just-bashit: github.com key (setup-system) >>>" >"${HOME}/.ssh/config"
	local before
	before="$(cat "${HOME}/.ssh/config")"
	run setup-system.sh -s ssh
	assert_success
	assert_output --partial "unpaired just-bashit marker"
	assert_equal "$(cat "${HOME}/.ssh/config")" "${before}"
}

@test 'linux ssh: ~/.ssh/config is not touched' {
	export JB_UNAME_S=Linux
	mkdir -p "${HOME}/.ssh"
	touch "${HOME}/.ssh/id_ed25519" "${HOME}/.ssh/id_ed25519.pub"
	run setup-system.sh -s ssh
	assert_success
	[[ ! -e "${HOME}/.ssh/config" ]]
}

@test 'gh-248: -- ends options, and nothing may follow it' {
	run setup-system.sh -n -s bogus --
	assert_failure
	assert_output --partial "unknown step 'bogus'"
	run setup-system.sh -n -- extra
	assert_failure
	assert_output --partial 'Unexpected argument: extra'
}

# ---------------------------------------------------------------------------
# --os-upgrade-no-pass
# ---------------------------------------------------------------------------

# _osup_fixture [ID] -- Linux (OSUP_UNAME overrides) with os-release ID (default debian), a root
# tree under JB_OSUP_ROOT, and stubs that record each call in ${CALLS}:
# sudo runs its command, except `sudo -n -l`, which answers from whether the
# rule is installed (OSUP_RULE_IGNORED=1: as if sudoers.d were not
# included); visudo exits OSUP_VISUDO_EXIT.
_osup_fixture() {
	export JB_OS_RELEASE="${BATS_TEST_TMPDIR}/os-release"
	printf 'ID=%s\n' "${1:-debian}" >"${JB_OS_RELEASE}"
	export JB_OSUP_ROOT="${BATS_TEST_TMPDIR}/root"
	export OSUP_BIN="${JB_OSUP_ROOT}/usr/local/sbin/jb-os-upgrade"
	export OSUP_RULE="${JB_OSUP_ROOT}/etc/sudoers.d/jb-os-upgrade"
	export CALLS="${BATS_TEST_TMPDIR}/calls"
	: >"${CALLS}"
	local stubs="${BATS_TEST_TMPDIR}/osup-stubs"
	mkdir -p "${stubs}"
	cat >"${stubs}/sudo" <<-'EOF2'
		#!/usr/bin/env bash
		echo "sudo $*" >>"${CALLS}"
		if [[ $1 == -n && $2 == -l ]]; then
			[[ -z ${OSUP_RULE_IGNORED:-} && -e ${OSUP_RULE} ]]
			exit
		fi
		exec "$@"
	EOF2
	# CI's distro containers run as root, where there is no one to grant
	# anything; the step is tested as an ordinary user (OSUP_UID overrides).
	cat >"${stubs}/id" <<-'EOF2'
		#!/usr/bin/env bash
		case "$*" in
		-u) echo "${OSUP_UID:-1000}" ;;
		-un) echo osup-tester ;;
		*) exec /usr/bin/id "$@" ;;
		esac
	EOF2
	cat >"${stubs}/visudo" <<-'EOF2'
		#!/usr/bin/env bash
		echo "visudo $*" >>"${CALLS}"
		exit "${OSUP_VISUDO_EXIT:-0}"
	EOF2
	chmod +x "${stubs}"/*
	export PATH="${stubs}:${PATH}"
}

# The cheapest run that still reaches the flag: certs, which skips off WSL.
_osup_run() { run env JB_UNAME_S="${OSUP_UNAME:-Linux}" setup-system.sh -s certs "$@"; }

@test 'os-upgrade-no-pass: without the flag nothing is granted' {
	_osup_fixture
	_osup_run
	assert_success
	refute_output --partial "os-upgrade-no-pass"
	assert [ ! -e "${OSUP_BIN}" ]
	assert [ ! -e "${OSUP_RULE}" ]
}

@test 'os-upgrade-no-pass: installs the upgrader and a rule for exactly it' {
	_osup_fixture
	_osup_run --os-upgrade-no-pass
	assert_success
	assert_output --partial "os-upgrade-no-pass: ok (sudo -n /usr/local/sbin/jb-os-upgrade)"
	run cat "${OSUP_RULE}"
	assert_output "osup-tester ALL=(root) NOPASSWD: /usr/local/sbin/jb-os-upgrade \"\""
	run grep -c 'apt-get' "${OSUP_BIN}"
	assert_output "2"
	assert [ -x "${OSUP_BIN}" ]
	# visudo checked the rule before it went in.
	run grep -c '^visudo -c -q -f ' "${CALLS}"
	assert_output "1"
}

@test 'os-upgrade-no-pass: the upgrader takes no arguments' {
	_osup_fixture arch
	_osup_run --os-upgrade-no-pass
	assert_success
	run grep -x 'pacman -Syu --noconfirm' "${OSUP_BIN}"
	assert_success
	run sh "${OSUP_BIN}" -U evil.pkg.tar.zst
	assert_failure 2
	assert_output --partial "takes no arguments"
}

@test 'os-upgrade-no-pass: a re-run with the rule in effect changes nothing' {
	_osup_fixture
	_osup_run --os-upgrade-no-pass
	: >"${CALLS}"
	_osup_run --os-upgrade-no-pass
	assert_success
	assert_output --partial "os-upgrade-no-pass: ok (unchanged)"
	run grep -v '^sudo -n -l ' "${CALLS}"
	assert_output ""
}

@test 'os-upgrade-no-pass: a rule visudo rejects is never installed' {
	_osup_fixture
	OSUP_VISUDO_EXIT=1 _osup_run --os-upgrade-no-pass
	assert_success
	assert_output --partial "os-upgrade-no-pass: failed (visudo)"
	assert [ ! -e "${OSUP_RULE}" ]
	assert [ ! -e "${OSUP_BIN}" ]
}

@test 'os-upgrade-no-pass: a rule sudo ignores is reported, not trusted' {
	_osup_fixture
	OSUP_RULE_IGNORED=1 _osup_run --os-upgrade-no-pass
	assert_success
	assert_output --partial "os-upgrade-no-pass: failed (rule not in effect)"
}

@test 'os-upgrade-no-pass: as root there is no one to grant' {
	_osup_fixture
	OSUP_UID=0 _osup_run --os-upgrade-no-pass
	assert_success
	assert_output --partial "os-upgrade-no-pass: skipped (root)"
	assert [ ! -e "${OSUP_RULE}" ]
}

@test 'os-upgrade-no-pass: brew needs no sudo, so nothing is written' {
	_osup_fixture
	OSUP_UNAME=Darwin _osup_run --os-upgrade-no-pass
	assert_success
	assert_output --partial "os-upgrade-no-pass: ok (brew needs no sudo)"
	assert [ ! -e "${OSUP_RULE}" ]
}

@test 'os-upgrade-no-pass: dry run prints the installs and writes nothing' {
	_osup_fixture
	_osup_run --os-upgrade-no-pass --dry-run
	assert_success
	assert_output --regexp "would run: (sudo )?install -m 0440 <osup-tester NOPASSWD: /usr/local/sbin/jb-os-upgrade> ${OSUP_RULE}"
	assert [ ! -e "${OSUP_RULE}" ]
	assert [ ! -e "${OSUP_BIN}" ]
}
