#!/usr/bin/env bats
# shellcheck disable=SC2154  # BATS_TEST_TMPDIR, PROJECT_ROOT set by common-setup
load 'test_helper/common-setup'
_common_setup

# ---------------------------------------------------------------------------
# redirect-site.sh -- deploy-docs turns every built page into a redirect to
# the same page on just-runit's site (just-bashit#308).
# ---------------------------------------------------------------------------

T="https://just-buildit.github.io/just-runit/"

setup() {
	S="${BATS_TEST_TMPDIR}/site"
	mkdir -p "${S}/setup-system" "${S}/libraries/pkg" "${S}/assets"
	for f in index.html 404.html setup-system/index.html \
		libraries/pkg/index.html; do
		echo "<p>old page</p>" >"${S}/${f}"
	done
	echo '{"x":1}' >"${S}/coverage-badge.json"
	echo 'body{}' >"${S}/assets/site.css"
}

_rs() { bash "${PROJECT_ROOT}/scripts/redirect-site.sh" "$@"; }

@test "each page redirects to the same path on the target" {
	run _rs "${S}" "${T}"
	assert_success
	assert_output --partial "4 page(s)"
	run grep -c 'url=https://just-buildit.github.io/just-runit/setup-system/"' \
		"${S}/setup-system/index.html"
	assert_output 1
	run grep -c 'href="https://just-buildit.github.io/just-runit/libraries/pkg/"' \
		"${S}/libraries/pkg/index.html"
	assert_output 2
	run grep -c 'url=https://just-buildit.github.io/just-runit/"' "${S}/index.html"
	assert_output 1
	run grep -c 'url=https://just-buildit.github.io/just-runit/"' "${S}/404.html"
	assert_output 1
}

@test "no page keeps its old content" {
	_rs "${S}" "${T}"
	run grep -rl "old page" "${S}"
	assert_failure
}

@test "the fragment is carried by the script line" {
	_rs "${S}" "${T}"
	run grep -c 'location.replace("https://just-buildit.github.io/just-runit/setup-system/" + location.hash)' \
		"${S}/setup-system/index.html"
	assert_output 1
}

@test "files that are not HTML are left as built" {
	_rs "${S}" "${T}"
	assert_equal "$(cat "${S}/coverage-badge.json")" '{"x":1}'
	assert_equal "$(cat "${S}/assets/site.css")" 'body{}'
}

@test "a target that is not https with a trailing slash is refused" {
	run _rs "${S}" "http://just-buildit.github.io/just-runit/"
	assert_failure 2
	run _rs "${S}" "https://just-buildit.github.io/just-runit"
	assert_failure 2
	run grep -rl "old page" "${S}/index.html"
	assert_success
}

@test "a target that could break out of the HTML is refused" {
	run _rs "${S}" 'https://x.example/"><script>/'
	assert_failure 2
	assert_output --partial "quote, bracket"
}

@test "a site with no pages is an error, not a silent pass" {
	run _rs "${BATS_TEST_TMPDIR}/empty-does-not-exist" "${T}"
	assert_failure 2
	mkdir "${BATS_TEST_TMPDIR}/empty"
	run _rs "${BATS_TEST_TMPDIR}/empty" "${T}"
	assert_failure 1
}

# The execution home: deploy-docs must run it after every step that writes
# into site/ and before the upload, or the old site keeps publishing.
@test "deploy-docs runs it just before uploading the site" {
	ci="${PROJECT_ROOT}/.github/workflows/ci.yml"
	run grep -n 'bash scripts/redirect-site.sh site https://just-buildit.github.io/just-runit/$' "${ci}"
	assert_success
	rs=${output%%:*}
	up=$(grep -n 'uses: actions/upload-pages-artifact' "${ci}" | cut -d: -f1)
	mv_=$(grep -n 'name: Move badge JSON to site root' "${ci}" | cut -d: -f1)
	[ "${rs}" -gt "${mv_}" ]
	[ "${rs}" -lt "${up}" ]
}
