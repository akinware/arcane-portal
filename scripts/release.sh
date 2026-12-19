#!/usr/bin/env bash
# scripts/release.sh <version> [--publish --notes <file>]
#
# Builds a release copy of Arcane Portal (version in its plist, NXLibraryRelease marker, bundled
# runtime), verifies its signature and zips it as work/release/NXLibrary-<version>.zip, the asset
# the app's updater looks for, plus work/release/ArcanePortal-<version>.dmg for a first install (the
# DMG must hold the release copy, or that install would never update itself) and
# work/release/SHA256SUMS.txt for both archives. Nothing leaves this Mac unless --publish is given:
# then the tag v<version> is pushed and a GitHub release is created with the ZIP, DMG and
# SHA256SUMS.txt (GitHub also computes the zip's digest, which the app checks).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

usage() { echo "usage: scripts/release.sh <version> [--publish --notes <file>]" >&2; exit 2; }

VERSION="${1:-}"
[ -n "$VERSION" ] || usage
shift
PUBLISH=0
NOTES=""
while [ $# -gt 0 ]; do
  case "$1" in
    --publish) PUBLISH=1 ;;
    --notes) shift; NOTES="${1:-}" ;;
    *) usage ;;
  esac
  shift
done

fail() { echo "error: $*" >&2; exit 1; }

[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){1,3}$ ]] || fail "the version must be dotted numbers, like 0.2.0"
TAG="v$VERSION"
if [ "$PUBLISH" = "1" ]; then
  if [ -z "$NOTES" ] || [ ! -f "$NOTES" ]; then
    fail "--publish needs --notes <file> with the release notes"
  fi
  command -v gh >/dev/null || fail "--publish needs the GitHub CLI (gh)"
  REPOSITORY="$(sed -n 's/.*defaultRepository: String? = "\([^"]*\)".*/\1/p' "$ROOT/Sources/NXLibraryCore/App/AppUpdate.swift")"
  [ -n "$REPOSITORY" ] || fail "no public update repository is configured"
  [ "$(gh api "repos/$REPOSITORY" --jq .private)" = "false" ] \
    || fail "the update repository must be publicly accessible before publishing"
fi
[ -z "$(git status --porcelain)" ] || fail "the working tree has changes; commit or stash them first"
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then fail "the tag $TAG already exists"; fi
[ "$(tr -d '[:space:]' < "$ROOT/VERSION")" = "$VERSION" ] || fail "VERSION says $(tr -d '[:space:]' < "$ROOT/VERSION"); set it to $VERSION first"
if [ "$PUBLISH" = "1" ]; then
  # The tag goes on what players can see: the tip of the pushed main branch.
  git fetch -q origin main
  [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] \
    || fail "HEAD is not origin/main; merge the release into main and push it first"
fi
# Every release is tested from its own tree.
DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}" swift test --build-system swiftbuild --package-path "$ROOT" \
  || fail "swift test failed"
for check in "$ROOT"/Tests/CatalogAppChecks/run_*.py; do
  DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}" python3 "$check" \
    || fail "application regressions failed: ${check##*/}"
done
(cd "$ROOT" && python3 -m unittest discover -s Tests/PublicationChecks >/dev/null 2>&1) \
  || fail "the publication checks' tests failed (python3 -m unittest discover -s Tests/PublicationChecks)"
[ -d "$ROOT/work/Runtime" ] || fail "no work/Runtime: run scripts/bundle_runtime.sh first (a release carries its Python and tools)"
python3 "$ROOT/scripts/check_publication.py" --runtime "$ROOT/work/Runtime"

# What this release needs on a player's Mac, as a hidden line in its notes (AppUpdate.requirements(in:)): the
# update dialog warns about an Xcode to update first and the engine Setup downloads after the restart.
MIN_XCODE="$(sed -n 's/.*minimumXcode: "\([0-9.]*\)".*/\1/p' "$ROOT/Sources/ArcanePorting/Setup/ToolchainRequirements.swift" | head -1)"
ENGINE="$(sed -n 's/.*let pinnedEngineCommit = "\([0-9a-f]\{40\}\)".*/\1/p' "$ROOT/Sources/NXLibrary/ViewModels/AppViewModel.swift" | head -1)"
if [ -z "$MIN_XCODE" ] || [ -z "$ENGINE" ]; then
  fail "could not read minimumXcode or pinnedEngineCommit from the sources"
fi
REQUIRES="<!-- nxlibrary-requires xcode=$MIN_XCODE engine=$ENGINE -->"
echo "Requires: Xcode $MIN_XCODE, nxnative ${ENGINE:0:7}"

OUT="$ROOT/work/release"
APP="$OUT/NXLibrary.app"
ZIP="$OUT/NXLibrary-$VERSION.zip"
rm -rf "$OUT"
mkdir -p "$OUT"

NX_VERSION="$VERSION" NX_RELEASE=1 bash "$ROOT/scripts/build_app.sh" "$APP"
codesign --verify --deep --strict "$APP"
if /usr/libexec/PlistBuddy -c 'Print :NXLibraryDevelopmentProfile' "$APP/Contents/Info.plist" >/dev/null 2>&1; then
  fail "a release must not select the development data profile"
fi
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")" = "$VERSION" ] \
  || fail "the built app does not carry version $VERSION"
[ "$(/usr/libexec/PlistBuddy -c 'Print :NXLibraryRelease' "$APP/Contents/Info.plist")" = "true" ] \
  || fail "the built app is not marked as a release"

# Finder metadata becomes AppleDouble sidecars in a ZIP; release bundles need only
# their sealed files and relative links, not those extra unsealed resources.
ditto --norsrc -c -k --keepParent "$APP" "$ZIP"
"$APP/Contents/Resources/Runtime/python/bin/python3" -I -B \
  "$APP/Contents/Resources/validate_update.py" "$ZIP" "$OUT/.update-check"
codesign --verify --deep --strict "$OUT/.update-check/NXLibrary.app"
python3 "$ROOT/scripts/check_localizations.py" --app "$OUT/.update-check/NXLibrary.app"
rm -rf "$OUT/.update-check"
echo "Zip: $ZIP"
DMG="$OUT/ArcanePortal-$VERSION.dmg"
bash "$ROOT/scripts/build_dmg.sh" "$APP"
mv "$ROOT/dist/NXLibrary.dmg" "$DMG"
echo "DMG: $DMG"
CHECKSUMS="$OUT/SHA256SUMS.txt"
(
  cd "$OUT" &&
  shasum -a 256 "$(basename "$DMG")" "$(basename "$ZIP")" > SHA256SUMS.txt &&
  shasum -a 256 -c SHA256SUMS.txt
)
echo "Checksums: $CHECKSUMS"
cat "$CHECKSUMS"

if [ "$PUBLISH" = "1" ]; then
  git tag "$TAG"
  git push origin "$TAG"
  { cat "$NOTES"; printf '\n\n%s\n' "$REQUIRES"; } > "$OUT/notes.md"
  gh release create "$TAG" "$ZIP" "$DMG" "$CHECKSUMS" --repo "$REPOSITORY" \
    --title "Arcane Portal $VERSION" --notes-file "$OUT/notes.md"
  echo "Published $TAG"
else
  echo "Not published (add --publish --notes <file> to create the GitHub release)."
fi
