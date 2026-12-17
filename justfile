# List recipes
default:
    @just --list

# Build the minimal static OpenCascade into .build/occt
occt:
    scripts/build-occt.sh

# Build the step-probe spike CLI
probe: occt
    cmake -S spike -B .build/spike -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_PREFIX_PATH="$PWD/.build/occt/8.0.2" >/dev/null
    cmake --build .build/spike
    strip -o .build/spike/step-probe.stripped .build/spike/step-probe

# Measure a STEP file: time, memory, triangles
measure FILE *ARGS: probe
    /usr/bin/time -l .build/spike/step-probe "{{FILE}}" {{ARGS}}
