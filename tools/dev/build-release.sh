#!/usr/bin/env bash
# build-release.sh vX.Y.Z - build release assets into dist/: one zip per skill,
# a source tarball (git archive), SHA256SUMS and RELEASE_NOTES.md (from CHANGELOG.md).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
tag="${1:?usage: build-release.sh vX.Y.Z}"
version="${tag#v}"
pack=$(sed -n 's/^RO_PACK_VERSION="\(.*\)"$/\1/p' "$ROOT/lib/_ro.sh")
if [ "$version" != "$pack" ]; then
  echo "tag $tag does not match RO_PACK_VERSION=$pack in lib/_ro.sh" >&2
  exit 1
fi
dist="$ROOT/dist"
rm -rf "$dist"
mkdir -p "$dist"
cd "$ROOT"

awk -v v="$version" '
  $0 ~ "^## \\[" v "\\]" { f = 1; next }
  /^## \[/ { f = 0 }
  f { print }
' CHANGELOG.md >"$dist/RELEASE_NOTES.md"
if [ ! -s "$dist/RELEASE_NOTES.md" ]; then
  echo "CHANGELOG.md has no section for [$version]" >&2
  exit 1
fi

git archive --format=tar.gz --prefix="sre-agent-skills-$version/" -o "$dist/sre-agent-skills-$version.tar.gz" HEAD
for d in skills/*/; do
  name=$(basename "$d")
  (cd skills && zip -qr "$dist/$name-$version.zip" "$name")
done
(
  cd "$dist"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum ./*.zip ./*.tar.gz >SHA256SUMS
  else
    shasum -a 256 ./*.zip ./*.tar.gz >SHA256SUMS
  fi
)
ls -1 "$dist"
