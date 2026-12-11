#!/bin/bash
# The release gate's artifact check (docs/release-gate.adoc): byte-compare
# the PUBLISHED gem's lib/ and data/ against the release tag.
#
#   tools/release-gate/verify_gem.sh 0.6.47
set -u
V="${1:?usage: verify_gem.sh VERSION}"
REPO="${MOXML_REPO:-$PWD}"
W="${TMPDIR:-/tmp}/gemcmp-$V"

mkdir "$W" 2>/dev/null || { echo "already exists (not touching it): $W"; exit 1; }
mkdir -p "$W/gem" "$W/src"

git -C "$REPO" fetch --tags -q origin || exit 1
git -C "$REPO" rev-parse -q --verify "refs/tags/v$V" > /dev/null || { echo "tag v$V not found"; exit 1; }
echo "tag v$V -> $(git -C "$REPO" rev-parse --short "v$V^{commit}")"

git -C "$REPO" archive "v$V" lib data | tar -x -C "$W/src" || exit 1

(cd "$W" || exit 1; gem fetch moxml -v "$V" > /dev/null && gem unpack "moxml-$V.gem" --target "$W/gem" > /dev/null) || exit 1
G="$W/gem/moxml-$V"
[ -d "$G/lib" ] || { echo "unpacked gem has no lib/: $G"; ls "$W/gem"; exit 1; }

for part in lib data; do
  if diff -r "$W/src/$part" "$G/$part" > "$W/diff-$part.txt" 2>&1; then
    echo "$part: IDENTICAL ($(find "$W/src/$part" -type f | wc -l | tr -d ' ') files)"
  else
    echo "$part: DIFFERS"
    head -20 "$W/diff-$part.txt"
  fi
done
echo "rubygems latest: $(curl -s https://rubygems.org/api/v1/versions/moxml/latest.json)"
