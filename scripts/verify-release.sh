#!/bin/bash
# Builds a signed Release app, verifies its signature, then leaves an optional
# interactive-authentication check to a human because macOS user-presence prompts
# cannot be truthfully automated from a command-line process.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED_DATA_PATH="${DERIVED_DATA_PATH:-$(mktemp -d /private/tmp/shepherd-release.XXXXXX)}"
PACKAGE_CACHE_PATH="${PACKAGE_CACHE_PATH:-$(mktemp -d /private/tmp/shepherd-spm.XXXXXX)}"
KEEP_BUILD_ARTIFACTS="${KEEP_BUILD_ARTIFACTS:-0}"

cleanup() {
  if [[ "$KEEP_BUILD_ARTIFACTS" != "1" ]]; then
    rm -rf "$DERIVED_DATA_PATH" "$PACKAGE_CACHE_PATH"
  fi
}
trap cleanup EXIT

require() {
  command -v "$1" >/dev/null || { echo "Missing required command: $1" >&2; exit 1; }
}

require xcodebuild
require codesign
require security

cd "$ROOT"

identity_output="$(security find-identity -v -p codesigning 2>&1 || true)"
if ! grep -Eq '[[:space:]][1-9][0-9]* valid identities found' <<<"$identity_output"; then
  cat >&2 <<'EOF'
Release verification cannot create a signed app: this Mac has no valid code-signing identity.
Install the intended Apple Development (local test) or Developer ID Application (distribution)
certificate and configure DEVELOPMENT_TEAM in Config/Local.xcconfig, then run this script again.
EOF
  exit 1
fi

xcodebuild \
  -project LocalFinanceApp.xcodeproj \
  -scheme LocalFinanceApp \
  -configuration Release \
  -derivedDataPath "$DERIVED_DATA_PATH" \
  -clonedSourcePackagesDirPath "$PACKAGE_CACHE_PATH" \
  build

app_path="$(find "$DERIVED_DATA_PATH/Build/Products/Release" -maxdepth 1 -type d -name '*.app' -print -quit)"
if [[ -z "$app_path" ]]; then
  echo "Release build succeeded but no app bundle was found." >&2
  exit 1
fi

signature_details="$(codesign -dvv "$app_path" 2>&1)"
if grep -q '^Signature=adhoc$' <<<"$signature_details"; then
  echo "Release app is ad hoc signed; a real signing identity is required." >&2
  exit 1
fi

codesign --verify --deep --strict --verbose=2 "$app_path"
printf '%s\n' "$signature_details" | sed -n '/^Identifier=/p'

if [[ "${VERIFY_GATEKEEPER:-0}" == "1" ]]; then
  require spctl
  spctl --assess --type execute --verbose=4 "$app_path"
fi

cat <<EOF
Signed-build verification passed.
App: $app_path

Interactive authentication remains a required manual gate:
  1. Launch this app and choose Unlock.
  2. Complete Touch ID or macOS-password authentication.
  3. Confirm accounts load only after approval.
  4. Quit, relaunch, reject the prompt, and confirm protected data remains unavailable.

Set KEEP_BUILD_ARTIFACTS=1 to retain the app for this manual test.
Set VERIFY_GATEKEEPER=1 only for a distribution-signed/notarized artifact.
EOF
