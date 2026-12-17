// STL: triangle soup, binary or ASCII, in millimetres by convention. No tree, names only for
// ASCII solids, no colors. Each ASCII `solid` becomes its own part.
#include "builder.h"

#include <cctype>
#include <cstdlib>
#include <cstring>
#include <string>
#include <string_view>
#include <vector>

namespace smol {

namespace {

constexpr size_t kHeader = 84, kRecord = 50;

uint32_t binaryCount(const MappedFile& input) {
  uint32_t n = 0;
  std::memcpy(&n, input.data() + 80, 4);
  return n;
}

bool startsWithSolid(const MappedFile& input) {
  const char* p = input.data();
  size_t i = 0;
  while (i < input.size() && i < 1024 && std::isspace((unsigned char)p[i])) i++;
  return input.size() - i >= 5 && std::strncmp(p + i, "solid", 5) == 0;
}

// Binary STL headers may also start with "solid"; an ASCII file has a facet soon after.
bool looksAscii(const MappedFile& input) {
  if (!startsWithSolid(input)) return false;
  std::string_view head(input.data(), std::min<size_t>(input.size(), 4096));
  return head.find("facet") != std::string_view::npos || head.find("endsolid") != std::string_view::npos;
}

void addSolid(BlobBuilder& b, const std::string& name, const std::vector<float>& positions) {
  const size_t count = positions.size() / 3;
  std::vector<uint32_t> triangles(count);
  for (size_t i = 0; i < count; i++) triangles[i] = (uint32_t)i;
  uint32_t part = b.addMeshPart(name, positions.data(), count, triangles.data(), count / 3, nullptr);
  if (b.parts[part].vertexCount == 0) return;
  uint32_t node = b.pushNode(name, Affine(), SMOL_NONE, 0);
  b.nodes[node].part = part;
  b.commitNode(node);
}

void readBinary(const MappedFile& input, BlobBuilder& b) {
  const uint32_t n = binaryCount(input);
  if (kHeader + (uint64_t)n * kRecord > input.size()) throw ImportError{SMOL_IMPORT_READ_FAILED, "STL file is truncated"};
  std::vector<float> positions((size_t)n * 9);
  for (uint32_t t = 0; t < n; t++)  // each record: normal, 3 vertices, attribute bytes
    std::memcpy(&positions[(size_t)t * 9], input.data() + kHeader + (size_t)t * kRecord + 12, 36);
  addSolid(b, "Mesh", positions);
}

void readAscii(const MappedFile& input, BlobBuilder& b) {
  const char* p = input.data();
  const char* end = p + input.size();
  std::string name;
  std::vector<float> positions, facet;  // facet: the current loop's vertices
  bool inSolid = false;
  auto restOfLine = [&](const char* from) {
    const char* e = (const char*)std::memchr(from, '\n', end - from);
    std::string s(from, e ? e : end);
    while (!s.empty() && std::isspace((unsigned char)s.back())) s.pop_back();
    while (!s.empty() && std::isspace((unsigned char)s.front())) s.erase(s.begin());
    return s;
  };
  while (p < end) {
    while (p < end && std::isspace((unsigned char)*p)) p++;
    const char* word = p;
    while (p < end && !std::isspace((unsigned char)*p)) p++;
    std::string_view w(word, p - word);
    if (w == "vertex") {
      for (int k = 0; k < 3; k++) {
        char* next = nullptr;
        float v = std::strtof(p, &next);
        if (next == p) throw ImportError{SMOL_IMPORT_READ_FAILED, "STL vertex is malformed"};
        facet.push_back(v);
        p = next;
      }
    } else if (w == "endloop") {
      // Triangles, or polygons that some writers emit, as a fan.
      for (size_t k = 2; k < facet.size() / 3; k++) {
        positions.insert(positions.end(), facet.begin(), facet.begin() + 3);
        positions.insert(positions.end(), facet.begin() + (k - 1) * 3, facet.begin() + (k + 1) * 3);
      }
      facet.clear();
    } else if (w == "solid") {
      if (inSolid && !positions.empty()) addSolid(b, name.empty() ? "Mesh" : name, positions);
      positions.clear();
      name = restOfLine(p);
      inSolid = true;
      p = (const char*)std::memchr(p, '\n', end - p);
      if (!p) p = end;
    } else if (w == "endsolid") {
      addSolid(b, name.empty() ? "Mesh" : name, positions);
      positions.clear();
      inSolid = false;
      p = (const char*)std::memchr(p, '\n', end - p);
      if (!p) p = end;
    }
    // facet, normal, outer, loop, endfacet and their numbers need nothing.
  }
  if (!positions.empty()) addSolid(b, name.empty() ? "Mesh" : name, positions);  // no endsolid
}

}  // namespace

bool isStl(const MappedFile& input) {
  if (looksAscii(input)) return true;
  return input.size() >= kHeader && kHeader + (uint64_t)binaryCount(input) * kRecord == input.size();
}

void importStl(const MappedFile& input, BlobBuilder& builder) {
  if (looksAscii(input))
    readAscii(input, builder);
  else
    readBinary(input, builder);
  builder.finish("STL file has no triangles to show");
}

}  // namespace smol
