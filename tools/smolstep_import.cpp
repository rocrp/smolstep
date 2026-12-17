// smolstep-import IN.step OUT.smolblob: run the importer and print a summary of the blob.
#include "smolstep/blob.h"
#include "smolstep/importer.h"

#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#include <chrono>
#include <cstdio>
#include <cstring>

int main(int argc, char** argv) {
  if (argc != 3) {
    std::fprintf(stderr, "usage: smolstep-import IN.step OUT.smolblob\n");
    return 2;
  }
  int in = open(argv[1], O_RDONLY);
  if (in < 0) {
    std::perror(argv[1]);
    return 1;
  }
  int out = open(argv[2], O_RDWR | O_CREAT | O_TRUNC, 0644);
  if (out < 0) {
    std::perror(argv[2]);
    return 1;
  }
  char error[512] = {};
  auto t0 = std::chrono::steady_clock::now();
  SmolImportStatus status = smol_import(in, out, &SMOL_IMPORT_DEFAULTS, error, sizeof error);
  double seconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
  if (status != SMOL_IMPORT_OK) {
    std::fprintf(stderr, "import failed (%d): %s\n", status, error);
    return 1;
  }

  struct stat st {};
  fstat(out, &st);
  void* map = mmap(nullptr, (size_t)st.st_size, PROT_READ, MAP_PRIVATE, out, 0);
  const auto* h = (const SmolBlobHeader*)map;
  if (std::memcmp(h->magic, SMOL_BLOB_MAGIC, 8) != 0 || h->version != SMOL_BLOB_VERSION) {
    std::fprintf(stderr, "bad blob header\n");
    return 1;
  }
  const auto* nodes = (const SmolNode*)((const char*)map + h->nodes.offset);
  const char* strings = (const char*)map + h->strings.offset;
  std::printf("import_s %.3f  blob_mib %.1f  nodes %llu  parts %llu  vertices %llu  triangles %llu  edge_segments %llu\n",
              seconds, st.st_size / 1048576.0, h->nodes.count, h->parts.count, h->vertices.count, h->indices.count / 3,
              h->edgeVertices.count / 2);
  const auto* vertices = (const SmolVertex*)((const char*)map + h->vertices.offset);
  uint64_t colored = 0;
  for (uint64_t i = 0; i < h->vertices.count; i++) colored += vertices[i].color[3] != 0;
  std::printf("colored_vertices %llu\n", colored);
  std::printf("bounds_mm [%.2f %.2f %.2f] .. [%.2f %.2f %.2f]\n", h->boundsMin[0], h->boundsMin[1], h->boundsMin[2],
              h->boundsMax[0], h->boundsMax[1], h->boundsMax[2]);
  for (uint64_t i = 0; i < h->nodes.count && i < 200; i++) {
    const SmolNode& n = nodes[i];
    std::printf("%*s%.*s%s  size [%.1f %.1f %.1f]  at [%.1f %.1f %.1f]\n", (int)n.depth * 2, "", (int)n.nameLength,
                strings + n.nameOffset, n.part == SMOL_NONE ? "/" : "", n.boundsMax[0] - n.boundsMin[0],
                n.boundsMax[1] - n.boundsMin[1], n.boundsMax[2] - n.boundsMin[2], n.boundsMin[0], n.boundsMin[1],
                n.boundsMin[2]);
  }
  return 0;
}
