# shellcheck disable=SC2154  # BATS_TEST_TMPDIR, PROJECT_ROOT set by common-setup
#
# scripts/fetch-bats.sh -- bats and its helpers, pinned by commit and by the
# sha256 of the archive, in place of the submodules they were. Every case
# serves fixture archives from file:// through JB_BATS_URL, with its own pin
# table in JB_BATS_PINS, so nothing here touches the network.

setup() {
	load 'test_helper/common-setup'
	_common_setup
	SRV="${BATS_TEST_TMPDIR}/srv"
	DEST="${BATS_TEST_TMPDIR}/cache"
	mkdir -p "${SRV}"
	export JB_BATS_URL="file://${SRV}/{repo}-{commit}.tgz"
}

# _archive NAME COMMIT BODY -- a GitHub-shaped archive (one top-level
# NAME-COMMIT/ directory holding marker.txt=BODY); prints its sha256.
_archive() {
	local d="${BATS_TEST_TMPDIR}/src/$1-$2"
	mkdir -p "${d}"
	printf '%s\n' "$3" >"${d}/marker.txt"
	tar -czf "${SRV}/$1-$2.tgz" -C "${BATS_TEST_TMPDIR}/src" "$1-$2"
	sha256sum "${SRV}/$1-$2.tgz" | cut -d' ' -f1
}

# _fetch PINS -- run fetch-bats.sh with PINS as its pin table.
_fetch() {
	run env JB_BATS_PINS="$1" bash "${PROJECT_ROOT}/scripts/fetch-bats.sh" "${DEST}"
}

# A sha256 no archive has.
_zero() { printf '0%.0s' {1..64}; }

@test 'a pinned archive is installed with its .pin, top directory stripped' {
	local sum
	sum="$(_archive one c1 hello)"
	_fetch "one one c1 ${sum}"
	assert_success
	assert [ "$(cat "${DEST}/one/marker.txt")" = hello ]
	assert [ "$(cat "${DEST}/one/.pin")" = c1 ]
}

@test 'an archive that is not the pinned one is refused and installs nothing' {
	_archive one c1 hello >/dev/null
	_fetch "one one c1 $(_zero)"
	assert_failure
	assert_output --partial 'REFUSED one: its archive is not the pinned one'
	assert [ ! -e "${DEST}/one" ]
}

@test 'a refused update keeps the installed project, not half of a new one' {
	local sum
	sum="$(_archive one c1 old)"
	_fetch "one one c1 ${sum}"
	assert_success
	_archive one c2 new >/dev/null
	_fetch "one one c2 $(_zero)"
	assert_failure
	assert [ "$(cat "${DEST}/one/marker.txt")" = old ]
	assert [ "$(cat "${DEST}/one/.pin")" = c1 ]
}

@test 'an installed pin is not fetched again' {
	local sum
	sum="$(_archive one c1 hello)"
	_fetch "one one c1 ${sum}"
	assert_success
	rm "${SRV}/one-c1.tgz"
	_fetch "one one c1 ${sum}"
	assert_success
	refute_output --partial 'fetch-bats: one'
}

@test 'a moved pin is fetched again' {
	local sum
	sum="$(_archive one c1 old)"
	_fetch "one one c1 ${sum}"
	sum="$(_archive one c2 new)"
	_fetch "one one c2 ${sum}"
	assert_success
	assert [ "$(cat "${DEST}/one/marker.txt")" = new ]
	assert [ "$(cat "${DEST}/one/.pin")" = c2 ]
}

@test 'a failed download fails the run but not the other projects' {
	local sum
	sum="$(_archive two c1 hello)"
	_fetch $'one one c9 '"$(_zero)"$'\ntwo two c1 '"${sum}"
	assert_failure
	assert_output --partial 'could not download'
	assert [ "$(cat "${DEST}/two/.pin")" = c1 ]
}

@test 'the real pin table names the three projects at full commits and sha256s' {
	run awk '
		/^readonly PINS|^PINS="/ { on = 1; next }
		on && /^"$/ { exit }
		on && NF {
			ok = ($3 ~ /^[0-9a-f]{40}$/ && $4 ~ /^[0-9a-f]{64}$/)
			print $1, (ok ? "ok" : "BAD")
		}' "${PROJECT_ROOT}/scripts/fetch-bats.sh"
	assert_success
	assert_output $'bats-core ok\nbats-support ok\nbats-assert ok'
}
