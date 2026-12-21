// SmolStep CAD editor XPC service.
//
// Each connection holds a live SmolSession (exact B-Rep document with undo/redo and cached meshes).
// Commands run serially on one dispatch queue because OpenCascade uses global state.
// When the last connection closes, the service exits so memory returns to the system.
#include "smolstep/editor.h"

#include <dispatch/dispatch.h>
#include <unistd.h>
#include <xpc/xpc.h>

#include <atomic>
#include <cstdlib>
#include <cstring>
#include <string>

static std::atomic<int> activeSessions{0};
static dispatch_queue_t editQueue;

struct PeerContext {
  SmolSession* session = nullptr;
};

static double getD(xpc_object_t req, const char* key, double def = 0.0) {
  xpc_object_t v = xpc_dictionary_get_value(req, key);
  return (v && xpc_get_type(v) == XPC_TYPE_DOUBLE) ? xpc_double_get_value(v) : def;
}

static int64_t getI(xpc_object_t req, const char* key, int64_t def = 0) {
  xpc_object_t v = xpc_dictionary_get_value(req, key);
  return (v && xpc_get_type(v) == XPC_TYPE_INT64) ? xpc_int64_get_value(v) : def;
}

static const char* getS(xpc_object_t req, const char* key) {
  const char* s = xpc_dictionary_get_string(req, key);
  return s ? s : "";
}

static void handleCommand(SmolSession* session, xpc_object_t req, xpc_object_t reply) {
  std::string cmd = getS(req, "cmd");
  char error[1024] = {};
  SmolEditStatus status = SMOL_EDIT_OK;
  bool shouldExportBlob = false;
  uint32_t outNodeId = UINT32_MAX;

  if (cmd == "new") {
    status = smol_session_new(session);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "open") {
    int inFd = xpc_dictionary_dup_fd(req, "in");
    if (inFd < 0) {
      status = SMOL_EDIT_IO_FAILED;
      std::snprintf(error, sizeof error, "missing input file descriptor");
    } else {
      status = smol_session_open(session, inFd, &SMOL_IMPORT_DEFAULTS, error, sizeof error);
      close(inFd);
      shouldExportBlob = (status == SMOL_EDIT_OK);
    }
  } else if (cmd == "export_step" || cmd == "export_iges" || cmd == "export_stl") {
    int outFd = xpc_dictionary_dup_fd(req, "out");
    if (outFd < 0) {
      status = SMOL_EDIT_IO_FAILED;
      std::snprintf(error, sizeof error, "missing output file descriptor");
    } else {
      if (cmd == "export_step")
        status = smol_session_export_step(session, outFd, error, sizeof error);
      else if (cmd == "export_iges")
        status = smol_session_export_iges(session, outFd, error, sizeof error);
      else
        status = smol_session_export_stl(session, outFd, (int)getI(req, "ascii"), &SMOL_IMPORT_DEFAULTS, error,
                                         sizeof error);
      fsync(outFd);
      close(outFd);
    }
  } else if (cmd == "undo") {
    status = smol_session_undo(session, error, sizeof error);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "redo") {
    status = smol_session_redo(session, error, sizeof error);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "mark_saved") {
    smol_session_mark_saved(session);
  } else if (cmd == "add_primitive") {
    double params[4] = {getD(req, "p0"), getD(req, "p1"), getD(req, "p2"), getD(req, "p3")};
    double origin[3] = {getD(req, "ox"), getD(req, "oy"), getD(req, "oz")};
    status = smol_session_add_primitive(session, (SmolPrimitiveKind)getI(req, "kind"), getS(req, "name"), params,
                                        origin, &outNodeId, error, sizeof error);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "translate") {
    status = smol_session_translate(session, (uint32_t)getI(req, "nodeId"), getD(req, "dx"), getD(req, "dy"),
                                    getD(req, "dz"), error, sizeof error);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "rotate") {
    double origin[3] = {getD(req, "ox"), getD(req, "oy"), getD(req, "oz")};
    double dir[3] = {getD(req, "ax"), getD(req, "ay"), getD(req, "az")};
    status = smol_session_rotate(session, (uint32_t)getI(req, "nodeId"), origin, dir, getD(req, "angle"), error,
                                 sizeof error);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "scale") {
    double center[3] = {getD(req, "cx"), getD(req, "cy"), getD(req, "cz")};
    status = smol_session_scale(session, (uint32_t)getI(req, "nodeId"), center, getD(req, "sx", 1), getD(req, "sy", 1),
                                getD(req, "sz", 1), error, sizeof error);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "mirror") {
    double origin[3] = {getD(req, "ox"), getD(req, "oy"), getD(req, "oz")};
    double normal[3] = {getD(req, "nx"), getD(req, "ny"), getD(req, "nz")};
    status = smol_session_mirror(session, (uint32_t)getI(req, "nodeId"), origin, normal, (int)getI(req, "copy"),
                                 &outNodeId, error, sizeof error);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "duplicate") {
    status = smol_session_duplicate(session, (uint32_t)getI(req, "nodeId"), getD(req, "dx"), getD(req, "dy"),
                                    getD(req, "dz"), &outNodeId, error, sizeof error);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "linear_pattern") {
    status = smol_session_linear_pattern(session, (uint32_t)getI(req, "nodeId"), (uint32_t)getI(req, "count", 2),
                                         getD(req, "dx"), getD(req, "dy"), getD(req, "dz"), error, sizeof error);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "circular_pattern") {
    double origin[3] = {getD(req, "ox"), getD(req, "oy"), getD(req, "oz")};
    double dir[3] = {getD(req, "ax"), getD(req, "ay"), getD(req, "az")};
    status = smol_session_circular_pattern(session, (uint32_t)getI(req, "nodeId"), (uint32_t)getI(req, "count", 2),
                                           origin, dir, getD(req, "angle", 360), error, sizeof error);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "boolean") {
    status = smol_session_boolean(session, (SmolBooleanOp)getI(req, "op"), (uint32_t)getI(req, "target"),
                                  (uint32_t)getI(req, "tool"), (int)getI(req, "keepTool"), &outNodeId, error,
                                  sizeof error);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "fillet") {
    status = smol_session_fillet(session, (uint32_t)getI(req, "nodeId"), getD(req, "radius"), error, sizeof error);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "chamfer") {
    status = smol_session_chamfer(session, (uint32_t)getI(req, "nodeId"), getD(req, "distance"), error, sizeof error);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "shell") {
    status = smol_session_shell(session, (uint32_t)getI(req, "nodeId"), getD(req, "thickness"), nullptr, 0, error,
                                sizeof error);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "extrude_face") {
    status = smol_session_extrude_face(session, (uint32_t)getI(req, "nodeId"), (uint32_t)getI(req, "faceIndex"),
                                       getD(req, "distance"), (SmolExtrudeMode)getI(req, "mode"), &outNodeId, error,
                                       sizeof error);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "split") {
    double origin[3] = {getD(req, "ox"), getD(req, "oy"), getD(req, "oz")};
    double normal[3] = {getD(req, "nx"), getD(req, "ny"), getD(req, "nz")};
    uint32_t aId = UINT32_MAX, bId = UINT32_MAX;
    status = smol_session_split_by_plane(session, (uint32_t)getI(req, "nodeId"), origin, normal, &aId, &bId, error,
                                         sizeof error);
    outNodeId = bId;
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "delete") {
    status = smol_session_delete_node(session, (uint32_t)getI(req, "nodeId"), error, sizeof error);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "rename") {
    status = smol_session_rename_node(session, (uint32_t)getI(req, "nodeId"), getS(req, "name"), error, sizeof error);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "set_color") {
    status = smol_session_set_color(session, (uint32_t)getI(req, "nodeId"), getD(req, "r"), getD(req, "g"),
                                    getD(req, "b"), getD(req, "a", 1.0), error, sizeof error);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "align_to_ground") {
    status = smol_session_align_to_ground(session, (uint32_t)getI(req, "nodeId"), error, sizeof error);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "center_on_origin") {
    status = smol_session_center_on_origin(session, (uint32_t)getI(req, "nodeId"), error, sizeof error);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "pick_face") {
    double ro[3] = {getD(req, "ox"), getD(req, "oy"), getD(req, "oz")};
    double rd[3] = {getD(req, "dx"), getD(req, "dy"), getD(req, "dz")};
    uint32_t faceIdx = 0;
    double pt[3] = {}, norm[3] = {};
    status = smol_session_pick_face(session, (uint32_t)getI(req, "nodeId"), ro, rd, &faceIdx, pt, norm, error,
                                    sizeof error);
    if (status == SMOL_EDIT_OK) {
      xpc_dictionary_set_int64(reply, "faceIndex", faceIdx);
      xpc_dictionary_set_double(reply, "px", pt[0]);
      xpc_dictionary_set_double(reply, "py", pt[1]);
      xpc_dictionary_set_double(reply, "pz", pt[2]);
      xpc_dictionary_set_double(reply, "nx", norm[0]);
      xpc_dictionary_set_double(reply, "ny", norm[1]);
      xpc_dictionary_set_double(reply, "nz", norm[2]);
    }
  } else if (cmd == "extrude_sketch") {
    double params[4] = {getD(req, "p0"), getD(req, "p1"), getD(req, "p2"), getD(req, "p3")};
    double origin[3] = {getD(req, "ox"), getD(req, "oy"), getD(req, "oz")};
    double normal[3] = {getD(req, "nx"), getD(req, "ny"), getD(req, "nz", 1.0)};
    status = smol_session_extrude_sketch(session, (SmolSketchKind)getI(req, "kind"), getS(req, "name"), params,
                                         origin, normal, getD(req, "distance", 10.0), &outNodeId, error, sizeof error);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "revolve_sketch") {
    double params[4] = {getD(req, "p0"), getD(req, "p1"), getD(req, "p2"), getD(req, "p3")};
    status = smol_session_revolve_sketch(session, (SmolSketchKind)getI(req, "kind"), getS(req, "name"), params,
                                         getD(req, "offsetX", 20.0), getD(req, "offsetZ", 0.0),
                                         getD(req, "angle", 360.0), &outNodeId, error, sizeof error);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "loft_circle_to_rect") {
    status = smol_session_loft_circle_to_rect(session, getS(req, "name"), getD(req, "radius", 12.0),
                                              getD(req, "width", 28.0), getD(req, "depth", 18.0),
                                              getD(req, "height", 26.0), &outNodeId, error, sizeof error);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "sweep_pipe") {
    double pts[12] = {getD(req, "x0", 0),   getD(req, "y0", 0),   getD(req, "z0", 0),
                      getD(req, "x1", 0),   getD(req, "y1", 0),   getD(req, "z1", 20),
                      getD(req, "x2", 20),  getD(req, "y2", 10),  getD(req, "z2", 30),
                      getD(req, "x3", 40),  getD(req, "y3", 0),   getD(req, "z3", 25)};
    uint32_t count = (uint32_t)getI(req, "count", 4);
    status = smol_session_sweep_pipe(session, getS(req, "name"), getD(req, "radius", 4.0), pts, count, &outNodeId,
                                     error, sizeof error);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "add_hole") {
    double center[3] = {getD(req, "cx"), getD(req, "cy"), getD(req, "cz")};
    double dir[3] = {getD(req, "dx"), getD(req, "dy"), getD(req, "dz", -1.0)};
    status = smol_session_add_hole(session, (uint32_t)getI(req, "nodeId"), center, dir, getD(req, "diameter", 8.0),
                                   getD(req, "depth", 50.0), getD(req, "cboreDiameter", 0.0),
                                   getD(req, "cboreDepth", 0.0), error, sizeof error);
    shouldExportBlob = (status == SMOL_EDIT_OK);
  } else if (cmd == "measure") {
    SmolMeasurement m{};
    status = smol_session_measure_node(session, (uint32_t)getI(req, "nodeId"), &m, error, sizeof error);
    if (status == SMOL_EDIT_OK) {
      xpc_dictionary_set_double(reply, "volumeMm3", m.volumeMm3);
      xpc_dictionary_set_double(reply, "surfaceAreaMm2", m.surfaceAreaMm2);
      xpc_dictionary_set_double(reply, "comX", m.centerOfMass[0]);
      xpc_dictionary_set_double(reply, "comY", m.centerOfMass[1]);
      xpc_dictionary_set_double(reply, "comZ", m.centerOfMass[2]);
      xpc_dictionary_set_double(reply, "minX", m.boundsMin[0]);
      xpc_dictionary_set_double(reply, "minY", m.boundsMin[1]);
      xpc_dictionary_set_double(reply, "minZ", m.boundsMin[2]);
      xpc_dictionary_set_double(reply, "maxX", m.boundsMax[0]);
      xpc_dictionary_set_double(reply, "maxY", m.boundsMax[1]);
      xpc_dictionary_set_double(reply, "maxZ", m.boundsMax[2]);
      xpc_dictionary_set_int64(reply, "faceCount", m.faceCount);
      xpc_dictionary_set_int64(reply, "edgeCount", m.edgeCount);
      xpc_dictionary_set_int64(reply, "solidCount", m.solidCount);
    }
  } else {
    status = SMOL_EDIT_INVALID_ARG;
    std::snprintf(error, sizeof error, "unknown command: %s", cmd.c_str());
  }

  if (shouldExportBlob) {
    int outFd = xpc_dictionary_dup_fd(req, "out");
    if (outFd >= 0) {
      SmolEditStatus bstatus = smol_session_export_blob(session, outFd, &SMOL_IMPORT_DEFAULTS, error, sizeof error);
      fsync(outFd);
      close(outFd);
      if (bstatus != SMOL_EDIT_OK) status = bstatus;
    }
  }

  xpc_dictionary_set_int64(reply, "status", status);
  if (status != SMOL_EDIT_OK) xpc_dictionary_set_string(reply, "error", error);
  xpc_dictionary_set_bool(reply, "canUndo", smol_session_can_undo(session) != 0);
  xpc_dictionary_set_bool(reply, "canRedo", smol_session_can_redo(session) != 0);
  xpc_dictionary_set_bool(reply, "isDirty", smol_session_is_dirty(session) != 0);
  xpc_dictionary_set_int64(reply, "nodeCount", smol_session_node_count(session));
  if (outNodeId != UINT32_MAX) xpc_dictionary_set_int64(reply, "outNodeId", outNodeId);
}

static void handleConnection(xpc_connection_t peer) {
  auto* ctx = new PeerContext{smol_session_create()};
  activeSessions++;

  xpc_connection_set_event_handler(peer, ^(xpc_object_t event) {
    xpc_type_t type = xpc_get_type(event);
    if (type == XPC_TYPE_ERROR) {
      if (event == XPC_ERROR_CONNECTION_INVALID) {
        dispatch_async(editQueue, ^{
          if (ctx->session) {
            smol_session_destroy(ctx->session);
            ctx->session = nullptr;
          }
          delete ctx;
          if (--activeSessions == 0) exit(0);
        });
      }
      return;
    }
    if (type != XPC_TYPE_DICTIONARY) return;
    xpc_retain(event);
    xpc_retain(peer);
    dispatch_async(editQueue, ^{
      xpc_object_t reply = xpc_dictionary_create_reply(event);
      if (reply && ctx->session) {
        handleCommand(ctx->session, event, reply);
        xpc_connection_send_message(peer, reply);
        xpc_release(reply);
      }
      xpc_release(event);
      xpc_release(peer);
    });
  });
  xpc_connection_resume(peer);
}

int main() {
  editQueue = dispatch_queue_create("dev.rocry.smolstep.editor.queue", DISPATCH_QUEUE_SERIAL);
  xpc_main(handleConnection);
}
