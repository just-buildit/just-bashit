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
#
# The docs are held to ZERO, not a shrinking count: native Windows is
# PowerShell, and a live doc, the README or the site config that names MSYS2,
# UCRT64, MinGW, Git Bash or Cygwin sends a reader down a path that no longer
# exists. The changelogs are history and are not scanned; anything that must
# say a platform was retired belongs there.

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

# --- the docs: zero ------------------------------------------------------------

DOCS_PATTERN='ucrt|msys|mingw|git bash|cygwin|cygpath'

# _docs_files -- every text file of the site and the README, relative to the
# project root: docs/ (but not its changelog), README.md and the site config.
_docs_files() {
	local f
	cd "${PROJECT_ROOT}" || return 1
	find docs -type f \( -name '*.md' -o -name '*.txt' -o -name '*.yml' \
		-o -name '*.yaml' -o -name '*.toml' -o -name '*.html' \) |
		grep -vxF docs/changelog.md | sort
	for f in README.md zensical.toml mkdocs.yml; do
		[[ -f ${f} ]] && printf '%s\n' "${f}"
	done
	return 0
}

@test 'msys2 ratchet: the docs scan reads the README, the site config and the docs' {
	local files
	files="$(_docs_files)"
	grep -qxF README.md <<<"${files}"
	grep -qxF docs/index.md <<<"${files}"
	grep -qxF docs/setup-system.md <<<"${files}"
	grep -qxF zensical.toml <<<"${files}"
	! grep -qxF docs/changelog.md <<<"${files}"
}

@test 'msys2 ratchet: the docs and README name no MSYS2, UCRT, MinGW, Git Bash or Cygwin' {
	local f hits bad=""
	while IFS= read -r f; do
		hits="$(grep -niE "${DOCS_PATTERN}" "${PROJECT_ROOT}/${f}" || true)"
		[[ -z ${hits} ]] || bad+="${f}:"$'\n'"${hits}"$'\n'
	done < <(_docs_files)
	[[ -z ${bad} ]] || fail "docs must not name MSYS2, UCRT64, MinGW, Git Bash or Cygwin (history goes in the changelog):"$'\n'"${bad}"
}
