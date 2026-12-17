# Research: STEP viewer landscape and feasibility (2026-12-17)

## Existing tools (none meets free+OSS+small+explode slider+group lock on macOS)

| Tool | License | macOS arm64 | Size | Explode | Group/lock |
|---|---|---|---|---|---|
| Mayo 0.10 | BSD-2 | build from source only | ~55 MB (Linux AppImage) | global slider, radial `2t(c-C)` | no |
| MacStep 1.1.5 | GPL-3 | DMG 22 MB, app 51 MB, ~140 MB RSS | tree/isolate/section, Quick Look appex | no | no |
| F3D 4.0.1 | BSD-3 | app 333 MB, ~457 MB RSS | no | no |
| FreeCAD 26.3 | LGPL | ~606 MB DMG | authored exploded views | no explode lock |
| Obsidian STEP Viewer | MIT (+OCCT) | Obsidian plugin | top-level radial slider | no |
| Unfold | closed, $9.99 | 34 MB, Quick Look | no | no |

## STEP -> mesh

- OCCT (LGPL-2.1 + exception): only robust option for real AP203/214/242; XCAF gives tree, instances, names, colors. Homebrew 7.9.3 shared libs needed by TKDESTEP: 32.8 MB (11.8 MB tgz). occt-import-js wasm 7.6 MB raw. Estimated native static `-Os -flto -dead_strip`: 8-15 MB. OCCT 8.0.2 released 2026-11-22.
- truck (Rust): assembly support only on git main, no colors, known panics/failures on Fusion/SolidWorks exports.
- foxtrot (Rust): flattened mesh, stale since 2022.
- Template for a C shim: kovacsv/occt-import-js `importer-xcaf.cpp`.

## Rendering

Swift + Metal (<1 MB, full control, instancing). SceneKit is in maintenance mode (WWDC25). RealityKit is awkward for CAD (edges, ortho, picking). wgpu adds ~3-6 MB.
Quick Look: QLPreviewingController extension is feasible; sandboxed, per-extension memory cap. Prior art: MacStep, Preview3MF.

## Explode

- Radial from assembly center (Mayo, Obsidian): trivial; center parts don't move, nested parts overlap.
- Per-hierarchy-level (Fusion One Level / All Levels; SolidWorks rigid vs flexible sub-assembly; Creo per-sub-assembly state): explode children about their parent's center; a locked node moves as one rigid block. Many maker files are flat, so manual groups are still needed.
- Axis-constrained: project onto dominant bbox axis; good for PCB/enclosure stacks.

References: fougue/mayo `src/gui/gui_document.cpp`, FreeCAD `src/Mod/Assembly/CommandCreateView.py`, truck `truck-stepio/src/in/convert.rs`.
