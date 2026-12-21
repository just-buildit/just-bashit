#!/usr/bin/env bash
# ############################################################################
# fetch-bats.sh -- repo tooling, not a shipped library.                      #
# ############################################################################
# Usage: fetch-bats.sh [DIR]                                                 #
#                                                                            #
# Puts bats-core, bats-support and bats-assert in DIR (default .cache/bats), #
# each at the commit pinned below, from that commit's GitHub source archive, #
# and refuses any archive whose sha256 is not the pinned one. They were git  #
# submodules, which broke three ways: a plain clone left them empty, so      #
# `make test` died on a missing test/bats/bin/bats; a checkout without       #
# `submodules: recursive` failed CI the same way (#258), which needed a gate #
# of its own; and the suite wrote inside them, dirtying the tree (#111).     #
# DIR is gitignored, so nothing here is tracked or can be dirtied.           #
#                                                                            #
# Re-running is cheap: a project whose DIR/<name>/.pin already names its     #
# pinned commit is left alone, so only a changed pin fetches. A refused      #
# archive installs nothing, and an install happens in a temp dir first and   #
# is moved into place whole, so DIR never holds half a project.             #
#                                                                            #
# JB_BATS_URL overrides the archive URL, with {repo} and {commit} filled in, #
# and JB_BATS_PINS the table below: test/fetch-bats.bats serves fixture      #
# archives from file:// with them.                                           #
#                                                                            #
# When a download fails or is refused, the project comes from FALLBACK_IMAGE #
# instead (docker or podman): an image pinned by digest holding exactly      #
# these trees, accepted only when its .pin names the pinned commit.          #
# `fetch-bats.sh --check-image IMAGE [DIR]` requires an image to hold DIR's   #
# trees byte for byte; CI's bats-image job builds one and runs it.           #
#                                                                            #
# To move a pin: set the commit, run this once, and copy the sha256 it       #
# refuses with ("got ...") into the table, after checking that commit is the #
# one you meant, and empty FALLBACK_IMAGE in the same change: CI's         #
# `--check-pinned` refuses an image that no longer matches the pins. Pin the #
# digest the next release's bats-image job reports.                         #
# ############################################################################

set -euo pipefail

# name  repo (github.com/<repo>)  commit  sha256 of its source archive
#
# The commits the submodules pinned when they were removed:
# bats-core v1.13.0-8, bats-support v0.3.0-37, bats-assert v2.2.4-2.
# Each archive was fetched twice, 2026-12-20, with the same sha256.
PINS="
bats-core     bats-core/bats-core     33ae8862cd058e004f9f04e1f9ad6197763a1cb2 e7f8a63533f37f863129ad5e264ac77b585fcc1f94fd9bb4d1b95e88677821e5
bats-support  bats-core/bats-support  0954abb9925cad550424cebca2b99255d4eabe96 0d5d88bfb54e98967e6168fcc604b2cd46e8ddee80db70ce2d8a4c6fe1bf5f75
bats-assert   bats-core/bats-assert   697471b7a89d3ab38571f38c6c7c4b460d1f5e35 826f32815740297e648741f62486b7746f3b8e3c4ac9ae0be899dbd3c536bfea
"

# The fallback: an image holding exactly the three trees above, each with
# its .pin, built from docker/bats-pinned/Dockerfile and pushed by
# release.yml's bats-image job on each release. Pinned BY DIGEST, which is the
# content's own hash, so it is as verified as the sha256s above. This one is
# v0.18.0's (release run 50710609901); a pin move empties it until the next
# release publishes a new image.
FALLBACK_IMAGE="ghcr.io/just-buildit/bats-pinned@sha256:c80fad74d0e1d9148ea9d370de4ced84b3faf55fe5499118e49aeebf06b5b14b"

if [[ -n "${JB_BATS_PINS:-}" ]]; then PINS="$JB_BATS_PINS"; fi
if [[ -n "${JB_BATS_IMAGE+set}" ]]; then FALLBACK_IMAGE="$JB_BATS_IMAGE"; fi
readonly PINS FALLBACK_IMAGE

check_image=""
if [[ "${1:-}" == "--check-image" ]]; then
	check_image="${2:?usage: fetch-bats.sh --check-image IMAGE [DIR]}"
	shift 2
elif [[ "${1:-}" == "--check-pinned" ]]; then
	# The pinned FALLBACK_IMAGE, checked as --check-image would: this keeps
	# it locked to the pins above. Moving a pin means emptying FALLBACK_IMAGE
	# in the same change, until a release publishes the image that matches.
	shift
	if [[ -z "$FALLBACK_IMAGE" ]]; then
		echo "fetch-bats: no fallback image is pinned yet: nothing to check"
		exit 0
	fi
	if [[ ! "$FALLBACK_IMAGE" =~ @sha256:[0-9a-f]{64}$ ]]; then
		echo "fetch-bats: REFUSED fallback $FALLBACK_IMAGE: not pinned by digest" >&2
		exit 1
	fi
	check_image="$FALLBACK_IMAGE"
fi
dest="${1:-.cache/bats}"
# Not ${JB_BATS_URL:-...}: the first } of {repo} would end that expansion.
url_tmpl="https://github.com/{repo}/archive/{commit}.tar.gz"
if [[ -n "${JB_BATS_URL:-}" ]]; then url_tmpl="$JB_BATS_URL"; fi

_sha256() {
	# coreutils' sha256sum, or macOS's shasum when coreutils is absent.
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum "$1" | cut -d' ' -f1
	else
		shasum -a 256 "$1" | cut -d' ' -f1
	fi
}

_download() {
	if command -v curl >/dev/null 2>&1; then
		curl -fsSL --retry 3 --retry-connrefused -o "$2" "$1"
	else
		wget -q -O "$2" "$1"
	fi
}

# _container_tool -- docker, else podman; JB_BATS_DOCKER names another.
_container_tool() {
	local t
	for t in ${JB_BATS_DOCKER:-docker podman}; do
		if command -v "$t" >/dev/null 2>&1; then
			printf '%s\n' "$t"
			return 0
		fi
	done
	return 1
}

# _from_image IMAGE NAME COMMIT OUT -- copy NAME's tree out of IMAGE into OUT
# and require its .pin to be COMMIT. The one extraction: the fallback and
# --check-image both use it. The image is FROM scratch, so the container is
# created and never run; the command given is never executed.
_from_image() {
	local image="$1" name="$2" commit="$3" out="$4" tool cid
	if ! tool="$(_container_tool)"; then
		echo "fetch-bats: no docker or podman to read $image" >&2
		return 1
	fi
	if ! cid="$("$tool" create "$image" /none 2>&1)"; then
		echo "fetch-bats: $tool could not create a container of $image:" >&2
		printf '  %s\n' "$cid" >&2
		return 1
	fi
	cid="$(printf '%s\n' "$cid" | tail -n 1)"
	local ok=0
	"$tool" cp "$cid:/$name" "$out" >/dev/null 2>&1 || ok=1
	"$tool" rm "$cid" >/dev/null 2>&1 || true
	if ((ok)); then
		echo "fetch-bats: $image holds no /$name" >&2
		return 1
	fi
	if [[ "$(cat "$out/.pin" 2>/dev/null)" != "$commit" ]]; then
		echo "fetch-bats: REFUSED $name from $image: its .pin is not ${commit:0:12}" >&2
		return 1
	fi
}

# _fallback NAME COMMIT OUT -- the pinned image's copy of NAME, or why not.
_fallback() {
	if [[ -z "$FALLBACK_IMAGE" ]]; then
		echo "fetch-bats: no fallback: no image is pinned yet" \
			"(FALLBACK_IMAGE in scripts/fetch-bats.sh)" >&2
		return 1
	fi
	if [[ ! "$FALLBACK_IMAGE" =~ @sha256:[0-9a-f]{64}$ ]]; then
		echo "fetch-bats: REFUSED fallback $FALLBACK_IMAGE: not pinned by digest" >&2
		return 1
	fi
	echo "fetch-bats: $1 from the fallback image ${FALLBACK_IMAGE##*@}" >&2
	_from_image "$FALLBACK_IMAGE" "$1" "$2" "$3"
}

tmp="$(mktemp -d "${TMPDIR:-/tmp}/fetch-bats.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

# --check-image: the image holds exactly DIR's verified trees, byte for byte.
if [[ -n "$check_image" ]]; then
	rc=0
	while read -r name _ commit _; do
		[[ -n "$name" ]] || continue
		if _from_image "$check_image" "$name" "$commit" "$tmp/$name" &&
			diff -r "$dest/$name" "$tmp/$name" >&2; then
			echo "fetch-bats: $check_image /$name is $dest/$name at ${commit:0:12}"
		else
			echo "fetch-bats: $check_image /$name is NOT $dest/$name" >&2
			rc=1
		fi
	done <<<"$PINS"
	exit "$rc"
fi

mkdir -p "$dest"
rc=0
while read -r name repo commit want; do
	[[ -n "$name" ]] || continue
	if [[ "$(cat "$dest/$name/.pin" 2>/dev/null)" == "$commit" ]]; then
		continue
	fi
	url="${url_tmpl//\{repo\}/$repo}"
	url="${url//\{commit\}/$commit}"
	echo "fetch-bats: $name at ${commit:0:12}"
	fetched=0
	if ! _download "$url" "$tmp/$name.tgz"; then
		echo "fetch-bats: could not download $url" >&2
	elif got="$(_sha256 "$tmp/$name.tgz")" && [[ "$got" != "$want" ]]; then
		echo "fetch-bats: REFUSED $name: its archive is not the pinned one" >&2
		echo "  want $want" >&2
		echo "  got  $got" >&2
	else
		# GitHub's archive holds one top-level <repo>-<commit>/ directory.
		mkdir "$tmp/$name.x"
		tar -xzf "$tmp/$name.tgz" -C "$tmp/$name.x" --strip-components=1
		printf '%s\n' "$commit" >"$tmp/$name.x/.pin"
		fetched=1
	fi
	if ((!fetched)) && ! _fallback "$name" "$commit" "$tmp/$name.x"; then
		rc=1
		continue
	fi
	rm -rf "${dest:?}/$name"
	mv "$tmp/$name.x" "$dest/$name"
done <<<"$PINS"
exit "$rc"
