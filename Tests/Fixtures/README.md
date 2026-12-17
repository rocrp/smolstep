`as1_pe_203.stp`: OCC/NIST AS1 sample assembly (inch units, nested sub-assemblies, repeated nut-bolt instances), copied from Online3DViewer (MIT) `website/assets/models/as1_pe_203.stp`.

`plain.3mf`, `bambu.3mf`, `prusa.3mf`, `cube.stl`, `two_solids.stl`: written by `make_mesh_fixtures.py` (run it with `python3` to change them). Plain core 3MF in centimetres with components, colors and a scaled item; Bambu Studio and PrusaSlicer project layouts with names, parts, modifiers and filament colors; a binary STL whose header starts with `solid`, and an ASCII STL with two named solids and a quad facet.

`inch_assembly.igs`, `surfaces.igs`: written by `tools/make_iges_fixtures.cpp` (`just iges-fixtures`). An inch IGES file with a named, colored assembly that OpenCascade writes as one group of solids plus a separate part, and a surface-only file in millimetres.
