#!/bin/bash
# Signs OruCommand with Developer ID, notarizes it with Apple, staples the ticket and
# zips it for distribution. Run via `make release`; settings come from the Makefile
# (override them in local.mk).
#
# One-time setup:
#   1. A "Developer ID Application" certificate in your keychain
#      (Xcode → Settings → Accounts → Manage Certificates → + → Developer ID Application).
#   2. Notary credentials stored in the keychain (use an app-specific password from
#      account.apple.com):
#        xcrun notarytool store-credentials "$NOTARY_PROFILE" \
#          --apple-id <you@example.com> --team-id <TEAMID>
set -euo pipefail

: "${APP:?}" "${RELEASE_ID:?}" "${NOTARY_PROFILE:?}" "${VERSION:?}"

OUT=build/release
STAGED="$OUT/OruCommand.app"
SUBMIT_ZIP="$OUT/OruCommand-notarize.zip"
FINAL_ZIP="$OUT/OruCommand-$VERSION.zip"

fail() { echo "error: $*" >&2; exit 1; }

# --- Preflight: fail fast, before touching anything --------------------------------
security find-identity -v -p codesigning | grep -qF "\"$RELEASE_ID\"" || fail "signing identity not found: $RELEASE_ID
  Create a Developer ID Application certificate (Xcode → Settings → Accounts →
  Manage Certificates → + → Developer ID Application), or set RELEASE_ID in local.mk.
  Available identities:
$(security find-identity -v -p codesigning | sed 's/^/    /')"

xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 || fail "no notary credentials in keychain profile '$NOTARY_PROFILE'. Store them once with:
  xcrun notarytool store-credentials $NOTARY_PROFILE --apple-id <you@example.com> --team-id <TEAMID>
  (use an app-specific password from account.apple.com)"

# --- Sign a separate copy, so the everyday dev build in build/ stays as it is ------
rm -rf "$OUT"
mkdir -p "$OUT"
ditto "$APP" "$STAGED"

echo "==> Signing with hardened runtime: $RELEASE_ID"
codesign --force --options runtime --timestamp --sign "$RELEASE_ID" "$STAGED"
codesign --verify --strict --verbose=2 "$STAGED"

# --- Notarize -------------------------------------------------------------------
echo "==> Submitting to Apple notary service (usually 1–5 minutes)"
ditto -c -k --keepParent "$STAGED" "$SUBMIT_ZIP"
RESULT=$(xcrun notarytool submit "$SUBMIT_ZIP" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json)
STATUS=$(/usr/bin/plutil -extract status raw -o - - <<<"$RESULT" 2>/dev/null || true)
ID=$(/usr/bin/plutil -extract id raw -o - - <<<"$RESULT" 2>/dev/null || true)
if [ "$STATUS" != "Accepted" ]; then
    echo "$RESULT" >&2
    [ -n "$ID" ] && xcrun notarytool log "$ID" --keychain-profile "$NOTARY_PROFILE" >&2 || true
    fail "notarization status: ${STATUS:-unknown}"
fi
echo "    Accepted (submission $ID)"

# --- Staple, check with Gatekeeper, package --------------------------------------
echo "==> Stapling ticket"
xcrun stapler staple "$STAGED"
xcrun stapler validate "$STAGED"
spctl --assess --type execute --verbose=2 "$STAGED"

rm -f "$SUBMIT_ZIP"
ditto -c -k --keepParent "$STAGED" "$FINAL_ZIP"
echo "==> Done: $FINAL_ZIP"
shasum -a 256 "$FINAL_ZIP"
