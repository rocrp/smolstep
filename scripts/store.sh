#!/usr/bin/env bash
# Local App Store Connect export. Never send an archive to App Store Connect.
set -euo pipefail
cd "$(dirname "$0")/.."
env_file="${ENV_FILE:-$HOME/Documents/ifiles/.env.apple}"
if [[ -z "${ASC_KEY_ID:-}" && -f "$env_file" ]]; then
  # shellcheck disable=SC1090
  source "$env_file"
fi
provisioning=(-allowProvisioningUpdates)
if [[ -n "${ASC_KEY_ID:-}${ASC_KEY_PATH:-}${ASC_ISSUER_ID:-}" ]]; then
  : "${ASC_KEY_ID:?}" "${ASC_ISSUER_ID:?}" "${ASC_KEY_PATH:?}"
  key="${ASC_KEY_PATH/#\~/$HOME}"
  [[ -r "$key" ]] || { echo "Unreadable ASC_KEY_PATH" >&2; exit 1; }
  provisioning+=(-authenticationKeyPath "$key" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
fi

if [[ ${1:-} == validate ]]; then
  : "${key:?Validation requires the App Store Connect API key}"
  [[ -f "$2" ]] || { echo "Package not found: $2" >&2; exit 1; }
  export API_PRIVATE_KEYS_DIR
  API_PRIVATE_KEYS_DIR=$(dirname "$key")
  exec xcrun altool --validate-app "$2" --api-key "$ASC_KEY_ID" --api-issuer "$ASC_ISSUER_ID"
fi

[[ -z "$(git status --porcelain)" ]] || { echo "working tree is not clean" >&2; exit 1; }
[[ $(git rev-parse --is-shallow-repository) == false ]] || { echo "full history required for build number" >&2; exit 1; }
build=$(git rev-list --count HEAD)
out="$PWD/.build/store/$build"
archive="$out/SmolStep.xcarchive"
scripts/build-occt.sh
xcodegen generate --spec store.yml --quiet
xcodebuild -project SmolStepStore.xcodeproj -scheme SmolStep -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath .build/DerivedData-store \
  -archivePath "$archive" CURRENT_PROJECT_VERSION="$build" "${provisioning[@]}" archive -quiet

xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist scripts/store-export.plist \
  -exportPath "$out/export" "${provisioning[@]}"
pkg="$out/export/SmolStep.pkg"
pkgutil --check-signature "$pkg"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
pkgutil --expand-full "$pkg" "$tmp/expanded"
app="$tmp/expanded/dev.rocry.smolstep.pkg/Payload/SmolStep.app"
codesign --verify --deep --strict "$app"
codesign -dvv "$app" 2>&1 | grep '^Authority=Apple Distribution: .* (C9FPMJGKC4)$'
for file in ThirdParty/OCCT/{LICENSE_LGPL_21.txt,OCCT_LGPL_EXCEPTION.txt,README.md} LICENSE Store/Privacy.txt; do
  cmp "$file" "$app/Contents/Resources/${file##*/}"
done
cmp Core/PrivacyInfo.xcprivacy "$app/Contents/Frameworks/SmolStepCore.framework/Resources/PrivacyInfo.xcprivacy"
echo "Mac App Store package: $pkg"
