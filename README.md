# SmolStep

A small, free and open-source viewer for STEP, IGES, 3MF and STL files on macOS, built around an explode slider.

![Exploding an enclosure: the shells open up and the circuit board stays in the middle](docs/demo.gif)

- **Explode slider.** Drag it and an assembly comes apart. Each sub-assembly spreads around its own center. Case halves and shells move until they clear what is inside them, so the parts in the middle stay in view. Files with no hierarchy spread from the overall center. A populated circuit board lifts top-side parts up and bottom-side parts down. You can limit the movement to X, Y or Z.
- **Explode animation.** ⌘E or the play button explodes the model, or puts it back together, in a little over a second.
- **Groups and locks.** Select parts and press ⌘G to make a group that explodes as one block; parts from several assemblies make one group in each. ⌘L locks or unlocks any assembly or group. A circuit board nested inside a larger assembly starts out locked.
- **Smart groups.** When you open a file the first time, SmolStep finds circuit boards in flat assemblies and groups each board with the parts mounted on it, so the board stays together while the case comes apart. Run it again with ⌥⌘G.
- **Select similar parts.** ⌃⌘A selects every copy of the selected part and every part named like it (`Screw 1` … `Screw 8`), ready to hide or group.
- **Part tree.** Shows the assembly and its parts. You can hide (⌘⌫) or isolate (⇧⌘I) parts. Clicking a part in the view selects it in the tree.
- **Section plane.** A plane along X, Y or Z, with its position shown in millimetres and a flip option.
- **X-ray.** Makes everything except the selection see-through.
- **Edges.** Shows each part's edges as lines.
- **Size.** Bounding-box size in millimetres for the selection or the whole model.
- **Quick Look.** Press Space in Finder to preview a STEP, IGES or 3MF file.
- **Remembered settings.** Groups, locks, visibility and view settings are saved per file and survive re-exports of that file. SmolStep never modifies your files unless you save or export.
- **Direct CAD Editing (STEP & IGES).** Start a blank document (**⌘N**) or edit an opened STEP/IGES file in an isolated `SmolStepEditor` XPC session (lazily launched on first edit so read-only viewing stays lightweight):
  - **Primitives:** Box, Cylinder, Sphere, Cone, Torus.
  - **Transform & Patterns:** Move, Rotate/Scale around the selected part's center, Duplicate (**⌘D**), Mirror (X/Y/Z), Linear Pattern, Circular Pattern.
  - **Booleans & Direct Modeling:** Union, Subtract, Intersect, Extrude Face (Push/Pull), Fillet, Chamfer, Shell/Hollow, Split by center plane (X/Y/Z).
  - **Appearance & Exact Properties:** Rename, recolor, exact B-Rep volume/surface area/center of mass (**⇧⌘M**), Z=0 studio grid, RGB selection gizmo, Top/Front/Right/Isometric views (**⌘1–⌘4**).
  - **Undo/Redo & Export:** Full Undo/Redo (**⌘Z** / **⇧⌘Z**), Save (**⌘S**), Save As (**⇧⌘S**), and export to STEP, IGES, and binary/ASCII STL.

## Formats

| Format | Open in the app | Quick Look |
|---|---|---|
| STEP (`.step`, `.stp`) | yes | yes |
| IGES (`.igs`, `.iges`) | yes | yes |
| 3MF (`.3mf`), including Bambu Studio and PrusaSlicer projects | yes | yes |
| STL (`.stl`), binary and ASCII | yes | no: macOS previews STL itself |

IGES keeps exact geometry like STEP, in whatever unit the file declares. Files from older tools are often flat: SmolStep shows each solid of such a file as its own part so it can explode, and keeps a surface-only model together as one part.

3MF and STL files hold triangle meshes, not exact geometry. SmolStep shows one part per object, component or slicer part, with names and colors (filament colors for slicer projects), and draws edges where faces meet at more than 30°. Modifiers, negative volumes and support objects are left out. STL has no units, so SmolStep reads it in millimetres; each named solid of an ASCII STL is a part.

SmolStep opens these files whichever app claims their type. It registers as an alternate viewer, so the app that opens them by default stays the same.

## Install

macOS 15 or later, Apple Silicon only. The app is about 22 MB, or 8 MB as a compressed disk image.

- **Homebrew:** `brew install --cask rocrp/tap/smolstep`. `brew upgrade` picks up new releases; `brew uninstall --zap smolstep` also removes SmolStep's settings and caches.
- **Disk image:** the latest signed and notarized DMG is on the [Releases](https://github.com/rocrp/smolstep/releases) page.

Open the app once after installing so Finder uses it for Quick Look previews.

## Controls

| Input | Action |
|---|---|
| Drag, or two-finger scroll on a trackpad | Orbit |
| Right-drag, middle-drag, Option-drag, or Shift + two-finger scroll | Pan |
| Pinch, or mouse scroll wheel | Zoom |
| Click / ⌘-click | Select / add to the selection |
| Double-click or ⌘0 | Fit the model in the window |

## Build

Requires Xcode 27, `just`, `cmake`, `ninja` and `xcodegen` (all from Homebrew).

```sh
just occt    # build the minimal static OpenCascade 8.0.2 into .build/ (about 4 minutes)
just app     # generate the Xcode project and build the Debug app
just test    # unit and end-to-end import tests
just import FILE.step   # run the importer from the command line and print a summary (any supported format)
just iges-fixtures      # rewrite the IGES test fixtures
```

## Release

Push a tag such as `v0.2.0`. The Release workflow builds, signs with Developer ID, notarizes, staples and attaches the DMG to a GitHub release. Its signing secrets live in the `release` environment, which only `v*` tags can use. It then updates the Homebrew cask in [rocrp/homebrew-tap](https://github.com/rocrp/homebrew-tap). `just release` does the same build locally.

## How it works

- **Importer.** The importer (`Core/`) reads STEP and IGES with OpenCascade's XCAF (assembly tree, names, colors and units) and meshes each unique part once. It reads 3MF (with a small ZIP and XML reader) and STL with its own code. It writes the result as a memory-mappable blob (`Core/include/smolstep/blob.h`).
- **Separate import process.** OpenCascade's peak memory is about 10× the file size, and memory macOS has freed stays charged to the process, so the import runs in a short-lived XPC service that exits afterwards. The app maps the cached blob, so a 47 MB assembly costs it about 100 MB.
- **Cache.** Blobs are keyed by content hash and live in an app-group cache. The Quick Look extension reads that cache and has its own importer for files the app hasn't opened. It writes those blobs to its own container, because it cannot write to the shared cache.
- **User interface.** AppKit and Metal (4× MSAA). The window redraws only when something changes.

Measurements and design decisions are in [`docs/`](docs/).

## License

SmolStep is MIT licensed. It statically links [Open CASCADE Technology](https://github.com/Open-Cascade-SAS/OCCT) under the LGPL 2.1 with the OCCT exception; see [`ThirdParty/OCCT`](ThirdParty/OCCT/).
