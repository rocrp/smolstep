occt := ".build/occt/8.0.2"

# List recipes
default:
    @just --list

# Build the minimal static OpenCascade into .build/occt
occt:
    scripts/build-occt.sh

# Build the importer core and the smolstep-import CLI
core: occt
    cmake -S Core -B .build/core -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_PREFIX_PATH="$PWD/{{occt}}" >/dev/null
    cmake --build .build/core

# Import FILE into a blob and print a summary
import FILE OUT="/tmp/smolstep.smolblob": core
    .build/core/smolstep-import "{{FILE}}" "{{OUT}}"

# Rewrite the IGES test fixtures in Tests/Fixtures
iges-fixtures: core
    cmake --build .build/core --target make-iges-fixtures
    .build/core/make-iges-fixtures Tests/Fixtures

# Build the step-probe spike CLI
probe: occt
    cmake -S spike -B .build/spike -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_PREFIX_PATH="$PWD/{{occt}}" >/dev/null
    cmake --build .build/spike
    strip -o .build/spike/step-probe.stripped .build/spike/step-probe

# Measure a STEP file with the spike probe: time, memory, triangles
measure FILE *ARGS: probe
    /usr/bin/time -l .build/spike/step-probe "{{FILE}}" {{ARGS}}

# Generate the Xcode project
gen:
    xcodegen generate --quiet

# Build the app (Debug) into .build/DerivedData
app: occt gen
    xcodebuild -project SmolStep.xcodeproj -scheme SmolStep -configuration Debug -derivedDataPath .build/DerivedData -allowProvisioningUpdates build -quiet

# Build and launch the app, optionally opening FILE
run FILE="": app
    open -n .build/DerivedData/Build/Products/Debug/SmolStep.app {{ if FILE != "" { "--args" } else { "" } }}

# Run unit tests
test: occt gen
    xcodebuild -project SmolStep.xcodeproj -scheme SmolStep -derivedDataPath .build/DerivedData -allowProvisioningUpdates test -quiet

# Build a Developer ID signed, notarized and stapled DMG into .build/release
release:
    scripts/release.sh

# Archive and export a signed Mac App Store package locally
store:
    scripts/store.sh

ruby_bin := "/opt/homebrew/opt/ruby@3.2/bin"
fastlane := 'PATH="' + ruby_bin + ':$PATH" FASTLANE_SKIP_UPDATE_CHECK=1 FASTLANE_OPT_OUT=1 bundle exec fastlane mac'

# Install pinned Fastlane dependencies
bundle-install:
    PATH="{{ruby_bin}}:$PATH" bundle install

# Load the listing offline, optionally checking an exported package too
store-check PKG="":
    {{fastlane}} check pkg:"{{PKG}}"

# Validate a signed package with Apple, without uploading a build
store-validate PKG:
    {{fastlane}} validate_pkg pkg:"{{PKG}}"

# Upload only the specified package to the existing app
store-upload PKG:
    {{fastlane}} upload_pkg pkg:"{{PKG}}"

# Push listing text, review notes, attachment and age rating
store-metadata:
    {{fastlane}} metadata

# Replace the draft Mac screenshots for both locales
store-screenshots:
    {{fastlane}} screenshots

# Replace draft privacy answers using an Apple ID session, without publishing
store-privacy:
    {{fastlane}} privacy

# Select a processed build and submit this Mac version for review
store-submit BUILD:
    {{fastlane}} submit build:"{{BUILD}}"
