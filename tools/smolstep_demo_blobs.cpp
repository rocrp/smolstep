// Generates demo .smolblob scenes for every SmolStep CAD editing feature and prints a
// performance benchmark table on OpenCascade 8.0.2.
// Usage: smolstep-demo-blobs OUT_DIR [FIXTURE.stp]
#include "smolstep/editor.h"

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <string>

using Clock = std::chrono::steady_clock;

static double msSince(Clock::time_point start) {
  return std::chrono::duration<double, std::milli>(Clock::now() - start).count();
}

static void saveBlob(SmolSession* s, const std::string& path) {
  int fd = open(path.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0644);
  if (fd < 0) {
    std::fprintf(stderr, "cannot open %s\n", path.c_str());
    std::exit(1);
  }
  char err[1024] = {};
  if (smol_session_export_blob(s, fd, &SMOL_IMPORT_DEFAULTS, err, sizeof err) != SMOL_EDIT_OK) {
    std::fprintf(stderr, "export_blob failed for %s: %s\n", path.c_str(), err);
    close(fd);
    std::exit(1);
  }
  close(fd);
}

static void check(SmolEditStatus st, const char* err, const char* label) {
  if (st != SMOL_EDIT_OK) {
    std::fprintf(stderr, "FAIL %s: %s\n", label, err);
    std::exit(1);
  }
}

int main(int argc, char** argv) {
  if (argc < 2) {
    std::fprintf(stderr, "usage: %s OUT_DIR [FIXTURE.stp]\n", argv[0]);
    return 1;
  }
  std::string dir = argv[1];
  mkdir(dir.c_str(), 0755);

  char err[1024] = {};
  double zero[3] = {0, 0, 0};
  double zAxis[3] = {0, 0, 1};
  double xAxis[3] = {1, 0, 0};

  std::printf("\n=== SmolStep CAD Editor Performance Benchmark ===\n");
  std::printf("| Operation | Time (ms) |\n|---|---:|\n");

  // 1. Empty canvas
  SmolSession* s = smol_session_create();
  check(smol_session_new(s), err, "new");
  saveBlob(s, dir + "/01_empty.smolblob");

  // 2. Primitives showcase (Box, Cylinder, Sphere, Cone, Torus)
  {
    auto t0 = Clock::now();
    uint32_t id = 0;
    double bp[4] = {24, 24, 20, 1}, bo[3] = {-50, 0, 10};
    check(smol_session_add_primitive(s, SMOL_PRIM_BOX, "Box", bp, bo, &id, err, sizeof err), err, "box");
    check(smol_session_set_color(s, id, 0.24, 0.52, 0.88, 1.0, err, sizeof err), err, "color");

    double cp[4] = {10, 26, 0, 0}, co[3] = {-18, 0, 0};
    check(smol_session_add_primitive(s, SMOL_PRIM_CYLINDER, "Cylinder", cp, co, &id, err, sizeof err), err, "cyl");
    check(smol_session_set_color(s, id, 0.92, 0.45, 0.22, 1.0, err, sizeof err), err, "color");

    double sp[4] = {12, 0, 0, 0}, so[3] = {12, 0, 12};
    check(smol_session_add_primitive(s, SMOL_PRIM_SPHERE, "Sphere", sp, so, &id, err, sizeof err), err, "sphere");
    check(smol_session_set_color(s, id, 0.22, 0.74, 0.48, 1.0, err, sizeof err), err, "color");

    double kp[4] = {11, 2, 26, 0}, ko[3] = {42, 0, 0};
    check(smol_session_add_primitive(s, SMOL_PRIM_CONE, "Cone", kp, ko, &id, err, sizeof err), err, "cone");
    check(smol_session_set_color(s, id, 0.62, 0.36, 0.86, 1.0, err, sizeof err), err, "color");

    double tp[4] = {12, 4, 0, 0}, to[3] = {0, 32, 4};
    check(smol_session_add_primitive(s, SMOL_PRIM_TORUS, "Torus", tp, to, &id, err, sizeof err), err, "torus");
    check(smol_session_set_color(s, id, 0.94, 0.74, 0.20, 1.0, err, sizeof err), err, "color");
    std::printf("| Create 5 primitives + colors | %.2f |\n", msSince(t0));

    t0 = Clock::now();
    saveBlob(s, dir + "/02_primitives.smolblob");
    std::printf("| Initial mesh + blob export (5 primitives) | %.2f |\n", msSince(t0));
  }

  // 3. Boolean Subtract (machined bracket with center bore + corner cut)
  {
    check(smol_session_new(s), err, "new");
    uint32_t base = 0, bore = 0, side = 0, out = 0;
    double bp[4] = {60, 40, 22, 1}, bo[3] = {0, 0, 11};
    check(smol_session_add_primitive(s, SMOL_PRIM_BOX, "Housing", bp, bo, &base, err, sizeof err), err, "base");
    check(smol_session_set_color(s, base, 0.32, 0.56, 0.84, 1.0, err, sizeof err), err, "color");

    double cp[4] = {11, 40, 0, 0}, co[3] = {0, 0, -5};
    check(smol_session_add_primitive(s, SMOL_PRIM_CYLINDER, "Bore", cp, co, &bore, err, sizeof err), err, "bore");

    auto t0 = Clock::now();
    check(smol_session_boolean(s, SMOL_BOOL_SUBTRACT, base, bore, 0, &out, err, sizeof err), err, "subtract");
    std::printf("| Boolean subtract (cylinder bore) | %.2f |\n", msSince(t0));

    double cp2[4] = {5, 40, 0, 0}, c2o[3] = {-20, 0, -5};
    check(smol_session_add_primitive(s, SMOL_PRIM_CYLINDER, "Bolt1", cp2, c2o, &side, err, sizeof err), err, "bolt1");
    check(smol_session_boolean(s, SMOL_BOOL_SUBTRACT, out, side, 0, &out, err, sizeof err), err, "sub1");
    double c3o[3] = {20, 0, -5};
    check(smol_session_add_primitive(s, SMOL_PRIM_CYLINDER, "Bolt2", cp2, c3o, &side, err, sizeof err), err, "bolt2");
    check(smol_session_boolean(s, SMOL_BOOL_SUBTRACT, out, side, 0, &out, err, sizeof err), err, "sub2");
    check(smol_session_set_color(s, out, 0.28, 0.56, 0.86, 1.0, err, sizeof err), err, "color");
    saveBlob(s, dir + "/03_boolean.smolblob");

    // 4. Fillet & Chamfer side by side
    t0 = Clock::now();
    check(smol_session_fillet(s, out, 1.8, err, sizeof err), err, "fillet");
    std::printf("| Fillet all edges (housing) | %.2f |\n", msSince(t0));
    saveBlob(s, dir + "/04_fillet.smolblob");

    // O(1) translate + cached blob export benchmark
    t0 = Clock::now();
    check(smol_session_translate(s, out, 5, 0, 0, err, sizeof err), err, "translate");
    saveBlob(s, dir + "/_tmp_t.smolblob");
    std::printf("| O(1) translate + cached blob export | %.2f |\n", msSince(t0));

    // Undo / Redo benchmark
    t0 = Clock::now();
    check(smol_session_undo(s, err, sizeof err), err, "undo");
    check(smol_session_redo(s, err, sizeof err), err, "redo");
    std::printf("| Undo + Redo round-trip | %.2f |\n", msSince(t0));
  }

  // 5. Fillet vs Chamfer comparison
  {
    check(smol_session_new(s), err, "new");
    uint32_t fb = 0, cb = 0;
    double bp[4] = {28, 28, 28, 1}, fo[3] = {-22, 0, 14}, co[3] = {22, 0, 14};
    check(smol_session_add_primitive(s, SMOL_PRIM_BOX, "Filleted", bp, fo, &fb, err, sizeof err), err, "fb");
    check(smol_session_set_color(s, fb, 0.24, 0.70, 0.56, 1.0, err, sizeof err), err, "c");
    check(smol_session_fillet(s, fb, 4.0, err, sizeof err), err, "fillet");

    check(smol_session_add_primitive(s, SMOL_PRIM_BOX, "Chamfered", bp, co, &cb, err, sizeof err), err, "cb");
    check(smol_session_set_color(s, cb, 0.90, 0.48, 0.24, 1.0, err, sizeof err), err, "c");
    auto t0 = Clock::now();
    check(smol_session_chamfer(s, cb, 3.5, err, sizeof err), err, "chamfer");
    std::printf("| Chamfer all edges (box) | %.2f |\n", msSince(t0));
    saveBlob(s, dir + "/04_fillet_chamfer.smolblob");
  }

  // 6. Split by center plane & separate halves
  {
    check(smol_session_new(s), err, "new");
    uint32_t sp = 0, a = 0, b = 0;
    double bp[4] = {38, 26, 26, 1}, bo[3] = {0, 0, 13};
    check(smol_session_add_primitive(s, SMOL_PRIM_BOX, "Body", bp, bo, &sp, err, sizeof err), err, "body");
    check(smol_session_fillet(s, sp, 3.0, err, sizeof err), err, "fillet");
    auto t0 = Clock::now();
    check(smol_session_split_by_plane(s, sp, bo, zAxis, &a, &b, err, sizeof err), err, "split");
    std::printf("| Split filleted solid by Z plane | %.2f |\n", msSince(t0));
    check(smol_session_set_color(s, a, 0.25, 0.55, 0.88, 1.0, err, sizeof err), err, "ca");
    check(smol_session_set_color(s, b, 0.94, 0.52, 0.22, 1.0, err, sizeof err), err, "cb");
    check(smol_session_translate(s, a, 0, 0, 6, err, sizeof err), err, "lift");
    saveBlob(s, dir + "/05_split.smolblob");
  }

  // 7. Patterns & Mirror (plus 50-part cached export benchmark!)
  {
    check(smol_session_new(s), err, "new");
    uint32_t seed = 0, mir = 0;
    double bp[4] = {8, 8, 18, 1}, bo[3] = {28, 0, 9};
    check(smol_session_add_primitive(s, SMOL_PRIM_BOX, "Pillar", bp, bo, &seed, err, sizeof err), err, "seed");
    check(smol_session_fillet(s, seed, 1.2, err, sizeof err), err, "fillet");
    check(smol_session_set_color(s, seed, 0.24, 0.54, 0.90, 1.0, err, sizeof err), err, "c");
    check(smol_session_circular_pattern(s, seed, 8, zero, zAxis, 360.0, err, sizeof err), err, "cpat");

    uint32_t bar = 0;
    double barP[4] = {10, 10, 10, 1}, barO[3] = {-32, -52, 5};
    check(smol_session_add_primitive(s, SMOL_PRIM_BOX, "Block", barP, barO, &bar, err, sizeof err), err, "bar");
    check(smol_session_set_color(s, bar, 0.90, 0.44, 0.22, 1.0, err, sizeof err), err, "c");
    check(smol_session_linear_pattern(s, bar, 5, 16, 0, 0, err, sizeof err), err, "lpat");
    check(smol_session_mirror(s, bar, zero, xAxis, 1, &mir, err, sizeof err), err, "mir");
    saveBlob(s, dir + "/06_patterns.smolblob");

    // 50-copy linear pattern + cached blob export benchmark
    auto t0 = Clock::now();
    check(smol_session_linear_pattern(s, seed, 50, 12, 0, 0, err, sizeof err), err, "lpat50");
    saveBlob(s, dir + "/_tmp_50.smolblob");
    std::printf("| 50-copy pattern + cached export (shared mesh) | %.2f |\n", msSince(t0));
  }

  // 8. Face Extrude (Push/Pull) — aligned cleanly to Z=0 ground plane
  {
    check(smol_session_new(s), err, "new");
    uint32_t eb = 0, out = 0;
    double bp[4] = {30, 30, 10, 1}, bo[3] = {0, 0, 5};
    check(smol_session_add_primitive(s, SMOL_PRIM_BOX, "Plate", bp, bo, &eb, err, sizeof err), err, "plate");
    check(smol_session_set_color(s, eb, 0.30, 0.62, 0.85, 1.0, err, sizeof err), err, "c");
    auto t0 = Clock::now();
    check(smol_session_extrude_face(s, eb, 4, 18.0, SMOL_EXTRUDE_UNION, &out, err, sizeof err), err, "extrude");
    std::printf("| Face extrude (push/pull union) | %.2f |\n", msSince(t0));
    check(smol_session_align_to_ground(s, out, err, sizeof err), err, "align");
    saveBlob(s, dir + "/07_extrude.smolblob");
  }

  // 8b. Module 4: Sketch Extrude (Rounded Rect, Polygon, Slot)
  {
    check(smol_session_new(s), err, "new");
    uint32_t id = 0;
    double rrP[4] = {30, 20, 5, 0}, o1[3] = {-36, 0, 0};
    auto t0 = Clock::now();
    check(smol_session_extrude_sketch(s, SMOL_SKETCH_ROUNDED_RECT, "RoundedRect", rrP, o1, zAxis, 14.0, &id, err,
                                      sizeof err),
          err, "rrect");
    check(smol_session_set_color(s, id, 0.24, 0.56, 0.90, 1.0, err, sizeof err), err, "c");

    double hexP[4] = {6, 14, 0, 0}, o2[3] = {4, 0, 0};
    check(smol_session_extrude_sketch(s, SMOL_SKETCH_POLYGON, "Hexagon", hexP, o2, zAxis, 18.0, &id, err, sizeof err),
          err, "hex");
    check(smol_session_set_color(s, id, 0.22, 0.72, 0.50, 1.0, err, sizeof err), err, "c");

    double slP[4] = {24, 12, 0, 0}, o3[3] = {42, 0, 0};
    check(smol_session_extrude_sketch(s, SMOL_SKETCH_SLOT, "Slot", slP, o3, zAxis, 10.0, &id, err, sizeof err), err,
          "slot");
    check(smol_session_set_color(s, id, 0.92, 0.48, 0.22, 1.0, err, sizeof err), err, "c");
    std::printf("| Sketch extrude (rrect + hex + slot) | %.2f |\n", msSince(t0));
    saveBlob(s, dir + "/09_sketch_extrude.smolblob");
  }

  // 8c. Module 4: Revolve 270 deg cutaway ring
  {
    check(smol_session_new(s), err, "new");
    uint32_t id = 0;
    double cP[4] = {6.5, 0, 0, 0};
    auto t0 = Clock::now();
    check(smol_session_revolve_sketch(s, SMOL_SKETCH_CIRCLE, "Revolve270", cP, 18.0, 6.5, 270.0, &id, err, sizeof err),
          err, "revolve");
    std::printf("| Revolve profile (270 deg cutaway) | %.2f |\n", msSince(t0));
    check(smol_session_set_color(s, id, 0.62, 0.36, 0.86, 1.0, err, sizeof err), err, "c");
    saveBlob(s, dir + "/10_revolve.smolblob");
  }

  // 8d. Module 4: Loft Circle -> Rectangle transition
  {
    check(smol_session_new(s), err, "new");
    uint32_t id = 0;
    auto t0 = Clock::now();
    check(smol_session_loft_circle_to_rect(s, "Loft", 14.0, 32.0, 18.0, 28.0, &id, err, sizeof err), err, "loft");
    std::printf("| Loft (circle -> rectangle) | %.2f |\n", msSince(t0));
    check(smol_session_set_color(s, id, 0.20, 0.68, 0.72, 1.0, err, sizeof err), err, "c");
    saveBlob(s, dir + "/11_loft.smolblob");
  }

  // 8e. Module 4: Sweep Pipe along 3D BSpline
  {
    check(smol_session_new(s), err, "new");
    uint32_t id = 0;
    double pts[12] = {-20, -10, 4, -8, 6, 24, 14, -8, 32, 32, 8, 16};
    auto t0 = Clock::now();
    check(smol_session_sweep_pipe(s, "SweptPipe", 4.5, pts, 4, &id, err, sizeof err), err, "sweep");
    std::printf("| Sweep curved pipe (3D BSpline) | %.2f |\n", msSince(t0));
    check(smol_session_set_color(s, id, 0.92, 0.64, 0.18, 1.0, err, sizeof err), err, "c");
    check(smol_session_align_to_ground(s, id, err, sizeof err), err, "align");
    saveBlob(s, dir + "/12_sweep_pipe.smolblob");
  }

  // 9. Real STEP fixture open + edit + export benchmark
  if (argc > 2) {
    int fd = open(argv[2], O_RDONLY);
    if (fd >= 0) {
      auto t0 = Clock::now();
      check(smol_session_open(s, fd, &SMOL_IMPORT_DEFAULTS, err, sizeof err), err, "open fixture");
      close(fd);
      std::printf("| Open STEP fixture (%u nodes) | %.2f |\n", smol_session_node_count(s), msSince(t0));

      saveBlob(s, dir + "/08_fixture.smolblob");

      t0 = Clock::now();
      int stepFd = open((dir + "/_tmp_out.step").c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0644);
      check(smol_session_export_step(s, stepFd, err, sizeof err), err, "export step");
      close(stepFd);
      std::printf("| Export STEP fixture | %.2f |\n", msSince(t0));
      unlink((dir + "/_tmp_out.step").c_str());
    }
  }

  unlink((dir + "/_tmp_t.smolblob").c_str());
  unlink((dir + "/_tmp_50.smolblob").c_str());
  smol_session_destroy(s);
  std::printf("Demo blobs generated in %s\n", dir.c_str());
  return 0;
}
