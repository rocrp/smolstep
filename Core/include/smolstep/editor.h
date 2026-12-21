// SmolStep CAD editor C API: direct-modeling B-Rep editing session on OpenCascade.
//
// Keeps an editable assembly tree of exact B-Rep bodies (loaded from STEP/IGES or created from
// primitives) with undo/redo, incremental mesh caching, direct modeling operations, exact mass
// properties, and STEP/IGES/STL export.
//
// Lengths are millimetres; angles are degrees; colors are sRGB RGBA in [0, 1].
// Not thread-safe: callers must serialize access to a session (and across OCCT calls).
#ifndef SMOLSTEP_EDITOR_H
#define SMOLSTEP_EDITOR_H

#include "smolstep/importer.h"

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SmolSession SmolSession;

typedef enum {
  SMOL_EDIT_OK = 0,
  SMOL_EDIT_INVALID_ARG = 1,
  SMOL_EDIT_NOT_FOUND = 2,
  SMOL_EDIT_FAILED = 3,
  SMOL_EDIT_IO_FAILED = 4,
  SMOL_EDIT_INTERNAL = 5,
} SmolEditStatus;

typedef enum {
  SMOL_PRIM_BOX = 0,       // params: [width, depth, height, centered(0/1)]
  SMOL_PRIM_CYLINDER = 1,  // params: [radius, height, 0, 0]
  SMOL_PRIM_SPHERE = 2,    // params: [radius, 0, 0, 0]
  SMOL_PRIM_CONE = 3,      // params: [radiusBottom, radiusTop, height, 0]
  SMOL_PRIM_TORUS = 4,     // params: [majorRadius, minorRadius, 0, 0]
} SmolPrimitiveKind;

typedef enum {
  SMOL_BOOL_UNION = 0,
  SMOL_BOOL_SUBTRACT = 1,
  SMOL_BOOL_INTERSECT = 2,
} SmolBooleanOp;

typedef enum {
  SMOL_EXTRUDE_NEW_BODY = 0,
  SMOL_EXTRUDE_UNION = 1,
  SMOL_EXTRUDE_SUBTRACT = 2,
} SmolExtrudeMode;

typedef struct {
  double volumeMm3;
  double surfaceAreaMm2;
  double centerOfMass[3];
  double boundsMin[3];
  double boundsMax[3];
  uint32_t faceCount;
  uint32_t edgeCount;
  uint32_t solidCount;
} SmolMeasurement;

// Lifecycle
SmolSession* smol_session_create(void);
void smol_session_destroy(SmolSession* session);

// Open / New
SmolEditStatus smol_session_new(SmolSession* session);
SmolEditStatus smol_session_open(SmolSession* session, int inFd, const SmolImportOptions* options, char* error,
                                 size_t errorLength);

// Export
SmolEditStatus smol_session_export_blob(SmolSession* session, int outFd, const SmolImportOptions* options, char* error,
                                        size_t errorLength);
SmolEditStatus smol_session_export_step(SmolSession* session, int outFd, char* error, size_t errorLength);
SmolEditStatus smol_session_export_iges(SmolSession* session, int outFd, char* error, size_t errorLength);
SmolEditStatus smol_session_export_stl(SmolSession* session, int outFd, int ascii, const SmolImportOptions* options,
                                       char* error, size_t errorLength);

// State queries & Undo/Redo
uint32_t smol_session_node_count(const SmolSession* session);
int smol_session_can_undo(const SmolSession* session);
int smol_session_can_redo(const SmolSession* session);
int smol_session_is_dirty(const SmolSession* session);
void smol_session_mark_saved(SmolSession* session);
SmolEditStatus smol_session_undo(SmolSession* session, char* error, size_t errorLength);
SmolEditStatus smol_session_redo(SmolSession* session, char* error, size_t errorLength);

// Primitives
SmolEditStatus smol_session_add_primitive(SmolSession* session, SmolPrimitiveKind kind, const char* name,
                                          const double params[4], const double origin[3], uint32_t* outNodeId,
                                          char* error, size_t errorLength);

// Transforms (translate/rotate are O(1) location updates with zero re-meshing)
SmolEditStatus smol_session_translate(SmolSession* session, uint32_t nodeId, double dx, double dy, double dz,
                                      char* error, size_t errorLength);
SmolEditStatus smol_session_rotate(SmolSession* session, uint32_t nodeId, const double axisOrigin[3],
                                   const double axisDir[3], double angleDeg, char* error, size_t errorLength);
SmolEditStatus smol_session_scale(SmolSession* session, uint32_t nodeId, const double center[3], double sx, double sy,
                                  double sz, char* error, size_t errorLength);
SmolEditStatus smol_session_mirror(SmolSession* session, uint32_t nodeId, const double planeOrigin[3],
                                   const double planeNormal[3], int copy, uint32_t* outNodeId, char* error,
                                   size_t errorLength);
SmolEditStatus smol_session_duplicate(SmolSession* session, uint32_t nodeId, double dx, double dy, double dz,
                                      uint32_t* outNodeId, char* error, size_t errorLength);
SmolEditStatus smol_session_linear_pattern(SmolSession* session, uint32_t nodeId, uint32_t count, double stepX,
                                           double stepY, double stepZ, char* error, size_t errorLength);
SmolEditStatus smol_session_circular_pattern(SmolSession* session, uint32_t nodeId, uint32_t count,
                                             const double axisOrigin[3], const double axisDir[3], double totalAngleDeg,
                                             char* error, size_t errorLength);

// Booleans
SmolEditStatus smol_session_boolean(SmolSession* session, SmolBooleanOp op, uint32_t targetNodeId,
                                    uint32_t toolNodeId, int keepTool, uint32_t* outNodeId, char* error,
                                    size_t errorLength);

// Direct modeling: Fillet, Chamfer, Shell, Extrude Planar Face, Split by Plane
SmolEditStatus smol_session_fillet(SmolSession* session, uint32_t nodeId, double radius, char* error,
                                   size_t errorLength);
SmolEditStatus smol_session_fillet_edges(SmolSession* session, uint32_t nodeId, const uint32_t* edgeIndices,
                                         uint32_t edgeCount, double radius, char* error, size_t errorLength);
SmolEditStatus smol_session_chamfer(SmolSession* session, uint32_t nodeId, double distance, char* error,
                                    size_t errorLength);
SmolEditStatus smol_session_chamfer_edges(SmolSession* session, uint32_t nodeId, const uint32_t* edgeIndices,
                                          uint32_t edgeCount, double distance, char* error, size_t errorLength);
SmolEditStatus smol_session_shell(SmolSession* session, uint32_t nodeId, double thickness,
                                  const uint32_t* openFaceIndices, uint32_t openFaceCount, char* error,
                                  size_t errorLength);
SmolEditStatus smol_session_extrude_face(SmolSession* session, uint32_t nodeId, uint32_t faceIndex, double distance,
                                         SmolExtrudeMode mode, uint32_t* outNodeId, char* error, size_t errorLength);
SmolEditStatus smol_session_split_by_plane(SmolSession* session, uint32_t nodeId, const double planeOrigin[3],
                                           const double planeNormal[3], uint32_t* outNodeIdA, uint32_t* outNodeIdB,
                                           char* error, size_t errorLength);

// Metadata & Scene
SmolEditStatus smol_session_delete_node(SmolSession* session, uint32_t nodeId, char* error, size_t errorLength);
SmolEditStatus smol_session_rename_node(SmolSession* session, uint32_t nodeId, const char* name, char* error,
                                        size_t errorLength);
SmolEditStatus smol_session_set_color(SmolSession* session, uint32_t nodeId, double r, double g, double b, double a,
                                      char* error, size_t errorLength);

// Alignment helpers
SmolEditStatus smol_session_align_to_ground(SmolSession* session, uint32_t nodeId, char* error, size_t errorLength);
SmolEditStatus smol_session_center_on_origin(SmolSession* session, uint32_t nodeId, char* error, size_t errorLength);

// Exact B-Rep face picking by ray cast (world space)
SmolEditStatus smol_session_pick_face(SmolSession* session, uint32_t nodeId, const double rayOrigin[3],
                                      const double rayDir[3], uint32_t* outFaceIndex, double outPoint[3],
                                      double outNormal[3], char* error, size_t errorLength);

// Module 4: 2D Sketch Profiles -> 3D Solid Creation (Extrude, Revolve, Loft, Sweep)
typedef enum {
  SMOL_SKETCH_RECT = 0,          // params: [width, height, 0, 0]
  SMOL_SKETCH_ROUNDED_RECT = 1,  // params: [width, height, cornerRadius, 0]
  SMOL_SKETCH_CIRCLE = 2,        // params: [radius, 0, 0, 0]
  SMOL_SKETCH_POLYGON = 3,       // params: [sides, circumRadius, 0, 0]
  SMOL_SKETCH_SLOT = 4,          // params: [centerDistance, width, 0, 0]
} SmolSketchKind;

SmolEditStatus smol_session_extrude_sketch(SmolSession* session, SmolSketchKind kind, const char* name,
                                           const double params[4], const double planeOrigin[3],
                                           const double planeNormal[3], double distance, uint32_t* outNodeId,
                                           char* error, size_t errorLength);

SmolEditStatus smol_session_revolve_sketch(SmolSession* session, SmolSketchKind kind, const char* name,
                                           const double params[4], double offsetX, double offsetZ, double angleDeg,
                                           uint32_t* outNodeId, char* error, size_t errorLength);

SmolEditStatus smol_session_loft_circle_to_rect(SmolSession* session, const char* name, double bottomRadius,
                                                double rectW, double rectH, double height, uint32_t* outNodeId,
                                                char* error, size_t errorLength);

SmolEditStatus smol_session_sweep_pipe(SmolSession* session, const char* name, double radius, const double* points,
                                       uint32_t pointCount, uint32_t* outNodeId, char* error, size_t errorLength);

// Module 5: Fusion 360-style 1-click Hole / Counterbore tool
SmolEditStatus smol_session_add_hole(SmolSession* session, uint32_t nodeId, const double center[3],
                                     const double dir[3], double diameter, double depth, double cboreDiameter,
                                     double cboreDepth, char* error, size_t errorLength);

// Exact B-Rep measurements
SmolEditStatus smol_session_measure_node(SmolSession* session, uint32_t nodeId, SmolMeasurement* outMeasure,
                                         char* error, size_t errorLength);

#ifdef __cplusplus
}
#endif

#endif
