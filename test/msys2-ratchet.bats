#!/usr/bin/env bats
# bats file_tags=lint
# MSYS2, MinGW, Cygwin and ucrt64 are gone from the shipped bash: native
# Windows is PowerShell (pwsh + clang-cl), and bash runs on Linux, macOS and
# WSL. This holds the count at ZERO -- it was a shrinking per-file count while
# the branches were being removed -- so a new MSYS2 branch cannot come back.
#
# Case-insensitive and per OCCURRENCE (grep -o), so `msys`, `mingw`,
# `cygpath` and `ucrt64` are caught as well as the uppercase uname patterns,
# and a name appended to a line that already matched still counts. The
# bash host detects a Windows uname by its `_NT-` form (every environment
# reports <ENV>_NT-<version>), which names none of them.

# shellcheck disable=SC2154  # PROJECT_ROOT is set by common-setup
load 'test_helper/common-setup'

setup() { _common_setup; }

PATTERN='mingw|msys|cygwin|cygpath|ucrt64|git[ -]?bash'

# _shipped_bash -- the bash files in src/just_bashit: *.sh, and anything else
# whose first line is a bash/sh shebang (jbx's just-runit has no extension).
_shipped_bash() {
	local f
	for f in "${PROJECT_ROOT}"/src/just_bashit/*; do
		[[ -f ${f} ]] || continue
		if [[ ${f} == *.sh ]] || head -n1 "${f}" | grep -qE '^#!.*(ba)?sh'; then
			printf '%s\n' "${f##*/}"
		fi
	done
}

@test 'msys2 ratchet: the scan sees the extensionless bash too' {
	_shipped_bash | grep -qxF just-runit
}

@test 'msys2 ratchet: no shipped bash file names MSYS2, MinGW, Cygwin, cygpath, ucrt64 or Git Bash' {
	local f hits bad=""
	while IFS= read -r f; do
		hits="$(grep -niE "${PATTERN}" "${PROJECT_ROOT}/src/just_bashit/${f}" || true)"
		[[ -z ${hits} ]] || bad+="${f}:"$'\n'"${hits}"$'\n'
	done < <(_shipped_bash)
	[[ -z ${bad} ]] || fail "native Windows is PowerShell; these bash files still name a retired platform:"$'\n'"${bad}"
}
