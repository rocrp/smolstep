#include "builder.h"

#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <unordered_map>

namespace smol {

MappedFile::MappedFile(int fd) {
  struct stat st {};
  if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode)) throw ImportError{SMOL_IMPORT_IO_FAILED, "input is not a regular file"};
  size_ = (size_t)st.st_size;
  if (size_ == 0) throw ImportError{SMOL_IMPORT_READ_FAILED, "input file is empty"};
  void* p = mmap(nullptr, size_, PROT_READ, MAP_PRIVATE, fd, 0);
  if (p == MAP_FAILED) throw ImportError{SMOL_IMPORT_IO_FAILED, "cannot map input file"};
  data_ = (char*)p;
}

MappedFile::~MappedFile() { munmap(data_, size_); }

// MARK: - Affine

Affine Affine::operator*(const Affine& o) const {
  Affine r;
  for (int i = 0; i < 3; i++) {
    for (int j = 0; j < 4; j++) {
      double v = j == 3 ? m[i][3] : 0.0;
      for (int k = 0; k < 3; k++) v += m[i][k] * o.m[k][j];
      r.m[i][j] = v;
    }
  }
  return r;
}

void Affine::apply(const double p[3], double out[3]) const {
  for (int i = 0; i < 3; i++) out[i] = m[i][0] * p[0] + m[i][1] * p[1] + m[i][2] * p[2] + m[i][3];
}

void Affine::applyLinear(const double v[3], double out[3]) const {
  for (int i = 0; i < 3; i++) out[i] = m[i][0] * v[0] + m[i][1] * v[1] + m[i][2] * v[2];
}

double Affine::determinant() const {
  return m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1]) - m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0]) +
         m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0]);
}

Affine Affine::inverse() const {
  double det = determinant();
  if (std::abs(det) < 1e-300) throw ImportError{SMOL_IMPORT_READ_FAILED, "a placement transform is singular"};
  Affine r;
  r.m[0][0] = (m[1][1] * m[2][2] - m[1][2] * m[2][1]) / det;
  r.m[0][1] = (m[0][2] * m[2][1] - m[0][1] * m[2][2]) / det;
  r.m[0][2] = (m[0][1] * m[1][2] - m[0][2] * m[1][1]) / det;
  r.m[1][0] = (m[1][2] * m[2][0] - m[1][0] * m[2][2]) / det;
  r.m[1][1] = (m[0][0] * m[2][2] - m[0][2] * m[2][0]) / det;
  r.m[1][2] = (m[0][2] * m[1][0] - m[0][0] * m[1][2]) / det;
  r.m[2][0] = (m[1][0] * m[2][1] - m[1][1] * m[2][0]) / det;
  r.m[2][1] = (m[0][1] * m[2][0] - m[0][0] * m[2][1]) / det;
  r.m[2][2] = (m[0][0] * m[1][1] - m[0][1] * m[1][0]) / det;
  for (int i = 0; i < 3; i++) r.m[i][3] = -(r.m[i][0] * m[0][3] + r.m[i][1] * m[1][3] + r.m[i][2] * m[2][3]);
  return r;
}

bool Affine::isRotation() const {
  for (int a = 0; a < 3; a++) {
    for (int b = a; b < 3; b++) {
      double dot = m[0][a] * m[0][b] + m[1][a] * m[1][b] + m[2][a] * m[2][b];
      if (std::abs(dot - (a == b ? 1.0 : 0.0)) > 1e-6) return false;
    }
  }
  return determinant() > 0;
}

Affine Affine::translationOnly() const {
  Affine r;
  for (int i = 0; i < 3; i++) r.m[i][3] = m[i][3];
  return r;
}

Affine Affine::linearOnly() const {
  Affine r = *this;
  for (int i = 0; i < 3; i++) r.m[i][3] = 0;
  return r;
}

void Affine::store(float out[16]) const {
  for (int col = 0; col < 4; col++) {
    for (int row = 0; row < 3; row++) out[col * 4 + row] = (float)m[row][col];
    out[col * 4 + 3] = col == 3 ? 1.0f : 0.0f;
  }
}

uint32_t packColor(double r, double g, double b, double a) {
  auto byte = [](double v) { return (uint32_t)std::lround(std::clamp(v, 0.0, 1.0) * 255.0); };
  return byte(r) | byte(g) << 8 | byte(b) << 16 | std::max<uint32_t>(byte(a), 1) << 24;
}

// MARK: - Nodes

namespace {

void unionBounds(float* lo, float* hi, const float* childLo, const float* childHi) {
  for (int k = 0; k < 3; k++) {
    lo[k] = std::min(lo[k], childLo[k]);
    hi[k] = std::max(hi[k], childHi[k]);
  }
}

}  // namespace

std::pair<uint32_t, uint32_t> BlobBuilder::addString(const std::string& s) {
  auto r = std::make_pair((uint32_t)strings.size(), (uint32_t)s.size());
  strings += s;
  return r;
}

uint32_t BlobBuilder::pushNode(const std::string& name, const Affine& local, uint32_t parent, uint32_t depth) {
  SmolNode node{};
  node.parent = parent;
  node.depth = depth;
  node.part = SMOL_NONE;
  auto [nameOffset, nameLength] = addString(name);
  node.nameOffset = nameOffset;
  node.nameLength = nameLength;
  local.store(node.transform);
  nodes.push_back(node);
  worldTransforms.push_back(parent == SMOL_NONE ? local : worldTransforms[parent] * local);
  return (uint32_t)nodes.size() - 1;
}

void BlobBuilder::commitNode(uint32_t index) {
  if (nodes[index].parent != SMOL_NONE) nodes[nodes[index].parent].childCount++;
}

void BlobBuilder::dropLastNode() {
  nodes.pop_back();
  worldTransforms.pop_back();
}

void BlobBuilder::collapseSingleLeaf(uint32_t index, const Affine& local) {
  if (nodes[index].childCount != 1 || nodes.size() != index + 2 || nodes[index + 1].part == SMOL_NONE) return;
  Affine childLocal = worldTransforms[index].inverse() * worldTransforms[index + 1];
  nodes[index].part = nodes[index + 1].part;
  nodes[index].childCount = 0;
  worldTransforms[index] = worldTransforms[index + 1];
  (local * childLocal).store(nodes[index].transform);
  dropLastNode();
}

// MARK: - Parts

SmolPart BlobBuilder::beginPart(const std::string& name) {
  SmolPart part{};
  part.vertexStart = (uint32_t)vertices.size();
  part.indexStart = (uint32_t)indices.size();
  part.edgeVertexStart = (uint32_t)(edgeVertices.size() / 3);
  auto [nameOffset, nameLength] = addString(name);
  part.nameOffset = nameOffset;
  part.nameLength = nameLength;
  return part;
}

uint32_t BlobBuilder::finishPart(SmolPart part) {
  part.vertexCount = (uint32_t)vertices.size() - part.vertexStart;
  part.indexCount = (uint32_t)indices.size() - part.indexStart;
  part.edgeVertexCount = (uint32_t)(edgeVertices.size() / 3) - part.edgeVertexStart;
  float lo[3] = {INFINITY, INFINITY, INFINITY}, hi[3] = {-INFINITY, -INFINITY, -INFINITY};
  for (uint32_t i = part.vertexStart; i < part.vertexStart + part.vertexCount; i++)
    unionBounds(lo, hi, vertices[i].position, vertices[i].position);
  if (part.vertexCount == 0) std::fill(lo, lo + 3, 0.0f), std::fill(hi, hi + 3, 0.0f);
  std::copy(lo, lo + 3, part.boundsMin);
  std::copy(hi, hi + 3, part.boundsMax);
  parts.push_back(part);
  return (uint32_t)parts.size() - 1;
}

namespace {

struct PositionKey {
  uint32_t bits[3];
  bool operator==(const PositionKey& o) const { return std::memcmp(bits, o.bits, sizeof bits) == 0; }
};
struct PositionHash {
  size_t operator()(const PositionKey& k) const {
    uint64_t h = 1469598103934665603ull;
    for (uint32_t b : k.bits) h = (h ^ b) * 1099511628211ull;
    return (size_t)h;
  }
};

struct CornerKey {
  uint32_t vertex;
  int32_t normal[3];  // unit normal quantized to 1e-4
  uint32_t color;
  bool operator==(const CornerKey& o) const { return std::memcmp(this, &o, sizeof *this) == 0; }
};
struct CornerHash {
  size_t operator()(const CornerKey& k) const {
    uint64_t h = 1469598103934665603ull;
    const uint32_t words[5] = {k.vertex, (uint32_t)k.normal[0], (uint32_t)k.normal[1], (uint32_t)k.normal[2], k.color};
    for (uint32_t w : words) h = (h ^ w) * 1099511628211ull;
    return (size_t)h;
  }
};

struct Vec3 {
  double x = 0, y = 0, z = 0;
  Vec3 operator-(const Vec3& o) const { return {x - o.x, y - o.y, z - o.z}; }
  Vec3 operator+(const Vec3& o) const { return {x + o.x, y + o.y, z + o.z}; }
  double dot(const Vec3& o) const { return x * o.x + y * o.y + z * o.z; }
  Vec3 cross(const Vec3& o) const { return {y * o.z - z * o.y, z * o.x - x * o.z, x * o.y - y * o.x}; }
  double length() const { return std::sqrt(dot(*this)); }
  Vec3 unit() const {
    double l = length();
    return l > 0 ? Vec3{x / l, y / l, z / l} : Vec3{};
  }
};

}  // namespace

uint32_t BlobBuilder::addMeshPart(const std::string& name, const float* positions, size_t vertexCount,
                                  const uint32_t* triangles, size_t triangleCount, const uint32_t* triangleColors,
                                  const Affine* bake) {
  // Weld positions that are bitwise equal (after baking), so neighbouring triangles share
  // vertices whether the file indexed them (3MF) or repeated them (STL).
  std::vector<Vec3> welded;
  std::vector<uint32_t> weldOf(vertexCount);
  {
    std::unordered_map<PositionKey, uint32_t, PositionHash> byPosition;
    byPosition.reserve(vertexCount);
    for (size_t i = 0; i < vertexCount; i++) {
      double p[3] = {positions[3 * i], positions[3 * i + 1], positions[3 * i + 2]};
      if (bake) {
        double q[3];
        bake->apply(p, q);
        std::copy(q, q + 3, p);
      }
      float f[3] = {(float)p[0], (float)p[1], (float)p[2]};
      PositionKey key{};
      for (int k = 0; k < 3; k++) {
        if (f[k] == 0.0f) f[k] = 0.0f;  // -0 and +0 weld
        std::memcpy(&key.bits[k], &f[k], 4);
      }
      auto [it, inserted] = byPosition.emplace(key, (uint32_t)welded.size());
      if (inserted) welded.push_back({f[0], f[1], f[2]});
      weldOf[i] = it->second;
    }
  }

  // Faces: welded corners, area-weighted normal, color. Degenerate triangles are dropped.
  const bool flip = bake && bake->determinant() < 0;
  struct Face {
    uint32_t v[3];
    Vec3 normal;  // cross product, length = 2 * area
    Vec3 unit;
    uint32_t color;
  };
  std::vector<Face> faces;
  faces.reserve(triangleCount);
  for (size_t t = 0; t < triangleCount; t++) {
    uint32_t a = triangles[3 * t], b = triangles[3 * t + 1], c = triangles[3 * t + 2];
    if (a >= vertexCount || b >= vertexCount || c >= vertexCount)
      throw ImportError{SMOL_IMPORT_READ_FAILED, "a triangle refers to a vertex that does not exist"};
    Face f{{weldOf[a], weldOf[b], weldOf[c]}, {}, {}, triangleColors ? triangleColors[t] : 0};
    if (flip) std::swap(f.v[1], f.v[2]);
    if (f.v[0] == f.v[1] || f.v[1] == f.v[2] || f.v[0] == f.v[2]) continue;
    f.normal = (welded[f.v[1]] - welded[f.v[0]]).cross(welded[f.v[2]] - welded[f.v[0]]);
    if (f.normal.length() == 0) continue;
    f.unit = f.normal.unit();
    faces.push_back(f);
  }

  // Faces around each welded vertex (compressed rows).
  std::vector<uint32_t> start(welded.size() + 1, 0), around(faces.size() * 3);
  for (const Face& f : faces)
    for (uint32_t v : f.v) start[v + 1]++;
  for (size_t i = 0; i < welded.size(); i++) start[i + 1] += start[i];
  {
    std::vector<uint32_t> fill(start.begin(), start.end() - 1);
    for (uint32_t fi = 0; fi < faces.size(); fi++)
      for (uint32_t v : faces[fi].v) around[fill[v]++] = fi;
  }

  // Corner normals: the area-weighted average of the faces around the vertex that meet this
  // face within the crease angle. Corners with the same vertex, normal and color share one
  // output vertex.
  const double creaseCos = std::cos(kCreaseAngleDegrees * M_PI / 180.0);
  SmolPart part = beginPart(name);
  std::unordered_map<CornerKey, uint32_t, CornerHash> corners;
  corners.reserve(welded.size() * 2);
  for (const Face& f : faces) {
    uint32_t out[3];
    for (int k = 0; k < 3; k++) {
      uint32_t v = f.v[k];
      Vec3 sum;
      for (uint32_t i = start[v]; i < start[v + 1]; i++) {
        const Face& g = faces[around[i]];
        if (g.unit.dot(f.unit) >= creaseCos) sum = sum + g.normal;
      }
      Vec3 n = sum.unit();
      CornerKey key{v, {(int32_t)std::lround(n.x * 1e4), (int32_t)std::lround(n.y * 1e4), (int32_t)std::lround(n.z * 1e4)},
                    f.color};
      auto [it, inserted] = corners.emplace(key, (uint32_t)(vertices.size() - part.vertexStart));
      if (inserted) {
        SmolVertex sv{};
        const float position[3] = {(float)welded[v].x, (float)welded[v].y, (float)welded[v].z};
        const float normal[3] = {(float)n.x, (float)n.y, (float)n.z};
        std::copy(position, position + 3, sv.position);
        std::copy(normal, normal + 3, sv.normal);
        std::memcpy(sv.color, &f.color, 4);
        vertices.push_back(sv);
      }
      out[k] = it->second;
    }
    indices.insert(indices.end(), {out[0], out[1], out[2]});
  }

  // Edge lines: open boundaries, non-manifold edges, creases and color changes.
  struct EdgeUse {
    uint32_t face;
    uint32_t count;
    bool feature;
  };
  std::unordered_map<uint64_t, EdgeUse> edges;
  edges.reserve(faces.size() * 2);
  std::vector<uint64_t> order;  // first-seen order, so the output does not depend on hashing
  order.reserve(faces.size() * 3 / 2);
  for (uint32_t fi = 0; fi < faces.size(); fi++) {
    const Face& f = faces[fi];
    for (int k = 0; k < 3; k++) {
      uint32_t a = f.v[k], b = f.v[(k + 1) % 3];
      uint64_t key = (uint64_t)std::min(a, b) << 32 | std::max(a, b);
      auto [it, inserted] = edges.emplace(key, EdgeUse{fi, 1, false});
      if (inserted) {
        order.push_back(key);
        continue;
      }
      EdgeUse& use = it->second;
      use.count++;
      const Face& g = faces[use.face];
      if (use.count == 2 && (g.unit.dot(f.unit) < creaseCos || g.color != f.color)) use.feature = true;
    }
  }
  for (uint64_t key : order) {
    const EdgeUse& use = edges[key];
    if (use.count == 2 && !use.feature) continue;
    const Vec3& p = welded[key >> 32];
    const Vec3& q = welded[key & 0xFFFFFFFFu];
    edgeVertices.insert(edgeVertices.end(), {(float)p.x, (float)p.y, (float)p.z, (float)q.x, (float)q.y, (float)q.z});
  }
  return finishPart(part);
}

// MARK: - Finishing and writing

void BlobBuilder::finish(const char* emptyMessage) {
  if (vertices.empty()) throw ImportError{SMOL_IMPORT_EMPTY, emptyMessage};
  // Subtree bounds: leaves from their part, assemblies as the union of their children.
  for (SmolNode& n : nodes) {
    std::fill(n.boundsMin, n.boundsMin + 3, INFINITY);
    std::fill(n.boundsMax, n.boundsMax + 3, -INFINITY);
  }
  for (size_t i = nodes.size(); i-- > 0;) {
    SmolNode& n = nodes[i];
    if (n.part != SMOL_NONE && parts[n.part].vertexCount > 0) {
      const SmolPart& part = parts[n.part];
      for (int c = 0; c < 8; c++) {
        double p[3] = {c & 1 ? part.boundsMax[0] : part.boundsMin[0], c & 2 ? part.boundsMax[1] : part.boundsMin[1],
                       c & 4 ? part.boundsMax[2] : part.boundsMin[2]};
        double w[3];
        worldTransforms[i].apply(p, w);
        const float xyz[3] = {(float)w[0], (float)w[1], (float)w[2]};
        unionBounds(n.boundsMin, n.boundsMax, xyz, xyz);
      }
    }
    if (n.parent != SMOL_NONE) unionBounds(nodes[n.parent].boundsMin, nodes[n.parent].boundsMax, n.boundsMin, n.boundsMax);
  }
}

namespace {

void writeAll(int fd, const void* data, size_t size) {
  const char* p = (const char*)data;
  while (size > 0) {
    ssize_t n = ::write(fd, p, size);
    if (n <= 0) throw ImportError{SMOL_IMPORT_IO_FAILED, "cannot write output"};
    p += n;
    size -= (size_t)n;
  }
}

}  // namespace

void BlobBuilder::write(int fd) const {
  SmolBlobHeader header{};
  std::memcpy(header.magic, SMOL_BLOB_MAGIC, 8);
  header.version = SMOL_BLOB_VERSION;

  uint64_t offset = 0;
  auto align = [](uint64_t v) { return (v + 15) & ~uint64_t(15); };
  offset = align(sizeof(SmolBlobHeader));
  auto place = [&](SmolSection& s, uint64_t count, uint64_t elementSize) {
    s.offset = offset;
    s.count = count;
    offset = align(offset + count * elementSize);
  };
  place(header.nodes, nodes.size(), sizeof(SmolNode));
  place(header.parts, parts.size(), sizeof(SmolPart));
  place(header.vertices, vertices.size(), sizeof(SmolVertex));
  place(header.indices, indices.size(), sizeof(uint32_t));
  place(header.edgeVertices, edgeVertices.size() / 3, sizeof(float) * 3);
  place(header.strings, strings.size(), 1);

  float lo[3] = {INFINITY, INFINITY, INFINITY}, hi[3] = {-INFINITY, -INFINITY, -INFINITY};
  for (const SmolNode& n : nodes)
    if (n.parent == SMOL_NONE) unionBounds(lo, hi, n.boundsMin, n.boundsMax);
  std::copy(lo, lo + 3, header.boundsMin);
  std::copy(hi, hi + 3, header.boundsMax);

  uint64_t written = 0;
  auto emit = [&](const SmolSection& s, const void* data, uint64_t bytes) {
    static const char zeros[16] = {};
    if (s.offset > written) writeAll(fd, zeros, s.offset - written);
    if (bytes) writeAll(fd, data, bytes);
    written = s.offset + bytes;
  };
  writeAll(fd, &header, sizeof header);
  written = sizeof header;
  emit(header.nodes, nodes.data(), nodes.size() * sizeof(SmolNode));
  emit(header.parts, parts.data(), parts.size() * sizeof(SmolPart));
  emit(header.vertices, vertices.data(), vertices.size() * sizeof(SmolVertex));
  emit(header.indices, indices.data(), indices.size() * sizeof(uint32_t));
  emit(header.edgeVertices, edgeVertices.data(), edgeVertices.size() * sizeof(float));
  emit(header.strings, strings.data(), strings.size());
}

}  // namespace smol
