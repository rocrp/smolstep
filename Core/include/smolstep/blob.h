// SmolStep mesh cache blob, format version 1.
//
// One little-endian file per imported STEP file, written by the importer and memory-mapped by
// the app and the Quick Look extension. Every section starts at a 16-byte aligned offset from
// the start of the file. Lengths are millimetres. Disposable: bump SMOL_BLOB_VERSION on any
// change, and readers discard blobs with another version.
#ifndef SMOLSTEP_BLOB_H
#define SMOLSTEP_BLOB_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define SMOL_BLOB_MAGIC "SMOLSTP\0"
#define SMOL_BLOB_VERSION 1u
#define SMOL_NONE 0xFFFFFFFFu

typedef struct {
  uint64_t offset;  // bytes from the start of the file
  uint64_t count;   // elements, not bytes
} SmolSection;

// A node of the instance tree, in depth-first pre-order: a node's parent always comes first.
// Assemblies have part == SMOL_NONE. Each occurrence of a part is its own node, so the same
// part (mesh) can appear under several nodes.
typedef struct {
  uint32_t parent;       // index into nodes, SMOL_NONE for roots
  uint32_t part;         // index into parts, SMOL_NONE for assemblies
  uint32_t depth;        // 0 for roots
  uint32_t childCount;   // direct children
  uint32_t nameOffset;   // byte offset into strings (UTF-8, not NUL-terminated)
  uint32_t nameLength;   // bytes
  float transform[16];   // node to parent, column-major 4x4
  float boundsMin[3];    // world (assembled) axis-aligned bounds of the whole subtree
  float boundsMax[3];
} SmolNode;

// A unique part mesh, shared by all nodes that reference it. Ranges index the vertex,
// index and edge-vertex sections; triangle indices are relative to vertexStart.
typedef struct {
  uint32_t vertexStart;
  uint32_t vertexCount;
  uint32_t indexStart;
  uint32_t indexCount;      // 3 per triangle
  uint32_t edgeVertexStart;
  uint32_t edgeVertexCount; // 2 per line segment
  uint32_t nameOffset;
  uint32_t nameLength;
  float boundsMin[3];       // part-local bounds
  float boundsMax[3];
} SmolPart;

typedef struct {
  float position[3];
  float normal[3];
  uint8_t color[4];  // sRGB RGBA; alpha 0 means "no STEP color, use the default material"
} SmolVertex;

typedef struct {
  char magic[8];
  uint32_t version;
  uint32_t flags;           // reserved, 0
  float boundsMin[3];       // world bounds of the whole model
  float boundsMax[3];
  SmolSection nodes;        // SmolNode
  SmolSection parts;        // SmolPart
  SmolSection vertices;     // SmolVertex
  SmolSection indices;      // uint32_t
  SmolSection edgeVertices; // float[3], line-list pairs
  SmolSection strings;      // bytes
} SmolBlobHeader;

#ifdef __cplusplus
}
#endif

#endif
