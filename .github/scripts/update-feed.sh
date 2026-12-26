#!/usr/bin/env bash
# Writes the update feed of BG Remover Studio (tauri-plugin-updater's static JSON) to stdout.
#   update-feed.sh <version> <folder with the installers and their .sig files> <address of that folder>
# An installer without its .sig, or a second one of a kind, is an error.
set -euo pipefail
version=$1 dir=$2 base=$3
shopt -s nullglob
platforms='{}'
add() { # <updater target> <files…>
  local target=$1; shift
  [ $# -le 1 ] || { echo "more than one file for $target" >&2; exit 1; }
  [ $# -eq 1 ] || return 0
  [ -s "$1.sig" ] || { echo "no signature for $1" >&2; exit 1; }
  platforms=$(jq --arg t "$target" --arg u "$base/$(basename "$1")" --rawfile s "$1.sig" '.[$t] = {url: $u, signature: $s}' <<< "$platforms")
}
add linux-x86_64-deb "$dir"/*.deb
add linux-x86_64-rpm "$dir"/*.rpm
add windows-x86_64-nsis "$dir"/*.exe
add darwin-aarch64 "$dir"/*.app.tar.gz
[ "$platforms" != '{}' ] || { echo "no installers in $dir" >&2; exit 1; }
jq -n --arg v "$version" --argjson p "$platforms" '{version: $v, pub_date: (now | todate), platforms: $p}'
