#!/usr/bin/env bash
# Build, sign (Developer ID), notarize and staple a SmolStep DMG into .build/release/.
# Needs ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH (App Store Connect API key) in the
# environment or in ~/Documents/ifiles/.env.apple.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
env_file="$HOME/Documents/ifiles/.env.apple"
if [[ -z "${ASC_KEY_ID:-}" && -f "$env_file" ]]; then
  set -a
  # shellcheck disable=SC1090
  source "$env_file"
  set +a
fi
for var in ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_PATH; do
  [[ -n "${!var:-}" ]] || { echo "missing $var" >&2; exit 1; }
done
key_path="$(cd "$(dirname "${ASC_KEY_PATH/#\~/$HOME}")" && pwd)/$(basename "$ASC_KEY_PATH")"
[[ -f "$key_path" ]] || { echo "API key not found: $key_path" >&2; exit 1; }
[[ -z "$(git status --porcelain)" ]] || { echo "working tree is not clean" >&2; exit 1; }

version="$(sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"/\1/p' project.yml)"
build="$(git rev-list --count HEAD)"
out="$root/.build/release"
archive="$out/SmolStep.xcarchive"
rm -rf "$out"
mkdir -p "$out"
auth=(-allowProvisioningUpdates -authenticationKeyPath "$key_path"
      -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")

scripts/build-occt.sh
xcodegen generate --quiet
xcodebuild -project SmolStep.xcodeproj -scheme SmolStep -configuration Release \
  -derivedDataPath .build/DerivedData -archivePath "$archive" \
  CURRENT_PROJECT_VERSION="$build" "${auth[@]}" archive -quiet

cat > "$out/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>C9FPMJGKC4</string>
</dict></plist>
PLIST
xcodebuild -exportArchive -archivePath "$archive" -exportPath "$out/export" \
  -exportOptionsPlist "$out/ExportOptions.plist" "${auth[@]}" -quiet
app="$out/export/SmolStep.app"
codesign --verify --deep --strict "$app"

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
spctl -a -t open --context context:primary-signature -v "$dmg"
spctl -a -t exec -v "$app"
echo "Release ready: $dmg ($(du -h "$dmg" | cut -f1)), version $version build $build"
