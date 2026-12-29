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

# Ask Apple to validate a package against an existing app record
store-validate PKG:
    scripts/store.sh validate "{{PKG}}"
