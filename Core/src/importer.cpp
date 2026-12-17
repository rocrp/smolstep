#include "smolstep/importer.h"

#include "smolstep/blob.h"

#include <BRepBndLib.hxx>
#include <BRepMesh_IncrementalMesh.hxx>
#include <BRep_Tool.hxx>
#include <Bnd_Box.hxx>
#include <IFSelect_ReturnStatus.hxx>
#include <NCollection_IndexedDataMap.hxx>
#include <NCollection_List.hxx>
#include <NCollection_Sequence.hxx>
#include <Poly_PolygonOnTriangulation.hxx>
#include <Poly_Triangulation.hxx>
#include <STEPCAFControl_Reader.hxx>
#include <Standard_Failure.hxx>
#include <TCollection_AsciiString.hxx>
#include <TDF_Label.hxx>
#include <TDF_Tool.hxx>
#include <TDataStd_Name.hxx>
#include <TDocStd_Document.hxx>
#include <TopExp.hxx>
#include <TopExp_Explorer.hxx>
#include <TopTools_ShapeMapHasher.hxx>
#include <TopoDS.hxx>
#include <UnitsMethods_LengthUnit.hxx>
#include <XCAFApp_Application.hxx>
#include <XCAFDoc_DocumentTool.hxx>
#include <XCAFDoc_ShapeTool.hxx>
#include <XCAFPrs.hxx>
#include <XCAFPrs_Style.hxx>

#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <istream>
#include <map>
#include <streambuf>
#include <string>
#include <vector>

namespace {

struct ImportError {
  SmolImportStatus status;
  std::string message;
};

// Read-only std::streambuf over a memory-mapped file.
class MappedBuffer : public std::streambuf {
 public:
  MappedBuffer(char* data, size_t size) { setg(data, data, data + size); }

 protected:
  pos_type seekoff(off_type off, std::ios_base::seekdir dir, std::ios_base::openmode) override {
    char* target = dir == std::ios_base::beg ? eback() + off : dir == std::ios_base::cur ? gptr() + off : egptr() + off;
    if (target < eback() || target > egptr()) return pos_type(off_type(-1));
    setg(eback(), target, egptr());
    return pos_type(target - eback());
  }
  pos_type seekpos(pos_type pos, std::ios_base::openmode which) override {
    return seekoff(off_type(pos), std::ios_base::beg, which);
  }
};

class MappedFile {
 public:
  explicit MappedFile(int fd) {
    struct stat st {};
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode))
      throw ImportError{SMOL_IMPORT_IO_FAILED, "input is not a regular file"};
    size_ = (size_t)st.st_size;
    if (size_ == 0) throw ImportError{SMOL_IMPORT_READ_FAILED, "input file is empty"};
    void* p = mmap(nullptr, size_, PROT_READ, MAP_PRIVATE, fd, 0);
    if (p == MAP_FAILED) throw ImportError{SMOL_IMPORT_IO_FAILED, "cannot map input file"};
    data_ = (char*)p;
  }
  ~MappedFile() { munmap(data_, size_); }
  char* data() const { return data_; }
  size_t size() const { return size_; }

 private:
  char* data_ = nullptr;
  size_t size_ = 0;
};

std::string labelName(const TDF_Label& label) {
  Handle(TDataStd_Name) name;
  if (!label.FindAttribute(TDataStd_Name::GetID(), name)) return {};
  TCollection_AsciiString utf8(name->Get());
  return utf8.ToCString();
}

void storeMatrix(const gp_Trsf& t, float out[16]) {
  // gp_Trsf is a 3x4 affine matrix with rows/columns starting at 1; store column-major 4x4.
  for (int col = 0; col < 4; col++) {
    for (int row = 0; row < 3; row++) out[col * 4 + row] = (float)t.Value(row + 1, col + 1);
    out[col * 4 + 3] = col == 3 ? 1.0f : 0.0f;
  }
}

void unionBounds(float* lo, float* hi, const float* childLo, const float* childHi) {
  for (int k = 0; k < 3; k++) {
    lo[k] = std::min(lo[k], childLo[k]);
    hi[k] = std::max(hi[k], childHi[k]);
  }
}

struct Builder {
  SmolImportOptions options;
  Handle(XCAFDoc_ShapeTool) shapeTool;

  std::vector<SmolNode> nodes;
  std::vector<SmolPart> parts;
  std::vector<SmolVertex> vertices;
  std::vector<uint32_t> indices;
  std::vector<float> edgeVertices;
  std::string strings;
  std::map<std::string, uint32_t> partByEntry;  // XCAF label entry -> part index
  std::vector<gp_Trsf> worldTransforms;         // per node, for bounds

  std::pair<uint32_t, uint32_t> addString(const std::string& s) {
    auto r = std::make_pair((uint32_t)strings.size(), (uint32_t)s.size());
    strings += s;
    return r;
  }

  // Face colors from STEP styles. Styles may sit on the part, a solid, a shell or a face; the
  // most specific one wins, so apply them from the largest shape type down.
  void collectFaceColors(const TDF_Label& label,
                         NCollection_IndexedDataMap<TopoDS_Shape, uint32_t, TopTools_ShapeMapHasher>& faceColors) {
    NCollection_IndexedDataMap<TopoDS_Shape, XCAFPrs_Style, TopTools_ShapeMapHasher> styles;
    XCAFPrs::CollectStyleSettings(label, TopLoc_Location(), styles);
    std::vector<int> order;
    for (int i = 1; i <= styles.Extent(); i++)
      if (styles(i).IsSetColorSurf()) order.push_back(i);
    std::stable_sort(order.begin(), order.end(),
                     [&](int a, int b) { return styles.FindKey(a).ShapeType() < styles.FindKey(b).ShapeType(); });
    for (int i : order) {
      const Quantity_ColorRGBA& rgba = styles(i).GetColorSurfRGBA();
      double r, g, b;
      rgba.GetRGB().Values(r, g, b, Quantity_TOC_sRGB);
      auto byte = [](double v) { return (uint32_t)std::lround(std::clamp(v, 0.0, 1.0) * 255.0); };
      uint32_t packed = byte(r) | byte(g) << 8 | byte(b) << 16 | std::max<uint32_t>(byte(rgba.Alpha()), 1) << 24;
      for (TopExp_Explorer ex(styles.FindKey(i), TopAbs_FACE); ex.More(); ex.Next()) {
        if (faceColors.Contains(ex.Current()))
          faceColors.ChangeFromKey(ex.Current()) = packed;
        else
          faceColors.Add(ex.Current(), packed);
      }
    }
  }

  uint32_t addPart(const TDF_Label& label) {
    TCollection_AsciiString entry;
    TDF_Tool::Entry(label, entry);
    auto found = partByEntry.find(entry.ToCString());
    if (found != partByEntry.end()) return found->second;

    TopoDS_Shape shape = XCAFDoc_ShapeTool::GetShape(label);
    SmolPart part{};
    part.vertexStart = (uint32_t)vertices.size();
    part.indexStart = (uint32_t)indices.size();
    part.edgeVertexStart = (uint32_t)(edgeVertices.size() / 3);
    auto [nameOffset, nameLength] = addString(labelName(label));
    part.nameOffset = nameOffset;
    part.nameLength = nameLength;

    Bnd_Box box;
    if (!shape.IsNull()) BRepBndLib::Add(shape, box);
    if (!shape.IsNull() && !box.IsVoid()) {
      double diag = std::sqrt(box.SquareExtent());
      double linear = std::max(diag * options.relativeDeflection, 0.001);
      BRepMesh_IncrementalMesh mesher(shape, linear, false, options.angularDeflection, true);

      NCollection_IndexedDataMap<TopoDS_Shape, uint32_t, TopTools_ShapeMapHasher> faceColors;
      collectFaceColors(label, faceColors);

      for (TopExp_Explorer ex(shape, TopAbs_FACE); ex.More(); ex.Next()) {
        const TopoDS_Face& face = TopoDS::Face(ex.Current());
        TopLoc_Location loc;
        Handle(Poly_Triangulation) tri = BRep_Tool::Triangulation(face, loc);
        if (tri.IsNull()) continue;
        if (!tri->HasNormals()) tri->ComputeNormals();
        const gp_Trsf trsf = loc.Transformation();
        const bool reversed = face.Orientation() == TopAbs_REVERSED;
        uint32_t color = faceColors.Contains(face) ? faceColors.FindFromKey(face) : 0;
        const uint32_t base = (uint32_t)vertices.size() - part.vertexStart;
        for (int i = 1; i <= tri->NbNodes(); i++) {
          gp_Pnt p = tri->Node(i).Transformed(trsf);
          gp_Dir n = tri->Normal(i).Transformed(trsf);
          if (reversed) n.Reverse();
          SmolVertex v{};
          const float position[3] = {(float)p.X(), (float)p.Y(), (float)p.Z()};
          const float normal[3] = {(float)n.X(), (float)n.Y(), (float)n.Z()};
          std::copy(position, position + 3, v.position);
          std::copy(normal, normal + 3, v.normal);
          std::memcpy(v.color, &color, 4);
          vertices.push_back(v);
        }
        for (int i = 1; i <= tri->NbTriangles(); i++) {
          int a, b, c;
          tri->Triangle(i).Get(a, b, c);
          if (reversed) std::swap(b, c);
          indices.insert(indices.end(), {base + a - 1, base + b - 1, base + c - 1});
        }
      }

      // Feature edges, each once, from the triangulation of one adjacent face.
      NCollection_IndexedDataMap<TopoDS_Shape, NCollection_List<TopoDS_Shape>, TopTools_ShapeMapHasher> edgeFaces;
      TopExp::MapShapesAndAncestors(shape, TopAbs_EDGE, TopAbs_FACE, edgeFaces);
      for (int i = 1; i <= edgeFaces.Extent(); i++) {
        const TopoDS_Edge& edge = TopoDS::Edge(edgeFaces.FindKey(i));
        if (BRep_Tool::Degenerated(edge) || edgeFaces(i).IsEmpty()) continue;
        TopLoc_Location loc;
        Handle(Poly_Triangulation) tri = BRep_Tool::Triangulation(TopoDS::Face(edgeFaces(i).First()), loc);
        if (tri.IsNull()) continue;
        Handle(Poly_PolygonOnTriangulation) poly = BRep_Tool::PolygonOnTriangulation(edge, tri, loc);
        if (poly.IsNull()) continue;
        const gp_Trsf trsf = loc.Transformation();
        const auto& ids = poly->Nodes();
        for (int k = ids.Lower(); k < ids.Upper(); k++) {
          gp_Pnt p0 = tri->Node(ids(k)).Transformed(trsf), p1 = tri->Node(ids(k + 1)).Transformed(trsf);
          edgeVertices.insert(edgeVertices.end(), {(float)p0.X(), (float)p0.Y(), (float)p0.Z(), (float)p1.X(),
                                                   (float)p1.Y(), (float)p1.Z()});
        }
      }
    }

    part.vertexCount = (uint32_t)vertices.size() - part.vertexStart;
    part.indexCount = (uint32_t)indices.size() - part.indexStart;
    part.edgeVertexCount = (uint32_t)(edgeVertices.size() / 3) - part.edgeVertexStart;
    float lo[3] = {INFINITY, INFINITY, INFINITY}, hi[3] = {-INFINITY, -INFINITY, -INFINITY};
    for (uint32_t i = part.vertexStart; i < part.vertexStart + part.vertexCount; i++)
      unionBounds(lo, hi, vertices[i].position, vertices[i].position);
    if (part.vertexCount == 0) std::fill(lo, lo + 3, 0.0f), std::fill(hi, hi + 3, 0.0f);
    std::copy(lo, lo + 3, part.boundsMin);
    std::copy(hi, hi + 3, part.boundsMax);

    uint32_t index = (uint32_t)parts.size();
    parts.push_back(part);
    partByEntry.emplace(entry.ToCString(), index);
    return index;
  }

  // Adds `shapeLabel` (an assembly or part prototype) as a node. `nameLabel` carries the
  // occurrence name, `location` the placement relative to the parent node. Subtrees without
  // geometry are dropped, and an assembly holding a single part becomes that part, so
  // exporters' wrapper products (KiCad components, single-body products) read as one node.
  void addNode(const TDF_Label& shapeLabel, const TDF_Label& nameLabel, const TopLoc_Location& location,
               uint32_t parent, uint32_t depth) {
    SmolNode node{};
    node.parent = parent;
    node.depth = depth;
    node.part = SMOL_NONE;
    std::string name = displayName(nameLabel);
    if (name.empty()) name = displayName(shapeLabel);
    auto [nameOffset, nameLength] = addString(name);
    node.nameOffset = nameOffset;
    node.nameLength = nameLength;
    storeMatrix(location.Transformation(), node.transform);
    gp_Trsf world = parent == SMOL_NONE ? location.Transformation()
                                        : worldTransforms[parent].Multiplied(location.Transformation());

    const uint32_t index = (uint32_t)nodes.size();
    nodes.push_back(node);
    worldTransforms.push_back(world);

    if (XCAFDoc_ShapeTool::IsAssembly(shapeLabel)) {
      NCollection_Sequence<TDF_Label> components;
      XCAFDoc_ShapeTool::GetComponents(shapeLabel, components, false);
      for (const TDF_Label& component : components) {
        TDF_Label referred;
        if (!XCAFDoc_ShapeTool::GetReferredShape(component, referred)) continue;
        addNode(referred, component, XCAFDoc_ShapeTool::GetLocation(component), index, depth + 1);
      }
      const SmolNode& self = nodes[index];
      if (self.childCount == 1 && nodes.size() == index + 2 && nodes[index + 1].part != SMOL_NONE) {
        // Collapse: take over the only child's part and placement.
        gp_Trsf childLocal = worldTransforms[index].Inverted().Multiplied(worldTransforms[index + 1]);
        nodes[index].part = nodes[index + 1].part;
        nodes[index].childCount = 0;
        worldTransforms[index] = worldTransforms[index + 1];
        gp_Trsf local = location.Transformation().Multiplied(childLocal);
        storeMatrix(local, nodes[index].transform);
        nodes.pop_back();
        worldTransforms.pop_back();
      }
    } else {
      uint32_t part = addPart(shapeLabel);
      if (parts[part].vertexCount > 0) nodes[index].part = part;
    }

    if (nodes[index].part == SMOL_NONE && nodes[index].childCount == 0) {
      nodes.pop_back();  // nothing to show below this node; it is the last one pushed
      worldTransforms.pop_back();
      return;
    }
    if (parent != SMOL_NONE) nodes[parent].childCount++;
  }

  // Occurrence or product name; XCAF's generated reference names ("=>[0:1:1:3]") count as none.
  static std::string displayName(const TDF_Label& label) {
    std::string name = labelName(label);
    // "Open CASCADE STEP translator 7.9 1" is what OCCT writes for unnamed products.
    if (name.rfind("=>[", 0) == 0 || name.rfind("Open CASCADE STEP translator", 0) == 0) return {};
    return name;
  }
};

void writeAll(int fd, const void* data, size_t size) {
  const char* p = (const char*)data;
  while (size > 0) {
    ssize_t n = write(fd, p, size);
    if (n <= 0) throw ImportError{SMOL_IMPORT_IO_FAILED, "cannot write output"};
    p += n;
    size -= (size_t)n;
  }
}

void writeBlob(int fd, Builder& b) {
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
  place(header.nodes, b.nodes.size(), sizeof(SmolNode));
  place(header.parts, b.parts.size(), sizeof(SmolPart));
  place(header.vertices, b.vertices.size(), sizeof(SmolVertex));
  place(header.indices, b.indices.size(), sizeof(uint32_t));
  place(header.edgeVertices, b.edgeVertices.size() / 3, sizeof(float) * 3);
  place(header.strings, b.strings.size(), 1);

  float lo[3] = {INFINITY, INFINITY, INFINITY}, hi[3] = {-INFINITY, -INFINITY, -INFINITY};
  for (const SmolNode& n : b.nodes)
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
  emit(header.nodes, b.nodes.data(), b.nodes.size() * sizeof(SmolNode));
  emit(header.parts, b.parts.data(), b.parts.size() * sizeof(SmolPart));
  emit(header.vertices, b.vertices.data(), b.vertices.size() * sizeof(SmolVertex));
  emit(header.indices, b.indices.data(), b.indices.size() * sizeof(uint32_t));
  emit(header.edgeVertices, b.edgeVertices.data(), b.edgeVertices.size() * sizeof(float));
  emit(header.strings, b.strings.data(), b.strings.size());
}

void run(int inFd, int outFd, const SmolImportOptions& options) {
  MappedFile input(inFd);
  MappedBuffer streamBuffer(input.data(), input.size());
  std::istream stream(&streamBuffer);

  Handle(XCAFApp_Application) app = XCAFApp_Application::GetApplication();
  Handle(TDocStd_Document) doc;
  app->NewDocument("BinXCAF", doc);
  XCAFDoc_DocumentTool::SetLengthUnit(doc, 1.0, UnitsMethods_LengthUnit_Millimeter);

  {
    STEPCAFControl_Reader reader;
    reader.SetColorMode(true);
    reader.SetNameMode(true);
    reader.SetLayerMode(false);
    reader.SetPropsMode(false);
    reader.SetMetaMode(false);
    reader.SetProductMetaMode(false);
    reader.SetGDTMode(false);
    reader.SetMatMode(false);
    reader.SetViewMode(false);
    if (reader.ReadStream("input.step", stream) != IFSelect_RetDone)
      throw ImportError{SMOL_IMPORT_READ_FAILED, "not a readable STEP file"};
    if (!reader.Transfer(doc)) throw ImportError{SMOL_IMPORT_TRANSFER_FAILED, "STEP file has no transferable shapes"};
  }

  Builder b;
  b.options = options;
  b.shapeTool = XCAFDoc_DocumentTool::ShapeTool(doc->Main());
  NCollection_Sequence<TDF_Label> roots;
  b.shapeTool->GetFreeShapes(roots);
  for (const TDF_Label& root : roots) b.addNode(root, root, TopLoc_Location(), SMOL_NONE, 0);
  if (b.vertices.empty()) throw ImportError{SMOL_IMPORT_EMPTY, "STEP file has no surfaces to show"};

  // Subtree bounds: leaves from their part, assemblies as the union of their children.
  for (SmolNode& n : b.nodes) {
    std::fill(n.boundsMin, n.boundsMin + 3, INFINITY);
    std::fill(n.boundsMax, n.boundsMax + 3, -INFINITY);
  }
  for (size_t i = b.nodes.size(); i-- > 0;) {
    SmolNode& n = b.nodes[i];
    if (n.part != SMOL_NONE && b.parts[n.part].vertexCount > 0) {
      const SmolPart& part = b.parts[n.part];
      for (int c = 0; c < 8; c++) {
        gp_Pnt p(c & 1 ? part.boundsMax[0] : part.boundsMin[0], c & 2 ? part.boundsMax[1] : part.boundsMin[1],
                 c & 4 ? part.boundsMax[2] : part.boundsMin[2]);
        p.Transform(b.worldTransforms[i]);
        const float xyz[3] = {(float)p.X(), (float)p.Y(), (float)p.Z()};
        unionBounds(n.boundsMin, n.boundsMax, xyz, xyz);
      }
    }
    if (n.parent != SMOL_NONE) unionBounds(b.nodes[n.parent].boundsMin, b.nodes[n.parent].boundsMax, n.boundsMin, n.boundsMax);
  }

  app->Close(doc);
  writeBlob(outFd, b);
}

}  // namespace

extern "C" SmolImportStatus smol_import(int inFd, int outFd, const SmolImportOptions* options, char* error,
                                        size_t errorLength) {
  auto fail = [&](SmolImportStatus status, const std::string& message) {
    if (error && errorLength) std::snprintf(error, errorLength, "%s", message.c_str());
    return status;
  };
  try {
    run(inFd, outFd, options ? *options : SMOL_IMPORT_DEFAULTS);
    return SMOL_IMPORT_OK;
  } catch (const ImportError& e) {
    return fail(e.status, e.message);
  } catch (const Standard_Failure& e) {
    return fail(SMOL_IMPORT_INTERNAL, std::string("OpenCascade: ") + e.what());
  } catch (const std::exception& e) {
    return fail(SMOL_IMPORT_INTERNAL, e.what());
  }
}
