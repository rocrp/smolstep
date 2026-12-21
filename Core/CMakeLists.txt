cmake_minimum_required(VERSION 3.24)
project(smolstep_core CXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_OSX_ARCHITECTURES arm64)
set(CMAKE_OSX_DEPLOYMENT_TARGET 15.0)
find_package(OpenCASCADE CONFIG REQUIRED)

add_library(smolstep_core STATIC src/importer.cpp src/builder.cpp src/xcaf.cpp src/threemf.cpp src/stl.cpp src/editor.cpp)
target_include_directories(smolstep_core PUBLIC include PRIVATE ${OpenCASCADE_INCLUDE_DIR})
target_compile_options(smolstep_core PRIVATE -ffunction-sections -fdata-sections -Wall -Wno-deprecated-declarations)
target_link_libraries(smolstep_core PUBLIC TKDESTEP TKDEIGES TKXCAF TKMesh TKFillet TKOffset z)

# smolstep-import IN.step OUT.smolblob: the importer without the XPC service, for tests.
add_executable(smolstep-import ../tools/smolstep_import.cpp)
target_link_libraries(smolstep-import PRIVATE smolstep_core)
target_link_options(smolstep-import PRIVATE -Wl,-dead_strip)

# smolstep-edit-test [FIXTURE.stp]: exercises the CAD editor engine end-to-end.
add_executable(smolstep-edit-test ../tools/smolstep_edit_test.cpp)
target_link_libraries(smolstep-edit-test PRIVATE smolstep_core)
target_link_options(smolstep-edit-test PRIVATE -Wl,-dead_strip)

# smolstep-demo-blobs OUT_DIR [FIXTURE.stp]: generates demo blobs and prints benchmarks.
add_executable(smolstep-demo-blobs ../tools/smolstep_demo_blobs.cpp)
target_link_libraries(smolstep-demo-blobs PRIVATE smolstep_core)
target_link_options(smolstep-demo-blobs PRIVATE -Wl,-dead_strip)

# make-iges-fixtures DIR: writes the IGES test fixtures (see the source).
add_executable(make-iges-fixtures EXCLUDE_FROM_ALL ../tools/make_iges_fixtures.cpp)
target_include_directories(make-iges-fixtures PRIVATE ${OpenCASCADE_INCLUDE_DIR})
target_compile_options(make-iges-fixtures PRIVATE -Wno-deprecated-declarations)
target_link_libraries(make-iges-fixtures PRIVATE TKDEIGES TKXCAF TKPrim TKTopAlgo)
