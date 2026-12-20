#!/usr/bin/env bash

# The repo root, read here at load time, where BASH_SOURCE[0] is this file
# (inside a test it can be bats' preprocessed copy; see below).
_JB_REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

_common_setup() {
	# From the pinned download (scripts/fetch-bats.sh). `make test` sets
	# BATS_LIB_PATH; bats run by hand finds them in the repo's .cache/bats.
	: "${BATS_LIB_PATH:=$_JB_REPO_ROOT/.cache/bats}"
	bats_load_library bats-support
	bats_load_library bats-assert
	# get the containing directory of this file
	# use $BATS_TEST_FILENAME instead of ${BASH_SOURCE[0]} or $0,
	# as those will point to the bats executable's location or the preprocessed file respectively
	# shellcheck disable=SC2154
	PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." >/dev/null 2>&1 && pwd)"
	# make executables in src/just_bashit/ visible to PATH
	PATH="$PROJECT_ROOT/src/just_bashit:$PATH"
	export HELP_REGEX='Usage:'               # Check each script/function at least has usage.
	export BASH_XTRACEFD=${BASH_XTRACEFD:-2} # Use kcov's pipe fd when running under kcov; else stderr.
}

# _hide_windows_path NAME... — take every directory on a Windows drive mount
# off PATH, then fail if any NAME is still reachable.
#
# For a test that fakes "WSL with Windows' PATH left out" by moving its stub
# out of PATH. On a real WSL box with interop, Windows' own System32 is on
# PATH as well, so the real powershell.exe answered instead of the stub: the
# sshd test drove the genuine elevated setup and raised a UAC prompt on the
# desktop (Debian 13 WSL2, 2026-10-03). CI never saw it, since a Linux
# runner has no Windows drive mounted.
#
# The drives come from the REAL /proc/mounts, never JB_PROC_MOUNTS: that one
# is the test's fake, and the danger is the machine's own C:. The check runs
# before the script under test, so a failure here has driven nothing.
_hide_windows_path() {
	local roots root dir keep name kept=""
	roots="$(awk '$3 == "drvfs" || $4 ~ /(^|,)aname=drvfs/ { print $2 }' \
		/proc/mounts 2>/dev/null || true)"
	local IFS=:
	for dir in ${PATH}; do
		keep=1
		while IFS= read -r root; do
			[[ -n ${root} && ${dir} == "${root}"/* ]] && keep=0
		done <<<"${roots}"
		[[ ${keep} -eq 1 ]] && kept="${kept:+${kept}:}${dir}"
	done
	export PATH="${kept}"
	for name in "$@"; do
		if command -v "${name}" >/dev/null 2>&1; then
			echo "a real ${name} is still on PATH ($(command -v "${name}")); refusing to run" >&2
			return 1
		fi
	done
}

# _bin_without NAME... -- print a directory of symlinks to every program in
# /usr/local/bin, /usr/bin and /bin EXCEPT the named ones. Set PATH to it
# (plus what the test needs) to run as if they were not installed. Editing
# PATH cannot hide a program -- /bin is /usr/bin on Debian, and arch keeps
# pacman in /usr/bin -- but a PATH naming only this directory can. NAME.exe
# is skipped too: MSYS2's pacman is /usr/bin/pacman.exe, and bash finds it
# by the bare name, so skipping only "pacman" hides nothing there.
#
# On MSYS2 the entries are HARD links, falling back to native symlinks. Its
# `ln -s` copies by default (MSYS unset), and from msys2-runtime 3.6.11 a
# copied program does not start at all -- exit 127, no output, with or
# without its DLLs beside it -- while a hard link or a native symlink to the
# same file runs. Measured on the windows-2025 runner, 2026-10-25; that
# copy-shaped farm is what kept tests 270 and 370 red from 2026-10-16.
#
# curl, wget and ping are linked to the egress trap's shims (setup_suite.bash)
# rather than the real tools, so a PATH of only this directory is fenced too.
_bin_without() {
	# shellcheck disable=SC2154  # BATS_TEST_TMPDIR is bats'
	local bin="${BATS_TEST_TMPDIR}/bin-without" dir prog name skip
	mkdir -p "${bin}"
	for prog in "${JB_EGRESS_TRAP:?test/setup_suite.bash did not run}"/*; do
		name="${prog##*/}"
		for skip in "$@"; do
			[[ ${name} == "${skip}" ]] && continue 2
		done
		cp "${prog}" "${bin}/${name}"
	done
	for dir in /usr/local/bin /usr/bin /bin; do
		[[ -d ${dir} ]] || continue
		for prog in "${dir}"/*; do
			name="${prog##*/}"
			for skip in "$@"; do
				[[ ${name} == "${skip}" || ${name} == "${skip}.exe" ]] &&
					continue 2
			done
			[[ -e "${bin}/${name}" || -e "${JB_EGRESS_TRAP}/${name%.exe}" ]] &&
				continue
			case "$(uname -s)" in
			MINGW* | MSYS*)
				ln "${prog}" "${bin}/${name}" 2>/dev/null ||
					MSYS=winsymlinks:nativestrict ln -s "${prog}" "${bin}/${name}"
				;;
			*) ln -s "${prog}" "${bin}/${name}" ;;
			esac
		done
	done
	printf '%s\n' "${bin}"
}

# _serve_fixtures DIR -- answer every just-runit fetch from DIR, offline.
#
# Puts a curl first on PATH that, for `curl ... -o DEST URL`, copies
# DIR/<the URL's last path segment> to DEST. When DIR has no such file it
# answers as a real curl does a 404: with --fail it exits 22 and writes
# nothing, without it the error page lands in DEST and the exit is 0 -- so a
# fetch that forgot --fail caches a page, here as on the live site. A
# DIR/<segment>.curl-exit file holding a number N makes the fetch fail as an
# unreachable host does, exit N with curl's message on stderr, whatever else
# is in DIR. A `--head -w ...` probe prints 200 or 404 by the same lookup.
# A call with no URL (just-runit's probe for --retry-all-errors) succeeds and
# does nothing. `curl -V` prints ${JB_CURL_BANNER}, an OpenSSL curl's first
# line by default: a Schannel one there is how a test is Git for Windows'
# curl to _curl_tls_init (test/curl-tls.bats). Every URL asked for is
# appended to ${JB_FIXTURES_LOG}.
#
# just-runit fetches only https:// -- it refuses http:// and file:// -- so a
# local server cannot stand in for the network; replacing curl is the seam
# fetch.bats uses. The fixtures are keyed by the last segment alone and the
# fetches are cached by URL, so a test that serves two answers for one name
# gives each its own DIR, URL and XDG_CACHE_HOME.
_serve_fixtures() {
	local bin="${BATS_TEST_TMPDIR}/fixture-curl"
	mkdir -p "${bin}"
	export JB_FIXTURES_LOG="${bin}.urls"
	# The log's path is baked in, as setup_suite does for the trap, so a
	# test that runs jbx under `env -i` still logs.
	{
		echo '#!/usr/bin/env bash'
		printf 'log=%q\n' "${JB_FIXTURES_LOG}"
		cat <<-'EOF'
			dest="" url="" fail=0 head=0
			while [[ $# -gt 0 ]]; do
				case "${1}" in
				-o)
					dest="${2}"
					shift 2
					continue
					;;
				-V | --version)
					printf '%s\n' "${JB_CURL_BANNER:-curl 8.0.0 (x86_64-pc-linux-gnu) libcurl/8.0.0 OpenSSL/3.0.0}"
					exit 0
					;;
				--fail) fail=1 ;;
				--head) head=1 ;;
				https://*) url="${1}" ;;
				esac
				shift
			done
			[[ -n ${url} ]] || exit 0
			echo "${url}" >>"${log}"
			f="${JB_FIXTURES}/${url##*/}"
			if [[ -f "${f}.curl-exit" ]]; then
				host="${url#https://}"
				echo "curl: ($(<"${f}.curl-exit")) Could not resolve host: ${host%%/*}" >&2
				exit "$(<"${f}.curl-exit")"
			fi
			if ((head == 1)); then
				[[ -f ${f} ]] && printf 200 || printf 404
				exit 0
			fi
			[[ -n ${dest} ]] || exit 0
			if [[ ! -f ${f} ]]; then
				if ((fail == 1)); then
					echo 'curl: (22) The requested URL returned error: 404' >&2
					exit 22
				fi
				echo '<html><body>404 Not Found</body></html>' >"${dest}"
				exit 0
			fi
			cp "${f}" "${dest}"
		EOF
	} >"${bin}/curl"
	chmod +x "${bin}/curl"
	export JB_FIXTURES="${1}" PATH="${bin}:${PATH}"
}

# _tty CMD... -- run CMD with stdin and stdout on a real pseudo-terminal,
# by script(1): util-linux's on Linux and MSYS2, the BSD one on macOS.
_tty() {
	local cmd
	printf -v cmd '%q ' "$@"
	if script --version 2>/dev/null | grep -q util-linux; then
		SHELL="$(command -v bash)" script -qec "${cmd}" /dev/null
	else
		script -q /dev/null "$@"
	fi
}
