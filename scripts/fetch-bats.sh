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
# To move a pin: set the commit, run this once, and copy the sha256 it       #
# refuses with ("got ...") into the table, after checking that commit is the #
# one you meant.                                                             #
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

if [[ -n "${JB_BATS_PINS:-}" ]]; then PINS="$JB_BATS_PINS"; fi
readonly PINS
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

mkdir -p "$dest"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/fetch-bats.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

rc=0
while read -r name repo commit want; do
	[[ -n "$name" ]] || continue
	if [[ "$(cat "$dest/$name/.pin" 2>/dev/null)" == "$commit" ]]; then
		continue
	fi
	url="${url_tmpl//\{repo\}/$repo}"
	url="${url//\{commit\}/$commit}"
	echo "fetch-bats: $name at ${commit:0:12}"
	if ! _download "$url" "$tmp/$name.tgz"; then
		echo "fetch-bats: could not download $url" >&2
		rc=1
		continue
	fi
	got="$(_sha256 "$tmp/$name.tgz")"
	if [[ "$got" != "$want" ]]; then
		echo "fetch-bats: REFUSED $name: its archive is not the pinned one" >&2
		echo "  want $want" >&2
		echo "  got  $got" >&2
		rc=1
		continue
	fi
	# GitHub's archive holds one top-level <repo>-<commit>/ directory.
	mkdir "$tmp/$name.x"
	tar -xzf "$tmp/$name.tgz" -C "$tmp/$name.x" --strip-components=1
	printf '%s\n' "$commit" >"$tmp/$name.x/.pin"
	rm -rf "${dest:?}/$name"
	mv "$tmp/$name.x" "$dest/$name"
done <<<"$PINS"
exit "$rc"
