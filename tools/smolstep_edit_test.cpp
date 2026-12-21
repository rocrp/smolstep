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

  // 8. Export Blob, STEP, STL, and round-trip re-open STEP
  std::string blobPath, stepPath, stlPath;
  int blobFd = makeTempFd(blobPath);
  require(smol_session_export_blob(s, blobFd, &SMOL_IMPORT_DEFAULTS, err, sizeof err) == SMOL_EDIT_OK, err);
  require(fileSize(blobFd) > (off_t)sizeof(SmolBlobHeader), "blob non-empty");
  close(blobFd);

  int stepFd = makeTempFd(stepPath);
  require(smol_session_export_step(s, stepFd, err, sizeof err) == SMOL_EDIT_OK, err);
  require(fileSize(stepFd) > 200, "exported STEP non-empty");
  close(stepFd);

  int stlFd = makeTempFd(stlPath);
  require(smol_session_export_stl(s, stlFd, 0, &SMOL_IMPORT_DEFAULTS, err, sizeof err) == SMOL_EDIT_OK, err);
  require(fileSize(stlFd) > 84, "exported binary STL non-empty");
  close(stlFd);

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
  unlink(stlPath.c_str());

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
