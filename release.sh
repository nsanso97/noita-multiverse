#!/usr/bin/env bash
# ./release.sh [--dry-run]: test, build, package and publish the release for the tag at HEAD.
set -euo pipefail
cd "$(dirname "$0")"

DRY=0
case "${1:-}" in
--dry-run) DRY=1 ;;
"") ;;
*) echo "usage: $0 [--dry-run]"; exit 2 ;;
esac
die() { echo "error: $*" >&2; exit 1; }

# Preflight
git diff --quiet && git diff --cached --quiet || die "uncommitted changes to tracked files"
mapfile -t TAGS < <(git tag --points-at HEAD | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$' || true)
[ ${#TAGS[@]} -ge 1 ] || die "HEAD has no vX.Y.Z tag"
[ ${#TAGS[@]} -le 1 ] || die "HEAD has several version tags: ${TAGS[*]}"
TAG=${TAGS[0]}
VERSION=${TAG#v}

git fetch -q origin --tags || die "git fetch origin failed"
git ls-remote --tags origin "refs/tags/$TAG" "refs/tags/$TAG^{}" | cut -f1 | grep -qx "$(git rev-parse HEAD)" ||
	die "tag $TAG is not on origin at HEAD (push it)"
[ -n "$(git branch -r --contains HEAD)" ] || die "HEAD is not on any origin branch (push it)"

GH=1
if ! command -v gh >/dev/null || ! gh auth status >/dev/null 2>&1; then
	[ $DRY = 1 ] || die "gh missing or not logged in (gh auth login)"
	echo "warning: gh missing or not logged in; skipping release check" >&2
	GH=0
fi
if [ $GH = 1 ] && gh release view "$TAG" >/dev/null 2>&1; then die "release $TAG already exists"; fi

# Build
./build.sh test
./build.sh release
./build.sh windows
[ "$(strings build/noita-multiverse | grep -c shiftclick || true)" = 0 ] || die "harness code found in release binary"

# Package
OUT=build/release
NAME=noita-multiverse-$VERSION
rm -rf $OUT
mkdir -p $OUT/linux/$NAME $OUT/win/$NAME
cp build/noita-multiverse README.md LICENSE assets/*-OFL.txt $OUT/linux/$NAME/
cp build/noita-multiverse.exe README.md LICENSE assets/*-OFL.txt $OUT/win/$NAME/
LIN=$NAME-linux-x86_64.tar.gz
WIN=$NAME-windows-x86_64.zip
tar -C $OUT/linux -czf $OUT/$LIN $NAME
if command -v zip >/dev/null; then
	(cd $OUT/win && zip -qr "../$WIN" $NAME)
else
	(cd $OUT/win && python3 -I -m zipfile -c "../$WIN" $NAME)
fi
rm -rf $OUT/linux $OUT/win
(cd $OUT && sha256sum $LIN $WIN | tee SHA256SUMS)

# Notes
if [ "$(git cat-file -t "$TAG")" = tag ] && MSG=$(git tag -l --format='%(contents)' "$TAG") && [ -n "${MSG//[$'\n ']/}" ]; then
	printf '%s\n' "$MSG" >$OUT/NOTES.md
else
	PREV=$(git describe --tags --abbrev=0 --match 'v*' HEAD^ 2>/dev/null || true)
	git log --format='- %s' ${PREV:+$PREV..HEAD} >$OUT/NOTES.md
fi

# Publish
CMD=(gh release create "$TAG" "$OUT/$LIN" "$OUT/$WIN" "$OUT/SHA256SUMS"
	--title "Noita Multiverse $VERSION" --notes-file $OUT/NOTES.md --verify-tag)
if [ $DRY = 1 ]; then
	echo "dry run, would run:"; printf '%q ' "${CMD[@]}"; echo
	exit 0
fi
"${CMD[@]}"
