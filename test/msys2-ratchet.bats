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

# --- the docs: zero ------------------------------------------------------------

DOCS_PATTERN='ucrt|msys|mingw|git[[:space:]-]*bash|cygwin|cygpath'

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
	# Not `! grep`: a negated command that is not the last one never fails a
	# bats test (shellcheck SC2314), so the exclusion would be asserted by nothing.
	if grep -qxF docs/changelog.md <<<"${files}"; then
		fail "docs/changelog.md is history and must not be scanned"
	fi
}

@test 'msys2 ratchet: the docs and README name no MSYS2, UCRT, MinGW, Git Bash or Cygwin' {
	local f hits bad=""
	while IFS= read -r f; do
		# Folded to one line first: mdformat wraps prose, so a phrase can
		# break across a line ("Git" / "Bash") and a per-line grep misses it.
		# The line number is lost, so the hit is shown with its context.
		hits="$(tr '\n' ' ' <"${PROJECT_ROOT}/${f}" | grep -oiE ".{0,30}(${DOCS_PATTERN}).{0,30}" || true)"
		[[ -z ${hits} ]] || bad+="${f}:"$'\n'"${hits}"$'\n'
	done < <(_docs_files)
	[[ -z ${bad} ]] || fail "docs must not name MSYS2, UCRT64, MinGW, Git Bash or Cygwin (history goes in the changelog):"$'\n'"${bad}"
}
