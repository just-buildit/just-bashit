#!/usr/bin/env bash
#
# redirect-site.sh -- turn the built docs site into redirects to just-runit.
#
# just-bashit is now just-runit (just-bashit#308). GitHub Pages does not
# redirect a project site when its project moves, so this repo's own deploy
# keeps publishing at /just-bashit/, but every page it publishes is a stub
# that sends the reader to the same page on the new site:
#
#   /just-bashit/setup-system/  ->  <TARGET>setup-system/
#
# Each *.html under SITE_DIR is replaced, path for path, so a deep link or a
# bookmark lands where it pointed, and the #fragment is carried along by the
# script line (a meta refresh alone drops it). 404.html points at TARGET's
# root. Everything that is not HTML (assets, coverage-badge.json, the search
# index) is left as built.
#
# Usage:  redirect-site.sh SITE_DIR TARGET
#         TARGET is an absolute https:// URL ending in '/'.
#
# Example:
#   bash scripts/redirect-site.sh site https://just-buildit.github.io/just-runit/

set -euo pipefail

if [ "$#" -ne 2 ]; then
	echo "usage: redirect-site.sh SITE_DIR TARGET" >&2
	exit 2
fi
site="$1"
target="$2"

case "${target}" in
https://*/) ;;
*)
	echo "redirect-site.sh: TARGET must be an https:// URL ending in '/', not '${target}'" >&2
	exit 2
	;;
esac
# The target goes into HTML attributes and a script string verbatim, so it
# must hold nothing that could break out of either.
case "${target}" in
*[\"\'\<\>\\\ ]*)
	echo "redirect-site.sh: TARGET holds a quote, bracket, backslash or space: '${target}'" >&2
	exit 2
	;;
esac
if [ ! -d "${site}" ]; then
	echo "redirect-site.sh: no site directory '${site}'" >&2
	exit 2
fi

n=0
while IFS= read -r -d '' f; do
	rel="${f#"${site}"/}"
	case "${rel}" in
	404.html) dest="${target}" ;;
	index.html) dest="${target}" ;;
	*/index.html) dest="${target}${rel%index.html}" ;;
	*) dest="${target}${rel}" ;;
	esac
	cat >"${f}" <<HTML
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>Moved to just-runit</title>
<link rel="canonical" href="${dest}">
<meta name="robots" content="noindex">
<meta http-equiv="refresh" content="0; url=${dest}">
<script>location.replace("${dest}" + location.hash);</script>
</head>
<body>
<p>just-bashit is now just-runit. This page moved to
<a href="${dest}">${dest}</a>.</p>
</body>
</html>
HTML
	n=$((n + 1))
done < <(find "${site}" -type f -name '*.html' -print0)

if [ "${n}" -eq 0 ]; then
	echo "redirect-site.sh: no .html files under '${site}'" >&2
	exit 1
fi
echo "redirect-site.sh: ${n} page(s) now redirect to ${target}"
