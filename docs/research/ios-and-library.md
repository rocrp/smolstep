# Research: SmolStep on iOS/iPadOS and as an Embeddable Swift Library

Date: 2026-12-30  
Scope: Feasibility, architecture, legal posture, memory limits, and effort estimates for:
1. A standalone iOS/iPadOS SmolStep viewer app (STEP, IGES, 3MF, STL).
2. A reusable Swift Package + XCFramework library that the owner's other iOS and macOS Swift apps can embed ("add a package, hand it a file URL, get a view").

No product code was modified. All build experiments were run in `~/w/_tmp/smolstep-ios-probe` and removed afterward.

---

## Verdicts

### 1. Standalone iOS/iPadOS App — **Yes, cleanly feasible (~1–2 weeks for MVP)**

- **Zero kernel or renderer blockers.** OpenCascade 8.0.2 (`TKDESTEP`, `TKDEIGES`, `TKXCAF`, `TKMesh` and transitive dependencies) compiles unmodified for `iphoneos` arm64 and `iphonesimulator` arm64, producing a **14.24 MB stripped** (`6.11 MB` gzipped) dynamic `SmolStepCore.framework` that links **only** `libz`, `libc++`, and `libSystem` (no AppKit, no UIKit, no IOKit, no private frameworks).
- **The entire rendering and geometry/state core already compiles for iOS unchanged.** All 7 non-UI Swift files (`MeshModel`, `Camera`, `Explode`, `SmartGroup`, `DocumentState`, `SavedState`, `Renderer` — 1,424 lines) and `Shaders.metal` (86 lines) compiled cleanly for `arm64-apple-ios18.0` and `arm64-apple-ios18.0-simulator` under Swift 6 with zero edits.
- **Real costs and trade-offs:**
  - **No XPC crash/OOM isolation.** Import runs in-process on a serial queue/actor. A malformed file that crashes OCCT or a huge STEP file that exceeds Jetsam will terminate the app process instead of an isolated helper.
  - **Memory limits bound STEP file sizes.** Expect comfortable STEP import up to ~30–50 MB on 4 GB iPhones, ~50–120 MB on 6 GB iPhones, and ~100–200 MB on 8 GB+ iPhones/M-series iPads (with `com.apple.developer.kernel.increased-memory-limit`). 3MF and STL scale much higher.
  - **iOS Quick Look cannot run OCCT in-process.** iOS Quick Look preview extensions are capped around ~50–120 MB, whereas even a 2.6 MB KiCad STEP board peaks at 226 MB. An iOS Quick Look extension can only render already-cached `.smolblob` files (and small STL/3MF) and fall back to the text product-name scan for uncached STEP/IGES.
  - **UI rewrite.** ~1,019 lines of AppKit UI (`ViewerMTKView`, `ViewerViewController`, `InspectorViewController`, `PartTreeViewController`, `DocumentWindowController`, `StepDocument`, `AppDelegate`) need an iOS/iPadOS UIKit or SwiftUI twin.
  - **One C++ portability fix.** `Core/src/xcaf.cpp` reads IGES via `/dev/fd/N`, which is blocked by the iOS Seatbelt sandbox; adding a path-based entry point (`smol_import_path`) fixes it in ~15 lines.
  - **LGPL posture (standalone MIT app).** Identical to Mac App Store (decision 39): accepted risk, full source + OCCT build script public.

### 2. Embeddable Library (iOS + macOS) — **Yes, cleanly feasible (~3–5 days for v1), with an important LGPL caveat for closed apps**

- **Build & packaging proved end-to-end.** A 3-slice dynamic `SmolStepCore.xcframework` (`macos-arm64`, `ios-arm64`, `ios-arm64-simulator`) packages to **40 MB uncompressed / 18.42 MB zipped** (`zip -ry -9`). A test Swift 6 SPM package referencing it as `.binaryTarget` built cleanly via `xcodebuild` for macOS, iOS device, and iOS Simulator, and via `swift build` on macOS.
- **Host app binary impact:** Adds ~14 MB unpacked (~6 MB App Store download slice) per platform, plus ~19 KB for the Metal shader library.
- **API ergonomics:** "Add a package, hand it a file URL, get a view" fits naturally on top of the existing `MeshModel` + `DocumentState` + `Renderer` architecture (`StepViewer(url:)` in SwiftUI, plus UIKit/AppKit view controllers for non-SwiftUI callers).
- **Critical LGPL 2.1 distinction for his other apps:**
  - **Personal/unreleased apps or open-source apps:** No new legal issue (LGPL distribution rules trigger only on distribution; open-source apps satisfy §6(a) like SmolStep).
  - **Closed-source distributed apps:** **Never statically link OCCT** into a closed host app (that triggers LGPL 2.1 §6(a), requiring you to ship relinkable `.o`/`.a` object files for the entire host app; the OCCT exception covers only header material, not static libraries). Instead, ship `SmolStepCore.xcframework` as an **embedded dynamic framework** (MIT `Core/` + OCCT inside, full source + build script public). On direct-distributed macOS apps this satisfies §6(b) (provided the app's EULA allows debugging modifications to the library). On closed **iOS/Mac App Store** apps, dynamic linking is the industry-standard best-effort approach and avoids the blatant §6(a) violation, but still carries the known App Store DRM/re-signing caveat (the same residual uncertainty noted in decision 39).
  - **Zero-LGPL escape hatch:** Splitting the library so `SmolStepViewer` renders `.smolblob` files with **zero OCCT dependency** lets any closed app display pre-converted CAD models with pure MIT code and zero LGPL obligations.

---

## Empirical Evidence: What Was Run vs. Only Read

### Actually Executed and Measured (Xcode 27 / macOS 27.3 / iOS 27.3 SDK, Apple Silicon 20-core Mac)

| Experiment | Command / Target | Result |
|---|---|---|
| OCCT 8.0.2 `iphoneos` arm64 build | CMake `CMAKE_SYSTEM_NAME=iOS`, `-Os`, `-ffunction-sections -fdata-sections`, targets `TKDESTEP TKDEIGES TKXCAF TKMesh` (4,920 objects) | **Succeeded cleanly** in **203 s** (0 source patches); static `.a` libs: 121 MB |
| OCCT 8.0.2 `iphonesimulator` arm64 build | Same, `CMAKE_OSX_SYSROOT=iphonesimulator` | **Succeeded cleanly** in **201 s** (0 source patches); static `.a` libs: 121 MB |
| `Core/src/*.cpp` + dynamic `SmolStepCore.framework` (`iphoneos`) | `clang++ -std=c++17 -Os -dynamiclib -Wl,-dead_strip -Wl,-exported_symbols_list,Core/exports.txt` + `-lz` only | **Succeeded cleanly.** Unstripped: **19.87 MB** (19,870,872 B); `strip -x`: **14.24 MB** (14,238,728 B); `gzip -9`: **6.11 MB** (6,113,501 B) |
| `Core/src/*.cpp` + dynamic `SmolStepCore.framework` (`iphonesimulator`) | Same, `arm64-apple-ios18.0-simulator` | **Succeeded cleanly.** Unstripped: **19.79 MB** (19,794,960 B); `strip -x`: **14.12 MB** (14,118,816 B); `gzip -9`: **6.21 MB** (6,212,962 B) |
| `SmolStepCore` linkage & ABI audit | `otool -L`, `vtool -show-build`, `nm -gU` | Links **only** `libz.1.dylib`, `libc++.1.dylib`, `libSystem.B.dylib`. Exports **only** `_smol_import`. Valid `IOS` / `IOSSIMULATOR` `LC_BUILD_VERSION` (minos 18.0). Notably, macOS `project.yml` also does not need `-framework AppKit -framework IOKit` once `-dead_strip` runs. |
| 3-slice `SmolStepCore.xcframework` | `xcodebuild -create-xcframework` (`macos-arm64` 13.73 MB stripped + `ios-arm64` 14.24 MB + `ios-arm64-simulator` 14.12 MB) | **Succeeded cleanly.** Uncompressed: **40 MB**. Zipped (`zip -ry -9`): **18.42 MB** (18,417,605 B). *(Gotcha: omitting `-y` duplicates macOS framework symlinks and bloats the zip to 30.55 MB.)* |
| SPM `.binaryTarget` consumer smoke test | Swift 6 package `SmolStepKit` importing `SmolStepCore` and calling `smol_import` | **Built cleanly** across `xcodebuild -destination 'generic/platform=macOS'`, `generic/platform=iOS`, `generic/platform=iOS Simulator`, and `swift build` (4.95 s). |
| `App/Shaders.metal` for iOS | `xcrun -sdk iphoneos` & `iphonesimulator` `metal` + `metallib` | **Succeeded cleanly** (0 warnings). Compiled `.metallib`: **19 KB**. |
| 7 shared Swift files for iOS | `swiftc -swift-version 6 -wmo` on `MeshModel`, `Camera`, `Explode`, `SmartGroup`, `DocumentState`, `SavedState`, `Renderer` | **Compiled cleanly with zero edits** for `arm64-apple-ios18.0` (854 KB `.o`) and `arm64-apple-ios18.0-simulator` (836 KB `.o`). |
| iOS 27.3 SDK header audit | Inspected `xpc/connection.h`, `ExtensionFoundation.swiftinterface`, `ExtensionKit.swiftinterface`, `malloc/malloc.h`, `os/proc.h`, `QuickLook/QLPreviewingController.h` | Confirmed `os_proc_available_memory()`, `malloc_zone_pressure_relief()`, `QLPreviewingController`, and iOS 26+ `ExtensionFoundation` `AppExtensionPoint` / `AppExtensionProcess` availability. |

### Only Read / Reasoned (Not Executed on Physical iOS Hardware)

- **On-device iPhone runtime behavior:** Did not run OCCT import or Metal draw calls on a physical iPhone or booted iOS Simulator. Memory ceilings, Jetsam behavior, thermal/CPU import times on A-series silicon, and whether iOS reclaims `MALLOC_LARGE (empty)` pages under memory pressure are reasoned from `docs/spike-2026-12.md` measurements plus Apple/Darwin documentation.
- **iOS Seatbelt denial of `/dev/fd/N` for IGES:** Confirmed from OCCT source (`IGESFile_Read.cxx` uses file-path `igesread`) and iOS sandbox documentation; not runtime-tested on device.
- **App Store Connect / TestFlight validation:** Did not archive or upload an iOS build containing `SmolStepCore.xcframework` or an iOS Quick Look extension.
- **Legal analysis:** Read `ThirdParty/OCCT/LICENSE_LGPL_21.txt`, `OCCT_LGPL_EXCEPTION.txt`, `adm/cmake/OpenCASCADELicense.cmake`, and public precedent; not formal legal counsel.

---

## Codebase Portability Audit

Total codebase is ~4,786 lines. Roughly **70% of the core + logic + rendering** is already platform-independent.

| Layer | Files | Lines | iOS Status | Needed Changes |
|---|---:|---:|---|---|
| **C/C++ Importer** | `Core/include/smolstep/*`, `Core/src/*` | 1,982 | **Builds cleanly** | Add `smol_import_path(const char* inPath, int outFd, ...)` (or optional path arg) so `importIges` avoids `/dev/fd/N` on iOS. Add `module.modulemap` and remove unused `-framework AppKit -framework IOKit` on macOS. |
| **Model & CAD Logic** | `MeshModel`, `Explode`, `SmartGroup`, `DocumentState`, `SavedState` | 1,028 | **Compiles unchanged** | Mark public API for library; in `SavedState`, treat content-hash key as primary on iOS (Files/Document Picker URLs can move or be temporary). |
| **Metal Renderer** | `Camera`, `Renderer`, `Shaders.metal` | 464 | **Compiles unchanged** | 1. Load shaders via `device.makeDefaultLibrary(bundle: .module)` (with `makeLibrary(source:)` fallback for CLI `swift test`).<br>2. Flip Y in `pick(at:in:)` for UIKit top-left coordinates (`bounds.height - point.y`).<br>3. Memoryless 4× MSAA targets (`storageMode = .memoryless`) are already optimal for Apple iOS tile GPUs. |
| **Import Transport & Cache** | `ImportClient.swift`, `Importer/main.cpp` | 206 | **macOS XPC only** | Split shared cache/hashing from `ImportBackend` protocol: keep XPC backend in macOS standalone app; add serial in-process backend (`InProcessImporter`) for iOS and embedded library. Handle `startAccessingSecurityScopedResource()` and iOS App Group naming (`group.dev.rocry.smolstep`). |
| **AppKit UI** | `ViewerMTKView`, `ViewerViewController`, `InspectorViewController`, `PartTreeViewController`, `DocumentWindowController`, `StepDocument`, `AppDelegate`, `main` | 1,019 | **Needs iOS twin** | See UI twin breakdown below. |
| **Quick Look** | `Preview/PreviewViewController.swift` | 89 | **Needs iOS twin** | `QuickLook.QLPreviewingController` exists on iOS, but must be cache-only / small-mesh-only due to strict extension memory caps. |

### AppKit Parts Needing a UIKit / SwiftUI Twin

1. **`ViewerMTKView.swift` (66 lines):** Replace `NSEvent` mouse/trackpad handlers with `UIPanGestureRecognizer` (1-finger orbit), 2-finger `UIPanGestureRecognizer` (pan), `UIPinchGestureRecognizer` (zoom), `UITapGestureRecognizer` (pick, flipping Y), double-tap (fit), plus optional iPadOS trackpad/scroll/hover (`UIHoverGestureRecognizer` / `UIPanGestureRecognizer` with `.scroll`). Wrap in `UIViewRepresentable` / `NSViewRepresentable` for SwiftUI consumers.
2. **`ViewerViewController.swift` (145 lines):** Loading spinner, error state, and floating mm size readout pill (trivial in SwiftUI or UIKit).
3. **`InspectorViewController.swift` (123 lines):** Explode slider & axis picker, section plane toggle/axis/slider/mm readout/flip, edges & X-ray toggles. Maps cleanly to a half-height `.sheet` / `UISheetPresentationController` on iPhone and a trailing `.inspector` / sidebar on iPad.
4. **`PartTreeViewController.swift` (238 lines):** `NSOutlineView` with selection sync, badges, context menu (Hide/Isolate/Select Similar/Group/Ungroup/Lock), and drag-to-group. Maps to `UICollectionView` outline list (`UICollectionLayoutListConfiguration`) or SwiftUI `List` / `OutlineGroup` with swipe actions + context menu. Drag-to-group works well on iPad; on iPhone, multi-select + "Group / Move to Group" menu is far more usable.
5. **`DocumentWindowController.swift` (300 lines):**
   - `NSSplitViewController` + `NSToolbar` → `NavigationSplitView` / `UISplitViewController` on iPad; full-screen canvas + bottom floating explode bar + toolbar sheets on iPhone.
   - `viewerController.view.displayLink(...)` (macOS 14+ `NSView` API) → `CADisplayLink(target:selector:)` on iOS (same 1.2 s cubic ease-in-out math).
   - `NSSound.beep()` → `UINotificationFeedbackGenerator` / haptics on iOS.
6. **`StepDocument.swift` + `AppDelegate.swift` (136 lines):** `NSDocument` / `NSDocumentController` → `UIDocumentBrowserViewController` or SwiftUI `DocumentGroup(viewing:)` / `.fileImporter`, with `CFBundleDocumentTypes`, `UTImportedTypeDeclarations`, and `LSSupportsOpeningDocumentsInPlace = YES`. Note: on iOS, files opened from Files / iCloud Drive / AirDrop require `url.startAccessingSecurityScopedResource()` before opening `FileHandle`.

---

## XPC Replacement on iOS & Failure Modes

### Why There Is No Practical Out-of-Process Importer on iOS

1. **No third-party XPC services:** macOS `XPCServices/*.xpc` bundles are not supported for third-party iOS apps.
2. **iOS 26+ `ExtensionFoundation` (`AppExtensionPoint` / `AppExtensionProcess`) does not solve OCCT memory:** Inspecting the iOS 27.3 SDK (`ExtensionFoundation.swiftinterface`) confirms that iOS 26.0 added `AppExtensionPoint` with `Scope(restriction: .application)`, `UserInterface(false)`, and `AppExtensionProcess` (`makeXPCConnection` / `makeXPCSession`). However:
   - iOS enforces strict extension Jetsam ceilings on helper extensions (~35–100 MB), and `com.apple.developer.kernel.increased-memory-limit` does not reliably raise private helper extension ceilings. Even a 2.6 MB KiCad STEP file peaks at **226 MB** in OCCT, so an ExtensionKit helper would be Jetsam-killed on almost every real STEP file.
   - An SPM library cannot bundle an `.appex` extension into a host app automatically anyway; a drop-in library must work in-process.

### What Replaces It

An **`ImportBackend` protocol** with two implementations:
- **macOS standalone SmolStep app:** Keeps the existing `XPCImportBackend` (`SmolStepImporter.xpc` with `MallocLargeCache=0` and process exit after import). Zero regression on macOS.
- **iOS app & embedded `SmolStepKit` library (iOS + macOS):** Uses **`InProcessImportBackend`** — a Swift `actor` (or serial `DispatchQueue`, mandatory because OCCT's STEP/IGES reader uses non-thread-safe global state) that calls `smol_import_path` / `smol_import` directly into a temporary file, moves the completed `.smolblob` into the cache, and maps it with `MeshModel(contentsOf:)`.

### What Happens on a Crash, Huge File, or Repeated Imports

| Scenario | macOS XPC Helper | iOS / Library In-Process | Mitigation |
|---|---|---|---|
| **Malformed file (OCCT C++ exception)** | Caught in `smol_import`; returns `SMOL_IMPORT_INTERNAL` | **Same — safe.** `Core/src/importer.cpp` catches `ImportError`, `Standard_Failure`, `std::exception`. | Already handled. |
| **OCCT native crash (segfault / null deref / stack overflow)** | Helper dies; app catches XPC disconnect and shows error | **Crashes the entire host app immediately.** | Cache blob after first success; guard against zero-byte/corrupt headers before invoking OCCT; keep OCCT updated. |
| **Huge STEP file (exceeds Jetsam)** | Helper killed; app stays alive and shows error | **Jetsam `SIGKILL`s the entire host app immediately** (no Swift `catch`, no crash dialog). | Pre-flight gate using `os_proc_available_memory()` vs estimated peak RAM; request `increased-memory-limit` entitlement; drop previous model's GPU buffers before importing a new one. |
| **Post-import `MALLOC_LARGE` retention** | Helper exits → 100% RAM returned (`MallocLargeCache=0` also drops footprint 657 → 34 MB) | **Risk:** `spike/step_probe.cpp` already called `malloc_zone_pressure_relief(nullptr, 0)` after closing the OCCT doc, yet macOS `phys_footprint` stayed at **657 MB** (out of 909 MB peak) vs **34 MB** with `MallocLargeCache=0`. An iOS app or host app cannot set `MallocLargeCache=0` in `Info.plist`. | **Must profile on a real iPhone in Stage 1.** On iOS, Jetsam memory pressure may reclaim purgeable large-cache pages automatically, or we may need OCCT's `Standard_MMgrOpt` / custom allocator / `isInParallel = false` in `BRepMesh_IncrementalMesh` to avoid large-magazine retention across back-to-back imports. |

---

## Expected iPhone Memory & File-Size Limits

### Baseline Measurements (`docs/spike-2026-12.md`, macOS arm64, OCCT 8.0.2)

| File | Size | Faces / Tris | Import Time (M-series Mac) | Peak RSS | Output `.smolblob` | Steady-State App RAM |
|---|---:|---:|---:|---:|---:|---:|
| KiCad `Populated.step` | 2.6 MB | 1,993 / 37k | 0.86 s | **226 MB** (~87×) | 1.7 MB | ~35–50 MB |
| build123d `Assembly.step` | 47 MB | 11,907 / 327k | 5.91 s | **909 MB** (~19×) | 12.6 MB | ~100 MB |

**Reasoning:**
- **Import peak RAM** is dominated by OCCT's STEP entity graph + XCAF document + parallel `BRepMesh` `IncAllocator` blocks: roughly **10–20× file size** for large assemblies (47 MB → 909 MB), with a fixed/density floor of ~150–250 MB on small multi-part boards (2.6 MB → 226 MB).
- **Steady-state viewing RAM** after import is small: the mapped `.smolblob` + Metal `.storageModeShared` vertex/index/edge buffers ≈ **2× blob size** (~25–30 MB for a 47 MB STEP) plus ~30–60 MB app/Metal overhead. (4× MSAA uses `.memoryless` tile targets and costs ~0 MB RAM.)
- **3MF / STL** skip OCCT completely and peak at roughly **3–5× uncompressed mesh data**, so large 3MF/STL meshes are far cheaper than STEP/IGES of the same size.

### Expected Limits on iPhone / iPad Hardware

Foreground Jetsam ceilings vary by OS version and background pressure, but community/Apple benchmarks put typical usable headroom roughly here:

| Device Tier | Typical Jetsam Cap (Default → With `increased-memory-limit`) | Expected Safe STEP Import Size | Limiting Factor |
|---|---:|---:|---|
| **4 GB iPhone** (iPhone 12/13, SE 3) | ~1.4–2.0 GB → ~2.0–2.4 GB | **~30–50 MB** (dense assemblies may hit limit at ~30 MB) | Jetsam OOM during STEP read/mesh |
| **6 GB iPhone** (iPhone 14/15, 14 Pro) | ~2.0–2.8 GB → ~3.5–4.0 GB | **~50–120 MB** | Jetsam OOM; 10–30 s import wait |
| **8 GB+ iPhone / M-series iPad** (iPhone 15 Pro/16/17, iPad Air/Pro) | ~3.0–4.0 GB → ~5–6+ GB (iPad up to 12+ GB) | **~100–200+ MB** | CPU import time (~20–60 s) & thermal throttling before RAM runs out |
| **iOS Quick Look Extension** | **~50–120 MB** | **0 MB uncached STEP/IGES** (cached `.smolblob` up to ~30 MB; small STL/3MF only) | Hard extension memory cap |

**Recommended pre-flight guard (in-process importer):**
- Query `os_proc_available_memory()` before calling OCCT.
- For STEP/IGES, estimate required headroom conservatively as `max(250 MB, fileSize * 20)`. If `estimated > available * 0.7`, refuse cleanly with an actionable error (or prompt the user to retry with coarser deflection / serial meshing) instead of letting Jetsam kill the host app.
- For an embedded library inside another app that already holds its own memory (images, DB, UI), available headroom will be lower than in a standalone viewer — making the `os_proc_available_memory()` check essential.

---

## Licensing Analysis: OCCT 8.0.2 (LGPL 2.1 + Exception) on iOS & Inside Other Apps

### What the License Actually Says

1. **The OCCT Exception (`ThirdParty/OCCT/OCCT_LGPL_EXCEPTION.txt`) is narrow:** It exempts only object code incorporating material from OCCT **header files** (templates, inline functions, CDL generics). It does **not** exempt statically linked `.a` code from LGPL 2.1 Section 6.
2. **OCCT 8.0.2's own build system warns explicitly** (`adm/cmake/OpenCASCADELicense.cmake:36`): *"When distributing an application statically linked with OCCT under LGPL 2.1, provide the materials required by section 6 to relink with a modified OCCT library. For LGPL distribution, review how users can use a modified OCCT library and the distribution terms."*
3. **LGPL 2.1 Section 6** offers two main compliance paths for a work that uses the Library (plus the preamble requirement that your terms permit modification for the user's own use and reverse engineering for debugging such modifications):
   - **§6(a) (static linking):** Provide OCCT source + complete source or relinkable object files (`.o`/`.a`) of the **application** so a user can relink it with a modified OCCT.
   - **§6(b) (dynamic linking):** Link via a shared library mechanism so the user can swap in a modified interface-compatible version of the library.

### Matrix by Distribution Scenario

| Scenario | Recommended Linkage | LGPL 2.1 Compliance Posture |
|---|---|---|
| **1. SmolStep standalone iOS App Store app** (all code MIT & public) | Dynamic `SmolStepCore.framework` (or static, same as Mac) | **Same accepted risk as decision 39 (Mac App Store).** §6(a) is satisfied by public MIT source + `scripts/build-occt.sh` (anyone can rebuild and sideload onto their own iPhone with Xcode + free Apple ID). Residual risk: unresolved tension between Apple's App Store EULA/FairPlay DRM and LGPL "no further restrictions." Open Cascade itself distributes CAD Assistant on the iOS App Store. |
| **2. Owner's other apps — personal / internal only** (not distributed to third parties) | Either dynamic or static | **No LGPL compliance burden.** LGPL §6 obligations apply only upon distribution. |
| **3. Owner's other apps — open source** | Dynamic `SmolStepCore.xcframework` | **Same as Scenario 1.** Full source is public. |
| **4. Owner's other apps — closed source, direct macOS DMG** | **Dynamic `SmolStepCore.xcframework` (mandatory)** | **Strong §6(b) compliance.** Host app links dynamically across the 1-function C ABI (`smol_import`); `SmolStepCore`'s own MIT source + OCCT build script are public, so users can rebuild and drop in a replacement `SmolStepCore.framework`. Host app does **not** publish source or `.o` files. Ensure host app EULA does not forbid reverse engineering for debugging modifications to the LGPL library. |
| **5. Owner's other apps — closed source, iOS App Store / Mac App Store** | **Dynamic `SmolStepCore.xcframework` (never static!)** | **Pragmatic risk, stricter than Scenario 1.** Static linking into a closed App Store app is a clear §6(a) breach unless you ship `.o` files for the closed app. Dynamic `SmolStepCore.framework` avoids that breach and is the standard industry approach on iOS, **but** under a strict FSF reading, iOS code signing + App Store DRM prevent end users from swapping `Frameworks/SmolStepCore.framework` in a downloaded IPA. Three ways to eliminate this risk entirely if a closed commercial App Store app requires zero legal ambiguity: (a) open-source the host app, (b) buy a commercial OCCT license from Open Cascade (`occt3d.com`), or (c) pre-convert STEP→`.smolblob` off-device and embed only the MIT `SmolStepViewer` module (zero OCCT). |

**Key architectural takeaway:** Packaging `SmolStepCore.xcframework` as a **dynamic framework** (not a static library) and separating the **MIT viewer** from the **LGPL-wrapping importer** gives the cleanest legal boundary for every scenario at zero extra binary-size cost (Xcode embeds dynamic `.xcframework`s from SPM `.binaryTarget` automatically).

---

## Recommended Module Split

Keep one repository (`smolstep`). Extract the reusable code into a Swift Package (`Package.swift` at the repo root or `Packages/SmolStepKit`) consumed by:
1. The existing macOS Xcode project (`project.yml`, keeping its AppKit UI and XPC importer).
2. The new iOS/iPadOS app target.
3. Any of the owner's other iOS/macOS Swift apps via Swift Package Manager.

```
SmolStepKit (Swift Package, Swift 6, macOS 15+ / iOS 18+)
├── SmolStepCore.xcframework   [binaryTarget, dynamic framework, LGPL boundary]
│     • Slices: macos-arm64, ios-arm64, ios-arm64-simulator (~18.4 MB zipped)
│     • C API only: blob.h + importer.h (smol_import, smol_import_path)
│     • Statically links minimal OCCT 8.0.2 + Core/ (MIT); exports 2 C symbols
│
├── SmolStepModel              [library, pure Swift + simd + CryptoKit, MIT, ZERO OCCT]
│     • MeshModel, ExplodeLayout, SmartGroup, DocumentState, SavedState, BlobCache
│
├── SmolStepRenderer           [library, Swift + MetalKit, MIT, ZERO OCCT]
│     • Camera, Renderer (Bundle.module shaders), Shaders.metal
│     • PlatformMTKView (#if os(macOS) NSEvent / #if os(iOS) UIKit gestures)
│
├── SmolStepImporter           [library, depends on SmolStepCore + SmolStepModel]
│     • ImportBackend protocol (so macOS app plugs in XPCImportBackend)
│     • InProcessImporter actor (serial OCCT call, os_proc_available_memory() guard,
│       security-scoped URL handling, blob cache)
│
└── SmolStepView               [library, high-level drop-in UI, macOS + iOS]
      • SwiftUI: StepViewer(url:) / StepViewer(model:) / StepViewer(state:)
      • UIKit / AppKit: SmolStepViewController / SmolStepNSView
      • Configurable chrome: canvas-only (default for embedding), optional explode
        slider, section controls, part tree, edges/X-ray toggles
```

### Target Ergonomics for the Owner's Other Apps

```swift
import SmolStepView

struct PartDetailScreen: View {
    let stepFileURL: URL

    var body: some View {
        StepViewer(url: stepFileURL)
            .stepControls([.explode, .fit, .edges])   // or [] for bare 3D orbit/zoom
    }
}
```

And for a closed app that ships pre-converted `.smolblob` files with **zero OCCT / zero LGPL**, it imports only `SmolStepModel` + `SmolStepRenderer` (or `StepViewer(blobURL:)` without linking `SmolStepImporter` / `SmolStepCore`).

---

## Main Risks

| Severity | Risk | Why It Matters | Mitigation |
|---|---|---|---|
| **High** | **Post-import `MALLOC_LARGE` footprint retention on iOS** | On macOS, `step-probe` retained 657 MB after closing OCCT even with `malloc_zone_pressure_relief(nullptr, 0)`. Opening 2–3 STEP files in one iOS session could exhaust Jetsam if iOS doesn't reclaim those pages promptly. | Test on a physical iPhone in Stage 1 (open `Populated.step` and `Assembly.step` back-to-back in Instruments VM Tracker). If pages stay dirty, evaluate `Standard_MMgrOpt`, serial meshing (`isInParallel = false`), or a custom `NCollection_BaseAllocator`. |
| **High** | **In-process OCCT crash or Jetsam OOM kills host app** | No XPC isolation on iOS or inside an embedded library. | Pre-flight `os_proc_available_memory()` + size check; aggressive blob caching (OCCT runs only once per file hash); `increased-memory-limit` entitlement on standalone app; clear documentation for host app integration. |
| **Medium** | **LGPL 2.1 in closed App Store host apps** | Static linking violates §6(a); dynamic linking in closed App Store apps still has DRM ambiguity. | Always ship `SmolStepCore.xcframework` as a **dynamic** framework with public source/build scripts; keep `SmolStepViewer` decoupled from OCCT so `.smolblob`-only apps have zero LGPL dependency; keep commercial OCCT license as the formal fallback if a paid closed app requires it. |
| **Medium** | **Binary & CI build maintenance** | Building OCCT 8.0.2 for 3 slices takes ~10 min total (macOS ~4 min, iOS ~3.4 min, Simulator ~3.4 min) and must stay reproducible. | Pin `scripts/build-xcframework.sh` (extending `scripts/build-occt.sh`), cache OCCT builds in GitHub Actions, and attach `SmolStepCore.xcframework.zip` (~18.4 MB) to GitHub Releases with SHA-256 checksum in `Package.swift` (just like decision 17 anticipated). |
| **Low** | **IGES `/dev/fd/N` sandbox failure on iOS** | `Core/src/xcaf.cpp:337` opens `/dev/fd/<fd>`, blocked by iOS Seatbelt. | Add `smol_import_path` C entry point for in-process callers; keep `smol_import(fd, ...)` for macOS XPC. |
| **Low** | **Metal shader loading in Swift Packages** | `device.makeDefaultLibrary()` returns `nil` when `Shaders.metal` is inside a package bundle. | Use `device.makeDefaultLibrary(bundle: .module)` with runtime `makeLibrary(source:)` fallback. Also note `swift test` CLI doesn't compile `.metal` files without the fallback. |
| **Low** | **iOS touch UX vs desktop CAD expectations** | Drag-to-group in `NSOutlineView`, hover tooltips, keyboard shortcuts, and fine slider dragging need touch-native adaptations. | Keep iPhone UI focused (canvas + floating explode slider + bottom sheets for tree/section/display); bring full split-view + trackpad/pointer support on iPadOS. |

---

## Rough Effort Estimate (Staged)

Estimates assume one developer / agent-assisted workflow and reuse of the existing Mac code.

### Stage 0 — Core & XCFramework Plumbing (1–2 days)
- Add `smol_import_path` to `Core/include/smolstep/importer.h` & `Core/src/xcaf.cpp` (fixes iOS IGES).
- Remove unused `-framework AppKit -framework IOKit` from macOS `SmolStepCore` link flags.
- Add `scripts/build-xcframework.sh` to build stripped 3-slice dynamic `SmolStepCore.xcframework` (`macos-arm64`, `ios-arm64`, `ios-arm64-simulator`) with `module.modulemap` and `PrivacyInfo.xcprivacy`.
- Publish zipped XCFramework as a GitHub Release asset (or local path during development).

### Stage 1 — Embeddable Library `SmolStepKit` (2–3 days)
- Create `Package.swift` with `SmolStepCore`, `SmolStepModel`, `SmolStepRenderer`, `SmolStepImporter`, `SmolStepView`.
- Fix `Renderer.swift` (`Bundle.module` shader loading + Y-flip option for UIKit picking).
- Implement `ImportBackend` + `InProcessImporter` (serial actor, security-scoped URLs, `os_proc_available_memory()` guard, cache).
- Implement `UIKitViewerMTKView` (orbit, 2-finger pan, pinch zoom, tap pick, double-tap fit) and SwiftUI `StepViewer(url:)` wrapper.
- Wire macOS `SmolStep` app to consume `SmolStepModel` + `SmolStepRenderer` from the package so there is one source of truth.
- **Gate:** Embed in a tiny iOS test app and run on a **physical iPhone** with `Populated.step` (2.6 MB) and `Assembly.step` (47 MB) to measure actual peak RSS, import time, and post-import `MALLOC_LARGE` footprint retention.

### Stage 2 — First Integration in One of the Owner's Other Apps (0.5–1 day)
- Add `SmolStepKit` via SPM to one real target app (iOS or macOS).
- Validate embedding ergonomics, gesture conflicts (e.g. inside `ScrollView`/`NavigationStack`), and App Store / TestFlight archive validation (dynamic framework signing & privacy manifest).

### Stage 3 — Standalone iOS/iPadOS SmolStep App (5–8 days)
- Document browser (`UIDocumentBrowserViewController` or SwiftUI `DocumentGroup`), UTIs (`step`, `stp`, `igs`, `iges`, `3mf`, `stl`), Files/AirDrop open-in-place.
- Adaptive layout: full-screen canvas + floating explode bar + play animation (`CADisplayLink`) + sheets on iPhone; split view + sidebar tree + inspector on iPadOS.
- Part tree (hide, isolate, select similar, group/ungroup, lock, smart group), section plane controls, X-ray, edges, mm size pill, `SavedState` (content-hash primary).
- `com.apple.developer.kernel.increased-memory-limit` entitlement, iOS App Store metadata, screenshots, privacy details, and TestFlight pass.
- *(Optional, +1–2 days)* iOS Quick Look preview extension (`QLPreviewingController`) reading the shared App Group blob cache with text-scan fallback.

**Total:** ~4–6 days to have a working, device-tested library ready for his other apps; +5–8 days more for a polished standalone iOS/iPadOS App Store app.

---

## Open Decisions (Owner's Call)

1. **Sequence: Library first, or standalone iOS app first?**  
   Building Stage 0 + Stage 1 (`SmolStepKit`) first de-risks the physical-iPhone memory behavior in 3–5 days, immediately unlocks Question 2 for his other apps, and lets the Mac App Store 4-week distribution experiment (decision 36) inform whether a standalone iOS App Store listing is worth Stage 3.
2. **UI framework for iOS and `SmolStepView`:**  
   Decision 6 chose "AppKit, no SwiftUI" for the Mac app. For iOS and the embeddable library, **SwiftUI** (`StepViewer(url:)` wrapping UIKit/AppKit `MTKView`) is by far the fastest way to support both iOS/iPadOS adaptive layouts and drop-in embedding in SwiftUI host apps, while keeping the Mac standalone app pure AppKit. Confirm whether SwiftUI is acceptable for iOS + `SmolStepView`, or whether UIKit-only is preferred.
3. **LGPL posture for his other apps:**  
   Are the target host apps personal/internal, open source, or closed-source App Store apps? If any will be closed-source on the App Store, decide whether dynamic `SmolStepCore.xcframework` is an acceptable risk (like decision 39), or whether those apps should either buy a commercial OCCT license or consume pre-baked `.smolblob` files via the MIT-only `SmolStepRenderer` module.
4. **Formats in the library:**  
   Keep all 4 formats (STEP + IGES + 3MF + STL, **14.24 MB** stripped iOS slice) or offer a STEP+3MF+STL-only build (drops `TKDEIGES` + `TKBool`, saving ~2.4 MB stripped / ~0.5–0.8 MB compressed)? Default recommendation: keep all 4 so SmolStep and the library share one XCFramework binary.
5. **Minimum iOS deployment target:**  
   iOS 18.0 (matches macOS 15.0 generation, broad device coverage, SwiftUI `.inspector` + modern sheets) vs iOS 26.0 (latest SDK only). Recommendation: **iOS 18.0**.
6. **XCFramework distribution:**  
   Host prebuilt `SmolStepCore.xcframework.zip` (~18.4 MB) on GitHub Releases referenced by URL + SHA-256 in `Package.swift` (zero CMake build wait for consuming apps; matches decision 17), with `scripts/build-xcframework.sh` in-repo so anyone can rebuild it from source for LGPL §6.
