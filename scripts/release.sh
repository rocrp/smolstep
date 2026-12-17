#!/usr/bin/env bash
# Build, sign (Developer ID), notarize and staple a SmolStep DMG into .build/release/.
#
# Needs a "Developer ID Application" identity in the keychain and an App Store Connect API
# key: ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH, from the environment or from $ENV_FILE
# (default ~/Documents/ifiles/.env.apple). VERSION overrides MARKETING_VERSION in project.yml.
# CI (.github/workflows/release.yml) runs this on every v* tag.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
env_file="${ENV_FILE:-$HOME/Documents/ifiles/.env.apple}"
if [[ -z "${ASC_KEY_ID:-}" && -f "$env_file" ]]; then
  set -a
  # shellcheck disable=SC1090
  source "$env_file"
  set +a
fi
for var in ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_PATH; do
  [[ -n "${!var:-}" ]] || { echo "missing $var" >&2; exit 1; }
done
key_path="${ASC_KEY_PATH/#\~/$HOME}"
[[ -f "$key_path" ]] || { echo "API key not found: $key_path" >&2; exit 1; }
[[ -z "$(git status --porcelain)" ]] || { echo "working tree is not clean" >&2; exit 1; }
team=C9FPMJGKC4
security find-identity -v -p codesigning | grep -q "Developer ID Application: .*($team)" \
  || { echo "no Developer ID Application identity for team $team in the keychain" >&2; exit 1; }

version="${VERSION:-$(sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"/\1/p' project.yml)}"
build="$(git rev-list --count HEAD)"
out="$root/.build/release"
derived="$root/.build/DerivedData-release"
rm -rf "$out" "$derived"
mkdir -p "$out"

scripts/build-occt.sh
xcodegen generate --quiet
xcodebuild -project SmolStep.xcodeproj -scheme SmolStep -configuration Release -derivedDataPath "$derived" \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Developer ID Application" DEVELOPMENT_TEAM="$team" \
  OTHER_CODE_SIGN_FLAGS=--timestamp DEPLOYMENT_POSTPROCESSING=YES STRIP_INSTALLED_PRODUCT=YES MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" \
  build -quiet
app="$out/SmolStep.app"
ditto "$derived/Build/Products/Release/SmolStep.app" "$app"
codesign --verify --deep --strict "$app"
codesign -d --entitlements - "$app" 2>/dev/null | grep -q app-sandbox || { echo "app is not sandboxed" >&2; exit 1; }

dmg="$out/SmolStep-$version.dmg"
staging="$out/dmg"
mkdir -p "$staging"
ditto "$app" "$staging/SmolStep.app"
ln -s /Applications "$staging/Applications"
hdiutil create -quiet -volname "SmolStep $version" -srcfolder "$staging" -format ULMO "$dmg"
rm -rf "$staging"
codesign --sign "Developer ID Application" --timestamp "$dmg"

xcrun notarytool submit "$dmg" --key "$key_path" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID" --wait
xcrun stapler staple "$dmg"
xcrun stapler staple "$app"
spctl -a -t open --context context:primary-signature -v "$dmg"
spctl -a -t exec -v "$app"
echo "Release ready: $dmg ($(du -h "$dmg" | cut -f1)), version $version build $build"
echo "dmg=$dmg" >> "${GITHUB_OUTPUT:-/dev/null}"
