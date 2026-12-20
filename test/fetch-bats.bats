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
	# No fallback unless a case names one, whatever the script pins.
	export JB_BATS_IMAGE=""
	# A stand-in docker: `create` prints an id, `cp ID:/NAME OUT` copies
	# ${IMG}/NAME, `rm` succeeds. IMG is the image's filesystem.
	IMG="${BATS_TEST_TMPDIR}/img"
	mkdir -p "${IMG}" "${BATS_TEST_TMPDIR}/bin"
	cat >"${BATS_TEST_TMPDIR}/bin/docker" <<STUB
#!/usr/bin/env bash
case "\$1" in
create) echo fake-cid ;;
cp) src="\${2#fake-cid:/}"; [[ -d "${IMG}/\$src" ]] && cp -r "${IMG}/\$src" "\$3" ;;
rm) : ;;
*) exit 2 ;;
esac
STUB
	chmod +x "${BATS_TEST_TMPDIR}/bin/docker"
	export JB_BATS_DOCKER="${BATS_TEST_TMPDIR}/bin/docker"
}

# A fallback image pinned by digest (the stand-in docker ignores the name).
DIGEST_IMAGE="ghcr.io/example/bats-pinned@sha256:$(printf 'a%.0s' {1..64})"

# _image_tree NAME PIN BODY -- NAME in the image: marker.txt=BODY, .pin=PIN.
_image_tree() {
	mkdir -p "${IMG}/$1"
	printf '%s\n' "$3" >"${IMG}/$1/marker.txt"
	printf '%s\n' "$2" >"${IMG}/$1/.pin"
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

# The container fallback: a download that fails or is refused comes from an
# image pinned by digest, and only when its .pin names the pinned commit.
@test 'a failed download comes from the pinned fallback image' {
	_image_tree one c1 from-image
	JB_BATS_IMAGE="${DIGEST_IMAGE}" _fetch "one one c1 $(_zero)"
	assert_success
	assert_output --partial 'one from the fallback image sha256:'
	assert [ "$(cat "${DEST}/one/marker.txt")" = from-image ]
	assert [ "$(cat "${DEST}/one/.pin")" = c1 ]
}

@test 'a refused archive comes from the fallback image too' {
	_archive one c1 tampered >/dev/null
	_image_tree one c1 from-image
	JB_BATS_IMAGE="${DIGEST_IMAGE}" _fetch "one one c1 $(_zero)"
	assert_success
	assert_output --partial 'REFUSED one: its archive is not the pinned one'
	assert [ "$(cat "${DEST}/one/marker.txt")" = from-image ]
}

@test "an image tree whose .pin is not the pinned commit is refused" {
	_image_tree one c0 stale
	JB_BATS_IMAGE="${DIGEST_IMAGE}" _fetch "one one c1 $(_zero)"
	assert_failure
	assert_output --partial "REFUSED one from ${DIGEST_IMAGE}: its .pin is not c1"
	assert [ ! -e "${DEST}/one" ]
}

@test 'a fallback image named by tag, not digest, is refused' {
	_image_tree one c1 from-image
	JB_BATS_IMAGE=ghcr.io/example/bats-pinned:latest _fetch "one one c1 $(_zero)"
	assert_failure
	assert_output --partial 'not pinned by digest'
	assert [ ! -e "${DEST}/one" ]
}

@test 'with no fallback image pinned, a failed download says so' {
	_fetch "one one c1 $(_zero)"
	assert_failure
	assert_output --partial 'no fallback: no image is pinned yet'
}

@test 'with no docker or podman, the fallback says so' {
	JB_BATS_DOCKER=no-such-docker JB_BATS_IMAGE="${DIGEST_IMAGE}" \
		_fetch "one one c1 $(_zero)"
	assert_failure
	assert_output --partial 'no docker or podman'
}

# --check-image: what CI runs on the image it builds, before it is published.
@test '--check-image passes an image holding the trees byte for byte' {
	local sum
	sum="$(_archive one c1 hello)"
	_fetch "one one c1 ${sum}"
	cp -r "${DEST}/one" "${IMG}/one"
	run env JB_BATS_PINS="one one c1 ${sum}" \
		bash "${PROJECT_ROOT}/scripts/fetch-bats.sh" --check-image local/x "${DEST}"
	assert_success
	assert_output --partial "local/x /one is ${DEST}/one at c1"
}

@test '--check-image fails an image whose tree differs by one file' {
	local sum
	sum="$(_archive one c1 hello)"
	_fetch "one one c1 ${sum}"
	cp -r "${DEST}/one" "${IMG}/one"
	printf 'extra\n' >"${IMG}/one/planted.sh"
	run env JB_BATS_PINS="one one c1 ${sum}" \
		bash "${PROJECT_ROOT}/scripts/fetch-bats.sh" --check-image local/x "${DEST}"
	assert_failure
	assert_output --partial 'local/x /one is NOT'
}

# --check-pinned: the pinned image is locked to the pins.
_check_pinned() {
	run env JB_BATS_PINS="$1" bash "${PROJECT_ROOT}/scripts/fetch-bats.sh" \
		--check-pinned "${DEST}"
}

@test '--check-pinned passes a pinned image that holds the pinned trees' {
	local sum
	sum="$(_archive one c1 hello)"
	_fetch "one one c1 ${sum}"
	cp -r "${DEST}/one" "${IMG}/one"
	JB_BATS_IMAGE="${DIGEST_IMAGE}" _check_pinned "one one c1 ${sum}"
	assert_success
	assert_output --partial "${DIGEST_IMAGE} /one is ${DEST}/one at c1"
}

@test '--check-pinned fails when a pin moved and the image did not' {
	local sum
	_archive one c1 old >/dev/null
	_image_tree one c1 old
	sum="$(_archive one c2 new)"
	_fetch "one one c2 ${sum}"
	JB_BATS_IMAGE="${DIGEST_IMAGE}" _check_pinned "one one c2 ${sum}"
	assert_failure
	assert_output --partial "its .pin is not c2"
}

@test '--check-pinned refuses a pinned image named by tag' {
	JB_BATS_IMAGE=ghcr.io/example/bats-pinned:latest _check_pinned "one one c1 $(_zero)"
	assert_failure
	assert_output --partial 'not pinned by digest'
}

@test '--check-pinned with nothing pinned says so and passes' {
	_check_pinned "one one c1 $(_zero)"
	assert_success
	assert_output --partial 'no fallback image is pinned yet'
}

# The CI home of both checks: `make bats-image` must run them, or the image
# is built and never compared with anything.
@test 'make bats-image checks the built image and the pinned one' {
	run make -s -n -C "${PROJECT_ROOT}" bats-image
	assert_success
	assert_output --regexp 'fetch-bats\.sh --check-image [^ ]+ \.cache/bats'
	assert_output --regexp 'fetch-bats\.sh --check-pinned \.cache/bats'
}
