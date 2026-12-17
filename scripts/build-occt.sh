#!/usr/bin/env bash
# Build a minimal static OpenCascade for SmolStep (STEP reader, XCAF, meshing).
# Output: .build/occt/<version>/{include,lib}. Skips everything when that install was made by
# this exact script (stamp file), so CI can restore it from a cache; otherwise re-running
# reuses the existing build tree.
set -euo pipefail

OCCT_TAG="V8_0_2"
OCCT_VERSION="8.0.2"
OCCT_SHA256="4b3ecaa559cd4f772a8a763668ca692bf79a36b05c41e8871139eb8d4625de9c"

root="$(cd "$(dirname "$0")/.." && pwd)"
work="$root/.build"
src="$work/occt-src-$OCCT_VERSION"
bld="$work/occt-build-$OCCT_VERSION"
out="$work/occt/$OCCT_VERSION"
tarball="$work/occt-$OCCT_VERSION.tar.gz"

stamp="$out/.built-by"
script_hash="$(shasum -a 256 "$0" | cut -d' ' -f1)"
if [[ -f "$stamp" && "$(cat "$stamp")" == "$script_hash" ]]; then
  echo "OCCT $OCCT_VERSION already built at $out"
  exit 0
fi

mkdir -p "$work"
if [[ ! -f "$tarball" ]]; then
  curl -fsSL -o "$tarball" "https://github.com/Open-Cascade-SAS/OCCT/archive/refs/tags/$OCCT_TAG.tar.gz"
fi
echo "$OCCT_SHA256  $tarball" | shasum -a 256 -c - >/dev/null || {
  echo "checksum mismatch for $tarball" >&2
  exit 1
}
if [[ ! -d "$src" ]]; then
  mkdir -p "$src"
  tar xzf "$tarball" -C "$src" --strip-components=1
fi

cmake -S "$src" -B "$bld" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 \
  -DCMAKE_C_FLAGS="-ffunction-sections -fdata-sections" -DCMAKE_C_FLAGS_RELEASE="-Os -DNDEBUG" \
  -DCMAKE_CXX_FLAGS="-ffunction-sections -fdata-sections" -DCMAKE_CXX_FLAGS_RELEASE="-Os -DNDEBUG" \
  -DINSTALL_DIR="$out" \
  -DBUILD_LIBRARY_TYPE=Static \
  -DBUILD_MODULE_FoundationClasses=ON \
  -DBUILD_MODULE_ModelingData=ON \
  -DBUILD_MODULE_ModelingAlgorithms=ON \
  -DBUILD_MODULE_ApplicationFramework=ON \
  -DBUILD_MODULE_DataExchange=ON \
  -DBUILD_MODULE_Visualization=ON \
  -DBUILD_MODULE_Draw=OFF \
  -DBUILD_GTEST=OFF \
  -DBUILD_DOC_Overview=OFF \
  -DUSE_OPENGL=OFF -DUSE_GLES2=OFF -DUSE_FREETYPE=OFF -DUSE_FREEIMAGE=OFF \
  -DUSE_TK=OFF -DUSE_TCL=OFF -DUSE_TBB=OFF -DUSE_VTK=OFF -DUSE_FFMPEG=OFF \
  -DUSE_OPENVR=OFF -DUSE_RAPIDJSON=OFF -DUSE_DRACO=OFF -DUSE_XLIB=OFF -DUSE_EIGEN=OFF \
  >/dev/null

cmake --build "$bld"
cmake --install "$bld" >/dev/null
echo "OCCT $OCCT_VERSION installed to $out"
echo "$script_hash" > "$stamp"
