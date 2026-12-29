# Decisions

Settled with the owner on 2026-12-17 (grilling round 1).

1. Build our own viewer. Do not fork Mayo or MacStep; study their code.
2. Parser: OpenCascade (XCAF for tree, instances, names, colors), statically linked behind a small C API so a Rust parser can replace it later.
3. Ship Quick Look (spacebar preview) in v1 alongside the app.
4. Budgets: DMG <= 15 MB, app <= 30 MB, idle RAM <= 80 MB, typical file (~100 parts, ~500k triangles) <= 250 MB, ~0 CPU when idle. Exceeding them is a bug.
5. Explode: hierarchy-aware by default. Slider t in [0,1] moves all levels at once; children explode about their parent sub-assembly's center. Flat files fall back to radial-from-center. Optional axis-constrained mode. Per-level sequential mode later.
6. macOS 15+, Apple Silicon only, Swift + AppKit + Metal. No SwiftUI (owner, 2026-12-17).
7. v1 features: part tree (search, hide, isolate); section plane like MacStep (axis X/Y/Z, position slider with mm readout and range, flip direction); per-part and total bounding-box dimensions in mm; X-ray; drag-and-drop open. Later: measure, per-part STL/3MF export, BOM export, explode GIF.
8. MIT for own code; OCCT statically linked with public source; notarized DMG on GitHub releases, Homebrew later.

Round 2 (2026-12-17). The owner chose Q1; delegated the rest, which take the recommended answers.

9. Spike first: a CLI that reads, transfers and meshes STEP, measuring read/mesh time, peak RSS and stripped size on `~/Downloads/Assembly.step` (47 MB) and a KiCad board. Use the latest OCCT (8.0.2) directly.
10. Quick Look v1: preview extension with orbit/zoom only. Finder thumbnails in v1.1. Uncached large files get a fallback: product names scanned from the file text, header info, "Open in SmolStep".
11. Mesh cache ships with Quick Look: one mmap-able blob (tree, meshes, edges, colors) in the App Group container, keyed by content hash + tessellation params + format version, LRU size cap, clear-cache action. The app loads from it and drops the B-rep. One embedded core framework shared by app and extensions.
12. Rigid/group: per-instance-path rigid toggle. STEP sub-assemblies not rigid by default. Manual groups only among siblings, rigid by default. PCB detected by geometry (dominant thin plate + many small siblings): nested board rigid by default; board as root explodes along its normal, top side up, bottom side down.
13. State persistence: keyed by instance name path, indexed by file path/bookmark and content hash; on hash miss re-match by name path, drop the rest. Never write STEP or sidecars. App is sandboxed.
14. Explode formula: offset = t * k * (c - C_parent), k ~ 1.5, accumulated down the tree, bbox centers. Near-concentric (|c - C| < eps * parent diagonal): move along the part's thinnest bbox axis with a size-proportional floor. One anchor part per level stays still.
15. Section: clip only, flat back-face color, no capping. Plane fixed in world coordinates (cuts what is displayed, exploded or not).
16. Rendering: B-rep edges extracted at load (part of cache format), shown by default; per-face colors; GPU ID-buffer picking; lengths normalized to mm.
17. Project: XcodeGen + justfile; OCCT built by a pinned script (tag + checksum, only STEP/XCAF/mesh toolkits, no FreeType/Tk/TBB/visualization), prebuilt lib published as a release asset; GitHub Actions macOS CI; notarization via local just recipe.
18. Name: SmolStep, repo `smolstep`.

After the spike (2026-12-17, see `spike-2026-12.md`):

19. Import runs in a per-import XPC helper that exits afterwards (`MallocLargeCache=0`), receiving input/output file descriptors from the app. Only the helper links OCCT. The app and Quick Look read cache blobs.
20. OCCT is built `-Os` without LTO.

During v1 build-out (2026-12-17):

21. UI is AppKit (NSDocument, NSSplitViewController with sidebar and inspector, NSOutlineView), per the owner. No SwiftUI.
22. OCCT is linked once, into `SmolStepCore.framework` (exports only `smol_import`), loaded by two thin XPC services: the app's importer and the Quick Look extension's own importer (an extension cannot reach the app's services). Release app 17 MB, LZMA DMG 4.6 MB.
23. The blob cache lives in the app group `C9FPMJGKC4.dev.rocry.smolstep`. The Quick Look extension can read it but not write it, so its own imports go to its own container.
24. Entitlements are declared in project.yml; the generated .entitlements and Info.plist files are not tracked.
25. Smart grouping (owner, 2026-12-17): on first open, and on ⌥⌘G, each circuit board among siblings is grouped with the parts mounted on it, locked. A board is a plate 0.2–2 mm thick and at least 4 mm wide; a part is mounted when it touches the plate, lies within its outline and is small next to it. Tested against the real flat 49-part enclosure. Assemblies that already are a board are left alone.
26. Explode animation: ⌘E animates the slider to 1, or back to 0, with an ease-in-out curve over 1.2 s, driven by the view's display link. Touching a slider stops it.
27. Explode spacing: siblings at the parent's center stay put while others move, and a single part whose box encloses smaller siblings (a case half) moves along its main off-center axis until it clears them. Fixes boards being pushed into the bottom shell.
28. Releases (owner, 2026-12-17): repository public at rocrp/smolstep. A `v*` tag runs the Release workflow on GitHub-hosted macOS; the Developer ID identity and App Store Connect key are secrets of the `release` environment, limited to `v*` tags. Signing is manual Developer ID (no archive or export step), so the same script runs locally and in CI.
29. `.step`/`.stp` files open whatever UTI another app claimed for them (Shapr3D, Bambu Studio and MacStep each declare their own): the document controller maps the extensions to our type, and Quick Look lists every known UTI.
30. Homebrew (2026-12-17): the cask lives in the existing tap `rocrp/homebrew-tap` (`Casks/smolstep.rb`), not `homebrew/cask`. Official casks need a repository at least 30 days old and, for a self-submission, 90 forks, 90 watchers or 225 stars; SmolStep has none yet. The Release workflow rewrites the cask's version and sha256 with the organization secret `HOMEBREW_TAP_TOKEN`. Revisit `homebrew/cask` once the repository qualifies; the tap cask can then be removed.

Mesh formats (2026-12-17):

31. 3MF (#2) is read by our own code in the core framework: a ZIP reader on the system zlib and a minimal XML pull parser, about 50 KB of app size. It reads the core spec, the Production extension's components in other model files, base materials and color groups, plus Bambu Studio's and PrusaSlicer's metadata for object and part names, slicer parts (PrusaSlicer volumes are triangle ranges of one mesh) and filament colors. Modifiers, negative volumes and support objects are skipped. The importer detects the format from the content, since the services only get file descriptors.
32. Meshes without B-rep (3MF, and later STL) go through one path: weld bitwise-equal positions, average normals of faces within 30° of each other, and draw edges at creases above 30°, color changes and open boundaries. Placements must be rigid (the shader rotates normals with them), so a scaled or mirrored placement is baked into its own copy of the mesh, with the winding flipped for mirrors.
33. `.3mf` files open whatever UTI another app declared (Bambu Studio's `com.bambulab.3mf`, Shapr3D's `com.shapr3d.3d-manufacturing.3mf`), as in 29. Where no app declares one, SmolStep's imported `dev.rocry.smolstep.3mf` applies. The handler rank is Alternate, so SmolStep does not become the default app.
34. STL (#4) opens in the app only. Its document type is the system's `public.standard-tesselated-geometry-format` at rank Alternate, so the default app (often a slicer) stays; the Quick Look extension does not list it, so Finder keeps the system preview. Binary is recognized by its size matching the triangle count, even when the header starts with `solid`; ASCII by `solid` followed by facets.
35. IGES (#3) goes through the STEP path: OpenCascade's IGES reader into the same XCAF document, so tree, names, colors, units and edges come for free. Linking TKDEIGES (with TKBool) grew the release app from 19.96 to 22.34 MB and the DMG from 7.29 to 7.82 MB, within budget (item 4). The reader takes only a path, so the service passes `/dev/fd/N` for the descriptor it received, which the sandbox allows. Where a part is a compound holding several solids, which is how many IGES files arrive, each solid becomes its own part; loose faces and shells stay together as one part, so surface models do not split into thousands of faces. Compressed and binary IGES are not read. UTIs as in 29: SmolStep's imported `dev.rocry.smolstep.iges` plus Shapr3D's and MacStep's, at rank Alternate.

Mac App Store and pricing (owner, 2026-12-29, grilling round 2):

36. SmolStep goes on the Mac App Store as a free app. The goal is distribution practice: people who search the store for a STEP viewer. Income is welcome and not required. The listing is one channel of the four-week distribution experiment, next to forum posts and one-to-one messages. Assumed threshold, the owner may change it: under 100 store installs in the four weeks means no Pro work.
37. Everything the app does today stays free, the explode slider included, in every channel. A later Pro tier holds export features only: explode animation to video or GIF, per-part STL/3MF export, BOM export. Pro is a one-time purchase in the $9.99–14.99 range (Unfold is $9.99; the store's other STEP viewers run from free to $34.99).
38. All code stays MIT and public, Pro features included. People who build from source were never going to pay; a private Pro repository would mean two builds, and closed source would make the LGPL relinking duty (item 39) hard to meet. Changing this later is costly: published MIT code cannot be withdrawn.
39. OpenCascade on the store: accepted risk. The Open CASCADE exception covers only material from header files, so LGPL 2.1 section 6 still applies to the statically linked app. It is met under 6(a): the complete source of the app and the OCCT build script are public, so anyone can relink against a modified OCCT (`ThirdParty/OCCT/README.md`). The remaining doubt is whether the store's usage terms count as a further restriction; there is no ruling, only a 2016 cocoa-dev thread with opinions both ways. Open Cascade publishes its own CAD Assistant on the App Store. If the app is ever removed, the DMG and Homebrew remain.
40. The DMG on GitHub and the Homebrew cask stay, free, with the same features as the free store build. Pro is sold only in the store, through Apple, so there is no license-key system and no second payment provider.
41. Subscription practice (owner left the choice to the lead, 2026-12-29): a voluntary "Supporter" auto-renewable subscription that locks no feature, at about $0.99 a month or $4.99 a year, sold only in the store build. The owner asked for a subscription that stays free forever; Apple has no zero price for subscriptions and a free trial ends after a year at most, so a subscription nobody needs is the nearest thing. It exercises subscription groups, trials, renewal, refunds, StoreKit 2 and review without waiting for Pro features. It ships as an update after the first free listing, so a rejection under guideline 3.1.2 (no ongoing value) cannot hold up the listing; the fallback is a one-time tip purchase.
