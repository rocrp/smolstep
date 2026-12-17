// Internal: what every format's importer shares. The input file mapped into memory, affine
// transforms, and the blob under construction (nodes, parts, meshes, edges, strings).
#ifndef SMOLSTEP_BUILDER_H
#define SMOLSTEP_BUILDER_H

#include "smolstep/blob.h"
#include "smolstep/importer.h"

#include <cstddef>
#include <cstdint>
#include <string>
#include <utility>
#include <vector>

namespace smol {

struct ImportError {
  SmolImportStatus status;
  std::string message;
};

// The input file, mapped read-only.
class MappedFile {
 public:
  explicit MappedFile(int fd);
  ~MappedFile();
  MappedFile(const MappedFile&) = delete;
  MappedFile& operator=(const MappedFile&) = delete;
  const char* data() const { return data_; }
  size_t size() const { return size_; }

 private:
  char* data_ = nullptr;
  size_t size_ = 0;
};

// An affine transform: rows of a 3x4 matrix, the last column is the translation.
struct Affine {
  double m[3][4] = {{1, 0, 0, 0}, {0, 1, 0, 0}, {0, 0, 1, 0}};

  Affine operator*(const Affine& o) const;
  void apply(const double p[3], double out[3]) const;   // point
  void applyLinear(const double v[3], double out[3]) const;  // direction, no translation
  double determinant() const;
  Affine inverse() const;  // throws ImportError for a singular matrix
  // Orthonormal with determinant +1: a rotation, so normals need no correction.
  bool isRotation() const;
  Affine translationOnly() const;
  Affine linearOnly() const;
  void store(float out[16]) const;  // column-major 4x4
};

// Fixed import parameters of mesh formats (STL, 3MF), part of the cache key like the
// tessellation options: faces meeting at more than this angle get a crease and an edge line.
constexpr double kCreaseAngleDegrees = 30.0;

struct BlobBuilder {
  std::vector<SmolNode> nodes;
  std::vector<SmolPart> parts;
  std::vector<SmolVertex> vertices;
  std::vector<uint32_t> indices;
  std::vector<float> edgeVertices;
  std::string strings;
  std::vector<Affine> worldTransforms;  // per node

  std::pair<uint32_t, uint32_t> addString(const std::string& s);

  // Appends a node without a part and returns its index. The parent's childCount is not
  // touched: call commitNode once the node is known to stay, or dropLastNode.
  uint32_t pushNode(const std::string& name, const Affine& local, uint32_t parent, uint32_t depth);
  void commitNode(uint32_t index);
  void dropLastNode();
  // An assembly node whose only child is a part becomes that part (exporters' wrapper
  // products and single-component objects). Call after its children were added.
  void collapseSingleLeaf(uint32_t index, const Affine& local);

  // Part with a mesh made from triangles: welds equal positions, splits normals at creases and
  // color changes, and extracts crease and boundary edges. `triangleColors` is one packed RGBA
  // (r | g << 8 | b << 16 | a << 24, alpha 0 for none) per triangle, or null; `bake` is applied
  // to the positions first (and flips the winding when it mirrors).
  uint32_t addMeshPart(const std::string& name, const float* positions, size_t vertexCount, const uint32_t* triangles,
                       size_t triangleCount, const uint32_t* triangleColors, const Affine* bake = nullptr);
  // Opens a part whose geometry the caller appends to vertices, indices and edgeVertices; ends
  // it with finishPart, which sets counts and bounds.
  SmolPart beginPart(const std::string& name);
  uint32_t finishPart(SmolPart part);

  // Fills node bounds and checks the result; then writes the blob.
  void finish(const char* emptyMessage);
  void write(int fd) const;
};

// Packs an sRGB color from 0..1 components; alpha is at least 1 so it never means "none".
uint32_t packColor(double r, double g, double b, double a);

// Readers. Each fills the builder or throws ImportError.
void importStep(const MappedFile& input, const SmolImportOptions& options, BlobBuilder& builder);
void importIges(int fd, const SmolImportOptions& options, BlobBuilder& builder);  // reads fd by path
void import3mf(const MappedFile& input, BlobBuilder& builder);
bool isStl(const MappedFile& input);  // ASCII, or binary whose size matches its triangle count
void importStl(const MappedFile& input, BlobBuilder& builder);

}  // namespace smol

#endif
