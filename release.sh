#!/bin/bash
# Publishes a new version: colleagues download it, and their app offers it as an update within a day.
#   ./release.sh 1.1.0 "Unused apps and old files"
# Needs: a Developer ID certificate, notarization credentials and GITHUB_REPO (see README → Publishing).
set -euo pipefail
cd "$(dirname "$0")"
source Scripts/release.conf

VERSION="${1:?Usage: ./release.sh <version> [notes]}"
NOTES="${2:-}"
DIST="dist"
SPARKLE_BIN=".build/artifacts/sparkle/Sparkle/bin"

[[ -n "$GITHUB_REPO" ]] || { echo "✗ Set GITHUB_REPO in Scripts/release.conf" >&2; exit 1; }
[[ -z "$(git status --porcelain)" ]] || { echo "✗ Commit your changes first" >&2; exit 1; }

# Publish with the GitHub account that owns the repo, then switch back to the one you were using.
OWNER="${GITHUB_REPO%%/*}"
ACTIVE="$(gh api user --jq .login)"
if [[ "$ACTIVE" != "$OWNER" ]]; then
    gh auth switch --hostname github.com --user "$OWNER" >/dev/null
    trap 'gh auth switch --hostname github.com --user "$ACTIVE" >/dev/null 2>&1 || true' EXIT
fi
if gh release view "v$VERSION" --repo "$GITHUB_REPO" >/dev/null 2>&1; then
    echo "✗ v$VERSION is already published" >&2
    exit 1
fi

echo "$VERSION" > VERSION
./build.sh --release
SIGN_ID="$(security find-identity -v -p codesigning | grep -m1 -o '"Developer ID Application: [^"]*"' | tr -d '"')"

# Notarize and staple the app first, so the copy inside the disk image works offline too.
notarize() {
    echo "▸ Notarizing $(basename "$1") with Apple (usually 1–5 minutes)…"
    xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait | tee "$DIST/notary.log"
    if ! grep -q "status: Accepted" "$DIST/notary.log"; then
        echo "✗ Not notarized. Details: xcrun notarytool log <id above> --keychain-profile $NOTARY_PROFILE" >&2
        exit 1
    fi
}
notarize "$DIST/DevSpace.zip"
xcrun stapler staple -q "$DIST/DevSpace.app"
rm -f "$DIST/DevSpace.zip"
ditto -c -k --keepParent "$DIST/DevSpace.app" "$DIST/DevSpace.zip"

echo "▸ Disk image"
STAGE="$(mktemp -d)"
ditto "$DIST/DevSpace.app" "$STAGE/DevSpace.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$DIST/DevSpace.dmg"
hdiutil create -volname DevSpace -srcfolder "$STAGE" -format UDZO -quiet "$DIST/DevSpace.dmg"
codesign --sign "$SIGN_ID" --timestamp "$DIST/DevSpace.dmg"
notarize "$DIST/DevSpace.dmg"
xcrun stapler staple -q "$DIST/DevSpace.dmg"
spctl --assess --type open --context context:primary-signature -v "$DIST/DevSpace.dmg"
xcrun stapler validate -q "$STAGE/DevSpace.app" && echo "✓ app inside the disk image is stapled"

echo "▸ Update feed"
SIGNATURE="$("$SPARKLE_BIN/sign_update" --account "$SPARKLE_ACCOUNT" "$DIST/DevSpace.zip")"
# One <li> per line of the notes, with & and < escaped.
notes_html() {
    printf '%s\n' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/^/<li>/' -e 's/$/<\/li>/'
}
NOTES_HTML="$(notes_html "${NOTES:-DevSpace $VERSION}")"
cat > "$DIST/appcast.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>DevSpace</title>
    <item>
      <title>DevSpace $VERSION</title>
      <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <sparkle:version>$VERSION</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <description><![CDATA[<ul>$NOTES_HTML</ul>]]></description>
      <enclosure url="https://github.com/$GITHUB_REPO/releases/download/v$VERSION/DevSpace.zip" type="application/octet-stream" $SIGNATURE />
    </item>
  </channel>
</rss>
XML

echo "▸ Publishing v$VERSION"
git diff --quiet VERSION || git commit -q -m "Release $VERSION" VERSION
git rev-parse -q --verify "refs/tags/v$VERSION" >/dev/null || git tag "v$VERSION"
git push -q origin HEAD "v$VERSION"
gh release create "v$VERSION" "$DIST/DevSpace.dmg" "$DIST/DevSpace.zip" "$DIST/appcast.xml" \
    --repo "$GITHUB_REPO" --title "DevSpace $VERSION" --notes "${NOTES:-DevSpace $VERSION}"

echo "✓ https://github.com/$GITHUB_REPO/releases/tag/v$VERSION"
echo "  Link for colleagues (always the newest): https://github.com/$GITHUB_REPO/releases/latest/download/DevSpace.dmg"
