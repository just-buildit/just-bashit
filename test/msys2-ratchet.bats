#!/usr/bin/env bats
# bats file_tags=lint
# MSYS2 support is being removed (native Windows is pwsh + clang-cl). Existing
# MSYS2/MinGW/Cygwin branches in the shipped bash may only shrink: this counts
# every occurrence of a name for one, per shipped bash file, and compares with
# test/msys2-ratchet.counts. A new branch fails; so does a removed one that
# left the count stale, so the number is lowered in the same change that
# lowers the code.
#
# Case-insensitive and per OCCURRENCE (grep -o): a branch appended to a line
# that already matched still counts, and `msys`, `mingw`, `cygpath` and
# `ucrt64` are caught as well as the uppercase uname patterns.

# shellcheck disable=SC2154  # PROJECT_ROOT is set by common-setup
load 'test_helper/common-setup'

setup() { _common_setup; }

PATTERN='mingw|msys|cygwin|cygpath|ucrt64'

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

# A missing file is an error, never a zero: a count that quietly reads 0
# would pass every comparison below.
_count() {
	local f="${PROJECT_ROOT}/src/just_bashit/${1}" n
	[[ -f ${f} ]] || {
		echo "ratchet: no such file ${f}" >&2
		return 1
	}
	n="$(grep -oiE "${PATTERN}" "${f}" | wc -l)"
	printf '%s\n' "${n//[[:space:]]/}"
}

_rows() { grep -vE '^(#|$)' "${PROJECT_ROOT}/test/msys2-ratchet.counts"; }

@test 'msys2 ratchet: every bash file with an MSYS2 branch is in the counts file' {
	local f bad="" listed
	listed="$(_rows | cut -d' ' -f1)"
	[[ -n ${listed} ]] || fail "test/msys2-ratchet.counts has no rows"
	while IFS= read -r f; do
		[[ "$(_count "${f}")" -gt 0 ]] || continue
		grep -qxF "${f}" <<<"${listed}" || bad+="${f} has MSYS2 names and no row"$'\n'
	done < <(_shipped_bash)
	[[ -z ${bad} ]] || fail "${bad}"
}

@test 'msys2 ratchet: no file has more MSYS2 names than recorded, or fewer' {
	local f want have bad=""
	while read -r f want; do
		have="$(_count "${f}")"
		if [[ ${have} -gt ${want} ]]; then
			bad+="${f}: ${have} MSYS2 names, recorded ${want} -- no new MSYS2 branches"$'\n'
		elif [[ ${have} -lt ${want} ]]; then
			bad+="${f}: ${have} MSYS2 names, recorded ${want} -- lower the number in test/msys2-ratchet.counts"$'\n'
		fi
	done < <(_rows)
	[[ -z ${bad} ]] || fail "${bad}"
}

@test 'msys2 ratchet: the scan sees the extensionless bash too' {
	_shipped_bash | grep -qxF just-runit
}
