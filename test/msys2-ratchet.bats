#!/usr/bin/env bats
# bats file_tags=lint
# MSYS2 support is being removed (native Windows is pwsh + clang-cl). Existing
# MSYS2/MinGW/Cygwin branches in the shipped bash may only shrink: this counts
# the lines naming one per file and compares with test/msys2-ratchet.counts.
# A new branch fails; so does a removed one that left the count stale, so the
# number is lowered in the same change that lowers the code.

# shellcheck disable=SC2154  # PROJECT_ROOT is set by common-setup
load 'test_helper/common-setup'

setup() { _common_setup; }

PATTERN='MINGW|MSYS|CYGWIN|msys2'

# A missing file is an error, never a zero: a count that quietly reads 0
# would pass every comparison below.
_count() {
	local f="${PROJECT_ROOT}/src/just_bashit/${1}" n
	[[ -f ${f} ]] || { echo "ratchet: no such file ${f}" >&2; return 1; }
	n="$(grep -cE "${PATTERN}" "${f}" || true)"
	printf '%s\n' "${n}"
}

@test 'msys2 ratchet: every bash file with an MSYS2 branch is in the counts file' {
	local f bad="" listed
	listed="$(grep -vE '^(#|$)' "${PROJECT_ROOT}/test/msys2-ratchet.counts" | cut -d' ' -f1)"
	for f in "${PROJECT_ROOT}"/src/just_bashit/*.sh; do
		f="${f##*/}"
		[[ "$(_count "${f}")" -gt 0 ]] || continue
		grep -qxF "${f}" <<<"${listed}" || bad+="${f} has MSYS2 lines and no row"$'\n'
	done
	[[ -z ${bad} ]] || fail "${bad}"
}

@test 'msys2 ratchet: no file has more MSYS2 lines than recorded, or fewer' {
	local f want have bad=""
	while read -r f want; do
		have="$(_count "${f}")"
		if [[ ${have} -gt ${want} ]]; then
			bad+="${f}: ${have} lines name MSYS2, recorded ${want} -- no new MSYS2 branches"$'\n'
		elif [[ ${have} -lt ${want} ]]; then
			bad+="${f}: ${have} lines, recorded ${want} -- lower the number in test/msys2-ratchet.counts"$'\n'
		fi
	done < <(grep -vE '^(#|$)' "${PROJECT_ROOT}/test/msys2-ratchet.counts")
	[[ -z ${bad} ]] || fail "${bad}"
}
