#!/bin/sh
# Regenerates Sources/EmojiKit/Resources/emoji.tsv from the official Unicode data files.
#
#   Scripts/update-emoji-data.sh [unicode-version] [cldr-release-tag]
#   e.g. Scripts/update-emoji-data.sh 18.0.0 release-49-1
#
# This script is the only part of EmojiKit that uses the network. Commit the regenerated
# emoji.tsv and update the versions in README.md.
set -eu

UNICODE_VERSION="${1:-18.0.0}"
CLDR_TAG="${2:-release-49-1}"
CLDR_VERSION="$(echo "$CLDR_TAG" | sed -e 's/^release-//' -e 's/-/./g')"

cd "$(dirname "$0")/.."
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "Downloading Unicode $UNICODE_VERSION emoji-test.txt and CLDR $CLDR_VERSION annotations…"
curl -fsSL -o "$WORK/emoji-test.txt" "https://www.unicode.org/Public/$UNICODE_VERSION/emoji/emoji-test.txt"
curl -fsSL -o "$WORK/en.xml" "https://raw.githubusercontent.com/unicode-org/cldr/$CLDR_TAG/common/annotations/en.xml"
curl -fsSL -o "$WORK/en-derived.xml" "https://raw.githubusercontent.com/unicode-org/cldr/$CLDR_TAG/common/annotationsDerived/en.xml"
curl -fsSL -o UNICODE-LICENSE.txt "https://www.unicode.org/license.txt"

shasum -a 256 "$WORK"/emoji-test.txt "$WORK"/en.xml "$WORK"/en-derived.xml | sed "s|$WORK/||"

swift run -c release emojikit-generate "$WORK/emoji-test.txt" "$WORK/en.xml" "$WORK/en-derived.xml" \
    "$CLDR_VERSION" Sources/EmojiKit/Resources/emoji.tsv
