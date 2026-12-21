// End-to-end test for SmolStep's direct-modeling CAD editor engine.
// Usage: smolstep-edit-test [FIXTURE.stp]
#include "smolstep/blob.h"
#include "smolstep/editor.h"

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>

static void require(bool cond, const char* msg) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", msg);
    std::exit(1);
  }
}

static bool near(double a, double b, double eps = 1e-1) { return std::abs(a - b) <= eps; }

static int makeTempFd(std::string& outPath) {
  char tmpl[] = "/tmp/smolstep_edit_test_XXXXXX";
  int fd = mkstemp(tmpl);
  require(fd >= 0, "mkstemp failed");
  outPath = tmpl;
  return fd;
}

static off_t fileSize(int fd) {
  struct stat st {};
  require(fstat(fd, &st) == 0, "fstat failed");
  return st.st_size;
}

int main(int argc, char** argv) {
  char err[1024] = {};
  SmolSession* s = smol_session_create();
  require(s != nullptr, "create session");
  require(smol_session_new(s) == SMOL_EDIT_OK, "new session");
  require(smol_session_node_count(s) == 0, "empty node count");
  require(!smol_session_can_undo(s), "no undo initially");
  require(!smol_session_is_dirty(s), "not dirty initially");

  // 1. Primitives: Box (20x10x10 = 2000 mm^3)
  uint32_t boxId = 0;
  double boxParams[4] = {20, 10, 10, 1};
  double origin0[3] = {0, 0, 0};
  require(smol_session_add_primitive(s, SMOL_PRIM_BOX, "Block", boxParams, origin0, &boxId, err, sizeof err) ==
              SMOL_EDIT_OK,
          err);
  require(smol_session_is_dirty(s), "dirty after add primitive");
  require(smol_session_can_undo(s), "can undo after add primitive");

  SmolMeasurement m{};
  require(smol_session_measure_node(s, boxId, &m, err, sizeof err) == SMOL_EDIT_OK, err);
  require(near(m.volumeMm3, 2000.0, 1.0), "box volume == 2000");
  require(near(m.surfaceAreaMm2, 1000.0, 1.0), "box area == 1000");
  require(m.faceCount == 6 && m.edgeCount == 12 && m.solidCount == 1, "box topology 6/12/1");

  // 2. Cylinder + Boolean Subtract (hole through block)
  uint32_t cylId = 0;
  double cylParams[4] = {2.5, 20, 0, 0};
  double cylOrigin[3] = {0, 0, -10};
  require(smol_session_add_primitive(s, SMOL_PRIM_CYLINDER, "HoleTool", cylParams, cylOrigin, &cylId, err,
                                     sizeof err) == SMOL_EDIT_OK,
          err);
  uint32_t outId = 0;
  require(smol_session_boolean(s, SMOL_BOOL_SUBTRACT, boxId, cylId, 0, &outId, err, sizeof err) == SMOL_EDIT_OK, err);
  require(smol_session_node_count(s) == 1, "tool removed after subtract");
  require(smol_session_measure_node(s, outId, &m, err, sizeof err) == SMOL_EDIT_OK, err);
  double expectedHoleVol = 2000.0 - M_PI * 2.5 * 2.5 * 10.0;
  require(near(m.volumeMm3, expectedHoleVol, 2.0), "subtracted box volume");

  // 3. Undo / Redo
  require(smol_session_undo(s, err, sizeof err) == SMOL_EDIT_OK, "undo boolean");
  require(smol_session_node_count(s) == 2, "2 nodes after undo boolean");
  require(smol_session_can_redo(s), "can redo after undo");
  require(smol_session_redo(s, err, sizeof err) == SMOL_EDIT_OK, "redo boolean");
  require(smol_session_node_count(s) == 1, "1 node after redo boolean");

  // 4. Translate & Rotate (zero re-mesh O(1) location update)
  require(smol_session_translate(s, outId, 5, 0, 0, err, sizeof err) == SMOL_EDIT_OK, err);
  require(smol_session_measure_node(s, outId, &m, err, sizeof err) == SMOL_EDIT_OK, err);
  require(near(m.centerOfMass[0], 5.0, 0.1), "translated COM x == 5");

  double zAxis[3] = {0, 0, 1};
  require(smol_session_rotate(s, outId, origin0, zAxis, 90.0, err, sizeof err) == SMOL_EDIT_OK, err);
  require(smol_session_measure_node(s, outId, &m, err, sizeof err) == SMOL_EDIT_OK, err);
  require(near(m.centerOfMass[1], 5.0, 0.1), "rotated COM y == 5");

  // 5. Color & Rename
  require(smol_session_rename_node(s, outId, "Bracket", err, sizeof err) == SMOL_EDIT_OK, err);
  require(smol_session_set_color(s, outId, 0.2, 0.5, 0.9, 1.0, err, sizeof err) == SMOL_EDIT_OK, err);

  // 6. Fillet & Chamfer on fresh box
  uint32_t fbox = 0;
  double fparams[4] = {10, 10, 10, 1};
  require(smol_session_add_primitive(s, SMOL_PRIM_BOX, "FilletBox", fparams, origin0, &fbox, err, sizeof err) ==
              SMOL_EDIT_OK,
          err);
  require(smol_session_fillet(s, fbox, 1.0, err, sizeof err) == SMOL_EDIT_OK, err);
  require(smol_session_measure_node(s, fbox, &m, err, sizeof err) == SMOL_EDIT_OK, err);
  require(m.volumeMm3 < 1000.0 && m.volumeMm3 > 900.0, "fillet reduced box volume");

  uint32_t cbox = 0;
  require(smol_session_add_primitive(s, SMOL_PRIM_BOX, "ChamferBox", fparams, origin0, &cbox, err, sizeof err) ==
              SMOL_EDIT_OK,
          err);
  require(smol_session_chamfer(s, cbox, 1.0, err, sizeof err) == SMOL_EDIT_OK, err);
  require(smol_session_measure_node(s, cbox, &m, err, sizeof err) == SMOL_EDIT_OK, err);
  require(m.volumeMm3 < 1000.0 && m.volumeMm3 > 900.0, "chamfer reduced box volume");

  // 7. Split by plane
  uint32_t splitBox = 0;
  double spParams[4] = {10, 10, 10, 1};
  require(smol_session_add_primitive(s, SMOL_PRIM_BOX, "SplitBox", spParams, origin0, &splitBox, err, sizeof err) ==
              SMOL_EDIT_OK,
          err);
  double nZ[3] = {0, 0, 1};
  uint32_t aId = 0, bId = 0;
  require(smol_session_split_by_plane(s, splitBox, origin0, nZ, &aId, &bId, err, sizeof err) == SMOL_EDIT_OK, err);
  SmolMeasurement ma{}, mb{};
  require(smol_session_measure_node(s, aId, &ma, err, sizeof err) == SMOL_EDIT_OK, err);
  require(smol_session_measure_node(s, bId, &mb, err, sizeof err) == SMOL_EDIT_OK, err);
  require(near(ma.volumeMm3, 500.0, 2.0) && near(mb.volumeMm3, 500.0, 2.0), "split halves volume == 500");

  // 7b. Scale (uniform 2x -> volume x8)
  uint32_t scBox = 0;
  double scParams[4] = {10, 10, 10, 1};
  require(smol_session_add_primitive(s, SMOL_PRIM_BOX, "ScaleBox", scParams, origin0, &scBox, err, sizeof err) ==
              SMOL_EDIT_OK,
          err);
  require(smol_session_scale(s, scBox, origin0, 2.0, 2.0, 2.0, err, sizeof err) == SMOL_EDIT_OK, err);
  require(smol_session_measure_node(s, scBox, &m, err, sizeof err) == SMOL_EDIT_OK, err);
  require(near(m.volumeMm3, 8000.0, 2.0), "2x uniform scaled box volume == 8000");

  // 7c. Mirror copy across X plane
  double mOrigin[3] = {10, 0, 0}, mNormal[3] = {1, 0, 0};
  uint32_t mirrorId = 0;
  require(smol_session_mirror(s, scBox, mOrigin, mNormal, 1, &mirrorId, err, sizeof err) == SMOL_EDIT_OK, err);
  require(smol_session_measure_node(s, mirrorId, &m, err, sizeof err) == SMOL_EDIT_OK, err);
  require(near(m.centerOfMass[0], 20.0, 0.5), "mirrored COM x == 20");

  // 7d. Linear & Circular patterns
  uint32_t beforePat = smol_session_node_count(s);
  require(smol_session_linear_pattern(s, scBox, 3, 25, 0, 0, err, sizeof err) == SMOL_EDIT_OK, err);
  require(smol_session_node_count(s) == beforePat + 2, "linear pattern added 2 copies");
  beforePat = smol_session_node_count(s);
  require(smol_session_circular_pattern(s, scBox, 4, origin0, nZ, 360.0, err, sizeof err) == SMOL_EDIT_OK, err);
  require(smol_session_node_count(s) == beforePat + 3, "circular pattern added 3 copies");

  // 7e. Face extrude (new body)
  uint32_t extBox = 0, extOut = 0;
  require(smol_session_add_primitive(s, SMOL_PRIM_BOX, "ExtBox", scParams, origin0, &extBox, err, sizeof err) ==
              SMOL_EDIT_OK,
          err);
  require(smol_session_extrude_face(s, extBox, 0, 5.0, SMOL_EXTRUDE_NEW_BODY, &extOut, err, sizeof err) ==
              SMOL_EDIT_OK,
          err);
  require(smol_session_measure_node(s, extOut, &m, err, sizeof err) == SMOL_EDIT_OK, err);
  require(near(m.volumeMm3, 500.0, 2.0), "extruded face volume == 500");

  // 7f. Module 4: Sketch Extrude (Rounded Rect, Polygon, Slot), Revolve, Loft, Sweep
  double rrectP[4] = {30, 20, 4, 0}, zNorm[3] = {0, 0, 1};
  uint32_t rrId = 0, polyId = 0, slotId = 0, revId = 0, loftId = 0, sweepId = 0;
  require(smol_session_extrude_sketch(s, SMOL_SKETCH_ROUNDED_RECT, "RRect", rrectP, origin0, zNorm, 10.0, &rrId, err,
                                      sizeof err) == SMOL_EDIT_OK,
          err);
  require(smol_session_measure_node(s, rrId, &m, err, sizeof err) == SMOL_EDIT_OK, err);
  require(m.volumeMm3 > 5000.0 && m.volumeMm3 < 6000.0, "rounded rect extrude volume");

  double polyP[4] = {6, 12, 0, 0};
  require(smol_session_extrude_sketch(s, SMOL_SKETCH_POLYGON, "Hex", polyP, origin0, zNorm, 10.0, &polyId, err,
                                      sizeof err) == SMOL_EDIT_OK,
          err);
  require(smol_session_measure_node(s, polyId, &m, err, sizeof err) == SMOL_EDIT_OK, err);
  require(m.volumeMm3 > 3000.0, "hex extrude volume");

  double slotP[4] = {20, 10, 0, 0};
  require(smol_session_extrude_sketch(s, SMOL_SKETCH_SLOT, "Slot", slotP, origin0, zNorm, 8.0, &slotId, err,
                                      sizeof err) == SMOL_EDIT_OK,
          err);
  require(smol_session_measure_node(s, slotId, &m, err, sizeof err) == SMOL_EDIT_OK, err);
  require(m.volumeMm3 > 1500.0, "slot extrude volume");

  double revP[4] = {5, 0, 0, 0};
  require(smol_session_revolve_sketch(s, SMOL_SKETCH_CIRCLE, "RevRing", revP, 18.0, 0.0, 270.0, &revId, err,
                                      sizeof err) == SMOL_EDIT_OK,
          err);
  require(smol_session_measure_node(s, revId, &m, err, sizeof err) == SMOL_EDIT_OK, err);
  require(m.volumeMm3 > 5000.0, "revolve 270 deg volume");

  require(smol_session_loft_circle_to_rect(s, "LoftTrans", 12.0, 26.0, 16.0, 24.0, &loftId, err, sizeof err) ==
              SMOL_EDIT_OK,
          err);
  require(smol_session_measure_node(s, loftId, &m, err, sizeof err) == SMOL_EDIT_OK, err);
  require(m.volumeMm3 > 5000.0, "loft circle->rect volume");

  double pathPts[12] = {0, 0, 0, 0, 0, 20, 20, 10, 30, 40, 0, 25};
  require(smol_session_sweep_pipe(s, "Pipe", 3.5, pathPts, 4, &sweepId, err, sizeof err) == SMOL_EDIT_OK, err);
  require(smol_session_measure_node(s, sweepId, &m, err, sizeof err) == SMOL_EDIT_OK, err);
  require(m.volumeMm3 > 1000.0, "sweep pipe volume");

  // 7b. Module 5: 1-click Hole / Counterbore
  uint32_t holeBlockId = 0;
  double hbParams[4] = {40, 40, 20, 0};
  double hbOrigin[3] = {0, 0, 0};
  require(smol_session_add_primitive(s, SMOL_PRIM_BOX, "HoleBlock", hbParams, hbOrigin, &holeBlockId, err,
                                     sizeof err) == SMOL_EDIT_OK,
          err);
  require(smol_session_measure_node(s, holeBlockId, &m, err, sizeof err) == SMOL_EDIT_OK, err);
  double volBeforeHole = m.volumeMm3;
  double holeCenter[3] = {20, 20, 20};
  double holeDir[3] = {0, 0, -1};
  require(smol_session_add_hole(s, holeBlockId, holeCenter, holeDir, 10.0, 20.0, 16.0, 5.0, err, sizeof err) ==
              SMOL_EDIT_OK,
          err);
  require(smol_session_measure_node(s, holeBlockId, &m, err, sizeof err) == SMOL_EDIT_OK, err);
  double expectedRemoved = (M_PI * 5.0 * 5.0 * 15.0) + (M_PI * 8.0 * 8.0 * 5.0);
  double actualRemoved = volBeforeHole - m.volumeMm3;
  require(std::fabs(actualRemoved - expectedRemoved) < 5.0, "counterbore hole exact volume removed");

  // 8. Export Blob, STEP, IGES, STL (binary & ASCII), and round-trip re-open STEP
  std::string blobPath, stepPath, igesPath, stlPath, stlAsciiPath;
  int blobFd = makeTempFd(blobPath);
  require(smol_session_export_blob(s, blobFd, &SMOL_IMPORT_DEFAULTS, err, sizeof err) == SMOL_EDIT_OK, err);
  require(fileSize(blobFd) > (off_t)sizeof(SmolBlobHeader), "blob non-empty");
  close(blobFd);

  int stepFd = makeTempFd(stepPath);
  require(smol_session_export_step(s, stepFd, err, sizeof err) == SMOL_EDIT_OK, err);
  require(fileSize(stepFd) > 200, "exported STEP non-empty");
  close(stepFd);

  int igesFd = makeTempFd(igesPath);
  require(smol_session_export_iges(s, igesFd, err, sizeof err) == SMOL_EDIT_OK, err);
  require(fileSize(igesFd) > 200, "exported IGES non-empty");
  close(igesFd);

  int stlFd = makeTempFd(stlPath);
  require(smol_session_export_stl(s, stlFd, 0, &SMOL_IMPORT_DEFAULTS, err, sizeof err) == SMOL_EDIT_OK, err);
  require(fileSize(stlFd) > 84, "exported binary STL non-empty");
  close(stlFd);

  int stlAsciiFd = makeTempFd(stlAsciiPath);
  require(smol_session_export_stl(s, stlAsciiFd, 1, &SMOL_IMPORT_DEFAULTS, err, sizeof err) == SMOL_EDIT_OK, err);
  require(fileSize(stlAsciiFd) > 100, "exported ASCII STL non-empty");
  close(stlAsciiFd);

  // Round-trip re-open exported STEP
  int reopenFd = open(stepPath.c_str(), O_RDONLY);
  require(reopenFd >= 0, "open exported STEP");
  SmolSession* s2 = smol_session_create();
  require(smol_session_open(s2, reopenFd, &SMOL_IMPORT_DEFAULTS, err, sizeof err) == SMOL_EDIT_OK, err);
  require(smol_session_node_count(s2) >= 1, "re-opened STEP has nodes");
  close(reopenFd);
  smol_session_destroy(s2);

  unlink(blobPath.c_str());
  unlink(stepPath.c_str());
  unlink(igesPath.c_str());
  unlink(stlPath.c_str());
  unlink(stlAsciiPath.c_str());

  // 9. Optional real fixture open + modify + export test
  if (argc > 1) {
    int fixFd = open(argv[1], O_RDONLY);
    require(fixFd >= 0, "open fixture");
    require(smol_session_open(s, fixFd, &SMOL_IMPORT_DEFAULTS, err, sizeof err) == SMOL_EDIT_OK, err);
    close(fixFd);
    uint32_t before = smol_session_node_count(s);
    require(before > 0, "fixture has nodes");
    uint32_t added = 0;
    require(smol_session_add_primitive(s, SMOL_PRIM_SPHERE, "AddedSphere", fparams, origin0, &added, err,
                                       sizeof err) == SMOL_EDIT_OK,
            err);
    require(smol_session_node_count(s) == before + 1, "node added to fixture");
    std::string outFix;
    int outFixFd = makeTempFd(outFix);
    require(smol_session_export_step(s, outFixFd, err, sizeof err) == SMOL_EDIT_OK, err);
    require(fileSize(outFixFd) > 200, "edited fixture STEP exported");
    close(outFixFd);
    unlink(outFix.c_str());
    std::printf("Fixture %s: %u -> %u nodes OK\n", argv[1], before, smol_session_node_count(s));
  }

  smol_session_destroy(s);
  std::printf("All SmolStep editor tests PASSED.\n");
  return 0;
}
