// SmolStep direct-modeling CAD editor backed by OpenCascade 8.0.2.
#include "smolstep/editor.h"

#include "builder.h"

#include <BRepBndLib.hxx>
#include <BRepBuilderAPI_Copy.hxx>
#include <BRepBuilderAPI_GTransform.hxx>
#include <BRepBuilderAPI_MakeEdge.hxx>
#include <BRepBuilderAPI_MakeWire.hxx>
#include <BRepBuilderAPI_Transform.hxx>
#include <BRepFilletAPI_MakeChamfer.hxx>
#include <BRepFilletAPI_MakeFillet.hxx>
#include <BRepGProp.hxx>
#include <BRepMesh_IncrementalMesh.hxx>
#include <BRepOffsetAPI_MakePipe.hxx>
#include <BRepOffsetAPI_MakeThickSolid.hxx>
#include <BRepOffsetAPI_ThruSections.hxx>
#include <BRepPrimAPI_MakeBox.hxx>
#include <BRepPrimAPI_MakeCone.hxx>
#include <BRepPrimAPI_MakeCylinder.hxx>
#include <BRepPrimAPI_MakeHalfSpace.hxx>
#include <BRepPrimAPI_MakePrism.hxx>
#include <BRepPrimAPI_MakeRevol.hxx>
#include <BRepPrimAPI_MakeSphere.hxx>
#include <BRepPrimAPI_MakeTorus.hxx>
#include <GC_MakeArcOfCircle.hxx>
#include <GeomAPI_PointsToBSpline.hxx>
#include <Geom_BSplineCurve.hxx>
#include <TColgp_Array1OfPnt.hxx>
#include <gp_Ax3.hxx>
#include <gp_Circ.hxx>
#include <BRepTools.hxx>
#include <BRep_Builder.hxx>
#include <BRep_Tool.hxx>
#include <BRepAlgoAPI_Common.hxx>
#include <BRepAlgoAPI_Cut.hxx>
#include <BRepAlgoAPI_Fuse.hxx>
#include <BRepBuilderAPI_MakeFace.hxx>
#include <Bnd_Box.hxx>
#include <GProp_GProps.hxx>
#include <Geom_Surface.hxx>
#include <IntCurvesFace_ShapeIntersector.hxx>
#include <IFSelect_ReturnStatus.hxx>
#include <IGESCAFControl_Reader.hxx>
#include <IGESCAFControl_Writer.hxx>
#include <Interface_Static.hxx>
#include <Message.hxx>
#include <Message_PrinterOStream.hxx>
#include <NCollection_IndexedDataMap.hxx>
#include <NCollection_IndexedMap.hxx>
#include <NCollection_List.hxx>
#include <NCollection_Sequence.hxx>
#include <Poly_PolygonOnTriangulation.hxx>
#include <Poly_Triangulation.hxx>
#include <Quantity_ColorRGBA.hxx>
#include <STEPCAFControl_Reader.hxx>
#include <STEPCAFControl_Writer.hxx>
#include <STEPControl_StepModelType.hxx>
#include <Standard_Failure.hxx>
#include <TCollection_AsciiString.hxx>
#include <TCollection_ExtendedString.hxx>
#include <TDF_Label.hxx>
#include <TDataStd_Name.hxx>
#include <TDocStd_Document.hxx>
#include <TopExp.hxx>
#include <TopExp_Explorer.hxx>
#include <TopTools_ShapeMapHasher.hxx>
#include <TopoDS.hxx>
#include <TopoDS_Compound.hxx>
#include <TopoDS_Edge.hxx>
#include <TopoDS_Face.hxx>
#include <TopoDS_Shape.hxx>
#include <UnitsMethods_LengthUnit.hxx>
#include <XCAFApp_Application.hxx>
#include <XCAFDoc_ColorTool.hxx>
#include <XCAFDoc_ColorType.hxx>
#include <XCAFDoc_DocumentTool.hxx>
#include <XCAFDoc_ShapeTool.hxx>
#include <XCAFPrs.hxx>
#include <XCAFPrs_Style.hxx>
#include <gp_Ax1.hxx>
#include <gp_Ax2.hxx>
#include <gp_Dir.hxx>
#include <gp_GTrsf.hxx>
#include <gp_Lin.hxx>
#include <gp_Mat.hxx>
#include <gp_Pln.hxx>
#include <gp_Pnt.hxx>
#include <gp_Trsf.hxx>
#include <gp_Vec.hxx>

#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <cctype>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <functional>
#include <istream>
#include <map>
#include <ostream>
#include <stdexcept>
#include <streambuf>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

namespace smol {
namespace {

constexpr size_t kMaxUndoSteps = 50;
constexpr double kPi = 3.14159265358979323846;

class FdOutBuf : public std::streambuf {
 public:
  explicit FdOutBuf(int fd) : fd_(fd) {}
  ~FdOutBuf() override { flush(); }
  bool ok() const { return ok_; }
  bool flush() {
    if (pos_ == 0) return ok_;
    const char* p = buf_;
    size_t remaining = pos_;
    while (remaining > 0) {
      ssize_t n = ::write(fd_, p, remaining);
      if (n <= 0) {
        ok_ = false;
        pos_ = 0;
        return false;
      }
      p += n;
      remaining -= (size_t)n;
    }
    pos_ = 0;
    return true;
  }

 protected:
  int_type overflow(int_type ch) override {
    if (ch == traits_type::eof()) return flush() ? 0 : traits_type::eof();
    if (pos_ == sizeof(buf_) && !flush()) return traits_type::eof();
    buf_[pos_++] = (char)ch;
    return ch;
  }
  std::streamsize xsputn(const char* s, std::streamsize count) override {
    std::streamsize written = 0;
    while (written < count) {
      if (pos_ == sizeof(buf_) && !flush()) return written;
      size_t space = sizeof(buf_) - pos_;
      size_t chunk = std::min<size_t>(space, (size_t)(count - written));
      std::memcpy(buf_ + pos_, s + written, chunk);
      pos_ += chunk;
      written += (std::streamsize)chunk;
    }
    return written;
  }
  int sync() override { return flush() ? 0 : -1; }

 private:
  int fd_;
  bool ok_ = true;
  size_t pos_ = 0;
  char buf_[65536];
};

class MappedInBuf : public std::streambuf {
 public:
  MappedInBuf(const char* data, size_t size) {
    char* p = const_cast<char*>(data);
    setg(p, p, p + size);
  }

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

Affine trsfToAffine(const gp_Trsf& t) {
  Affine a;
  for (int row = 0; row < 3; row++)
    for (int col = 0; col < 4; col++) a.m[row][col] = t.Value(row + 1, col + 1);
  return a;
}

bool isIgesHeader(const MappedFile& input) {
  const char* p = input.data();
  const char* eol = (const char*)std::memchr(p, '\n', std::min<size_t>(input.size(), 200));
  size_t length = eol ? (size_t)(eol - p) : std::min<size_t>(input.size(), 200);
  if (length > 0 && p[length - 1] == '\r') length--;
  return length >= 80 && length <= 82 && p[72] == 'S' && std::isdigit((unsigned char)p[79]);
}

bool isStepHeader(const MappedFile& input) {
  const char* p = input.data();
  size_t size = input.size();
  size_t i = 0;
  if (size >= 3 && std::memcmp(p, "\xEF\xBB\xBF", 3) == 0) i = 3;
  while (i < size && i < 4096 && (p[i] == ' ' || p[i] == '\t' || p[i] == '\r' || p[i] == '\n')) i++;
  return size - i >= 12 && std::memcmp(p + i, "ISO-10303-21", 12) == 0;
}

std::string labelNameStr(const TDF_Label& label) {
  Handle(TDataStd_Name) name;
  if (!label.FindAttribute(TDataStd_Name::GetID(), name)) return {};
  TCollection_AsciiString utf8(name->Get());
  return utf8.ToCString();
}

std::string displayNameStr(const TDF_Label& label, bool iges) {
  std::string name = labelNameStr(label);
  if (name.rfind("=>[", 0) == 0 || name.rfind("Open CASCADE STEP translator", 0) == 0) return {};
  if (iges) {
    size_t space = name.rfind(' ');
    if (space != std::string::npos && space + 1 < name.size() &&
        name.find_first_not_of("0123456789", space + 1) == std::string::npos) {
      return {};
    }
  }
  return name;
}

Quantity_ColorRGBA unpackColorRGBA(uint32_t packed) {
  double r = (packed & 0xFFu) / 255.0;
  double g = ((packed >> 8) & 0xFFu) / 255.0;
  double b = ((packed >> 16) & 0xFFu) / 255.0;
  double a = ((packed >> 24) & 0xFFu) / 255.0;
  return Quantity_ColorRGBA(Quantity_Color(r, g, b, Quantity_TOC_sRGB), (float)a);
}

struct SessionNode {
  int32_t parent = -1;
  uint32_t depth = 0;
  std::string name;
  gp_Trsf local;          // relative to parent
  TopoDS_Shape shape;     // null for pure assemblies
  uint32_t color = 0;     // packed sRGB RGBA; alpha 0 means unset / use faceColors
  std::vector<std::pair<TopoDS_Shape, uint32_t>> faceColors;
  uint64_t version = 1;   // bumped whenever shape or faceColors/color change
};

struct CachedPart {
  std::vector<SmolVertex> vertices;
  std::vector<uint32_t> indices;
  std::vector<float> edgeVertices;
  float boundsMin[3] = {0, 0, 0};
  float boundsMax[3] = {0, 0, 0};
};

struct MeshCacheKey {
  const TopoDS_TShape* tshape;
  uint32_t color;
  uint64_t version;
  double relDefl;
  double angDefl;
  bool operator==(const MeshCacheKey& o) const {
    return tshape == o.tshape && color == o.color && version == o.version && relDefl == o.relDefl &&
           angDefl == o.angDefl;
  }
};

struct MeshCacheKeyHash {
  size_t operator()(const MeshCacheKey& k) const {
    uint64_t h = 1469598103934665603ull;
    auto mix = [&](uint64_t v) { h = (h ^ v) * 1099511628211ull; };
    mix((uint64_t)(uintptr_t)k.tshape);
    mix(k.color);
    mix(k.version);
    uint64_t d1 = 0, d2 = 0;
    std::memcpy(&d1, &k.relDefl, 8);
    std::memcpy(&d2, &k.angDefl, 8);
    mix(d1);
    mix(d2);
    return (size_t)h;
  }
};

CachedPart meshShapeToCache(const SessionNode& node, const SmolImportOptions& options) {
  CachedPart out;
  const TopoDS_Shape& shape = node.shape;
  if (shape.IsNull()) return out;

  Bnd_Box box;
  BRepBndLib::Add(shape, box);
  if (box.IsVoid()) return out;

  // Build face color lookup
  NCollection_IndexedDataMap<TopoDS_Shape, uint32_t, TopTools_ShapeMapHasher> faceColorMap;
  if (node.color == 0) {
    for (const auto& [f, c] : node.faceColors) {
      if (faceColorMap.Contains(f))
        faceColorMap.ChangeFromKey(f) = c;
      else
        faceColorMap.Add(f, c);
    }
  }

  double diag = std::sqrt(box.SquareExtent());
  double linear = std::max(diag * options.relativeDeflection, 0.001);
  BRepMesh_IncrementalMesh mesher(shape, linear, false, options.angularDeflection, true);

  for (TopExp_Explorer ex(shape, TopAbs_FACE); ex.More(); ex.Next()) {
    const TopoDS_Face& face = TopoDS::Face(ex.Current());
    TopLoc_Location loc;
    Handle(Poly_Triangulation) tri = BRep_Tool::Triangulation(face, loc);
    if (tri.IsNull()) continue;
    if (!tri->HasNormals()) tri->ComputeNormals();
    const gp_Trsf trsf = loc.Transformation();
    const bool reversed = face.Orientation() == TopAbs_REVERSED;
    uint32_t color = node.color != 0 ? node.color : (faceColorMap.Contains(face) ? faceColorMap.FindFromKey(face) : 0);
    const uint32_t base = (uint32_t)out.vertices.size();
    for (int i = 1; i <= tri->NbNodes(); i++) {
      gp_Pnt p = tri->Node(i).Transformed(trsf);
      gp_Dir n = tri->Normal(i).Transformed(trsf);
      if (reversed) n.Reverse();
      SmolVertex v{};
      v.position[0] = (float)p.X();
      v.position[1] = (float)p.Y();
      v.position[2] = (float)p.Z();
      v.normal[0] = (float)n.X();
      v.normal[1] = (float)n.Y();
      v.normal[2] = (float)n.Z();
      std::memcpy(v.color, &color, 4);
      out.vertices.push_back(v);
    }
    for (int i = 1; i <= tri->NbTriangles(); i++) {
      int a, bb, c;
      tri->Triangle(i).Get(a, bb, c);
      if (reversed) std::swap(bb, c);
      out.indices.push_back(base + a - 1);
      out.indices.push_back(base + bb - 1);
      out.indices.push_back(base + c - 1);
    }
  }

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
      out.edgeVertices.push_back((float)p0.X());
      out.edgeVertices.push_back((float)p0.Y());
      out.edgeVertices.push_back((float)p0.Z());
      out.edgeVertices.push_back((float)p1.X());
      out.edgeVertices.push_back((float)p1.Y());
      out.edgeVertices.push_back((float)p1.Z());
    }
  }

  if (!out.vertices.empty()) {
    float lo[3] = {INFINITY, INFINITY, INFINITY}, hi[3] = {-INFINITY, -INFINITY, -INFINITY};
    for (const SmolVertex& v : out.vertices) {
      for (int k = 0; k < 3; k++) {
        lo[k] = std::min(lo[k], v.position[k]);
        hi[k] = std::max(hi[k], v.position[k]);
      }
    }
    std::copy(lo, lo + 3, out.boundsMin);
    std::copy(hi, hi + 3, out.boundsMax);
  }
  return out;
}

void writeError(char* error, size_t errorLength, const std::string& msg) {
  if (error && errorLength) std::snprintf(error, errorLength, "%s", msg.c_str());
}

void writeAllFd(int fd, const void* data, size_t size) {
  const char* p = (const char*)data;
  while (size > 0) {
    ssize_t n = ::write(fd, p, size);
    if (n <= 0) throw std::runtime_error("cannot write output file");
    p += n;
    size -= (size_t)n;
  }
}

void writeEmptyBlob(int outFd) {
  SmolBlobHeader header{};
  std::memcpy(header.magic, SMOL_BLOB_MAGIC, 8);
  header.version = SMOL_BLOB_VERSION;
  uint64_t offset = (sizeof(SmolBlobHeader) + 15) & ~uint64_t(15);
  header.nodes.offset = offset;
  header.parts.offset = offset;
  header.vertices.offset = offset;
  header.indices.offset = offset;
  header.edgeVertices.offset = offset;
  header.strings.offset = offset;
  writeAllFd(outFd, &header, sizeof header);
  if (offset > sizeof header) {
    static const char zeros[16] = {};
    writeAllFd(outFd, zeros, offset - sizeof header);
  }
}

}  // namespace
}  // namespace smol

struct SmolSession {
  std::vector<smol::SessionNode> nodes;
  std::vector<std::vector<smol::SessionNode>> undoStack;
  std::vector<std::vector<smol::SessionNode>> redoStack;
  std::unordered_map<smol::MeshCacheKey, smol::CachedPart, smol::MeshCacheKeyHash> meshCache;
  bool dirty = false;
  uint64_t nextVersion = 2;

  void pushUndo() {
    undoStack.push_back(nodes);
    if (undoStack.size() > smol::kMaxUndoSteps) undoStack.erase(undoStack.begin());
    redoStack.clear();
    dirty = true;
  }

  gp_Trsf worldTrsf(uint32_t nodeId) const {
    if (nodeId >= nodes.size()) return gp_Trsf();
    std::vector<gp_Trsf> chain;
    int32_t cur = (int32_t)nodeId;
    while (cur >= 0 && (size_t)cur < nodes.size()) {
      chain.push_back(nodes[cur].local);
      cur = nodes[cur].parent;
    }
    gp_Trsf result;
    for (size_t i = chain.size(); i-- > 0;) result.Multiply(chain[i]);
    return result;
  }

  // Returns the shape baked into world coordinates.
  TopoDS_Shape worldShape(uint32_t nodeId) const {
    const auto& node = nodes[nodeId];
    if (node.shape.IsNull()) return {};
    gp_Trsf w = worldTrsf(nodeId);
    if (w.Form() == gp_Identity) return node.shape;
    BRepBuilderAPI_Transform xform(node.shape, w, Standard_True);
    return xform.Shape();
  }

  // Returns inverse of the parent's world transform, or identity for root nodes.
  gp_Trsf parentWorldInv(uint32_t nodeId) const {
    if (nodeId >= nodes.size() || nodes[nodeId].parent < 0) return gp_Trsf();
    gp_Trsf pw = worldTrsf((uint32_t)nodes[nodeId].parent);
    if (pw.Form() == gp_Identity) return gp_Trsf();
    return pw.Inverted();
  }

  // Ensures the shape of a node is in world coordinates with identity world transform.
  void bakeNodeToWorld(uint32_t nodeId) {
    if (nodeId >= nodes.size()) return;
    gp_Trsf w = worldTrsf(nodeId);
    if (w.Form() != gp_Identity && !nodes[nodeId].shape.IsNull()) {
      BRepBuilderAPI_Transform xform(nodes[nodeId].shape, w, Standard_True);
      nodes[nodeId].shape = xform.Shape();
      nodes[nodeId].local = parentWorldInv(nodeId);
      nodes[nodeId].faceColors.clear();
      nodes[nodeId].version = nextVersion++;
    }
  }

  // Removes a node and all its descendants, remapping parent indices.
  void removeSubtree(uint32_t nodeId) {
    if (nodeId >= nodes.size()) return;
    std::vector<bool> drop(nodes.size(), false);
    drop[nodeId] = true;
    for (size_t i = 0; i < nodes.size(); i++) {
      if (nodes[i].parent >= 0 && drop[nodes[i].parent]) drop[i] = true;
    }
    std::vector<int32_t> remap(nodes.size(), -1);
    std::vector<smol::SessionNode> kept;
    kept.reserve(nodes.size());
    for (size_t i = 0; i < nodes.size(); i++) {
      if (drop[i]) continue;
      remap[i] = (int32_t)kept.size();
      smol::SessionNode n = std::move(nodes[i]);
      if (n.parent >= 0) n.parent = remap[n.parent];
      kept.push_back(std::move(n));
    }
    nodes = std::move(kept);
  }

  // Build an XCAF document from the session for STEP/IGES export.
  Handle(TDocStd_Document) toXcafDocument() const {
    Handle(XCAFApp_Application) app = XCAFApp_Application::GetApplication();
    Handle(TDocStd_Document) doc;
    app->NewDocument("BinXCAF", doc);
    XCAFDoc_DocumentTool::SetLengthUnit(doc, 1.0, UnitsMethods_LengthUnit_Millimeter);
    Handle(XCAFDoc_ShapeTool) shapeTool = XCAFDoc_DocumentTool::ShapeTool(doc->Main());
    Handle(XCAFDoc_ColorTool) colorTool = XCAFDoc_DocumentTool::ColorTool(doc->Main());

    // Emit each body node with its world transform (flat reliable STEP export preserving names & colors).
    for (size_t i = 0; i < nodes.size(); i++) {
      const auto& n = nodes[i];
      if (n.shape.IsNull()) continue;
      gp_Trsf w = worldTrsf((uint32_t)i);
      TopoDS_Shape s = n.shape;
      if (w.Form() != gp_Identity) {
        s = BRepBuilderAPI_Transform(s, w, Standard_True).Shape();
      }
      TDF_Label label = shapeTool->AddShape(s, Standard_False);
      if (!n.name.empty()) TDataStd_Name::Set(label, TCollection_ExtendedString(n.name.c_str(), Standard_True));
      if (n.color != 0) {
        colorTool->SetColor(label, smol::unpackColorRGBA(n.color), XCAFDoc_ColorSurf);
      } else {
        for (const auto& [face, col] : n.faceColors) {
          TDF_Label sub;
          if (shapeTool->AddSubShape(label, face, sub)) {
            colorTool->SetColor(sub, smol::unpackColorRGBA(col), XCAFDoc_ColorSurf);
          }
        }
      }
    }
    shapeTool->UpdateAssemblies();
    return doc;
  }

  void importFromXcaf(const Handle(TDocStd_Document)& doc, bool iges) {
    nodes.clear();
    meshCache.clear();
    undoStack.clear();
    redoStack.clear();
    dirty = false;

    Handle(XCAFDoc_ShapeTool) shapeTool = XCAFDoc_DocumentTool::ShapeTool(doc->Main());

    auto collectColors = [](const TDF_Label& label, std::vector<std::pair<TopoDS_Shape, uint32_t>>& out) {
      NCollection_IndexedDataMap<TopoDS_Shape, XCAFPrs_Style, TopTools_ShapeMapHasher> styles;
      XCAFPrs::CollectStyleSettings(label, TopLoc_Location(), styles);
      std::vector<int> order;
      for (int i = 1; i <= styles.Extent(); i++)
        if (styles(i).IsSetColorSurf()) order.push_back(i);
      std::stable_sort(order.begin(), order.end(),
                       [&](int a, int b) { return styles.FindKey(a).ShapeType() < styles.FindKey(b).ShapeType(); });
      NCollection_IndexedDataMap<TopoDS_Shape, uint32_t, TopTools_ShapeMapHasher> faceColors;
      for (int i : order) {
        const Quantity_ColorRGBA& rgba = styles(i).GetColorSurfRGBA();
        double r, g, bl;
        rgba.GetRGB().Values(r, g, bl, Quantity_TOC_sRGB);
        uint32_t packed = smol::packColor(r, g, bl, rgba.Alpha());
        for (TopExp_Explorer ex(styles.FindKey(i), TopAbs_FACE); ex.More(); ex.Next()) {
          if (faceColors.Contains(ex.Current()))
            faceColors.ChangeFromKey(ex.Current()) = packed;
          else
            faceColors.Add(ex.Current(), packed);
        }
      }
      out.reserve(faceColors.Extent());
      for (int i = 1; i <= faceColors.Extent(); i++) out.emplace_back(faceColors.FindKey(i), faceColors(i));
    };

    std::function<void(const TDF_Label&, const TDF_Label&, const TopLoc_Location&, int32_t, uint32_t)> addNode;
    addNode = [&](const TDF_Label& shapeLabel, const TDF_Label& nameLabel, const TopLoc_Location& location,
                  int32_t parent, uint32_t depth) {
      std::string name = smol::displayNameStr(nameLabel, iges);
      if (name.empty()) name = smol::displayNameStr(shapeLabel, iges);

      smol::SessionNode node;
      node.parent = parent;
      node.depth = depth;
      node.name = name;
      node.local = location.Transformation();
      node.version = nextVersion++;

      int32_t myIndex = (int32_t)nodes.size();
      nodes.push_back(node);

      if (XCAFDoc_ShapeTool::IsAssembly(shapeLabel)) {
        NCollection_Sequence<TDF_Label> components;
        XCAFDoc_ShapeTool::GetComponents(shapeLabel, components, false);
        for (const TDF_Label& component : components) {
          TDF_Label referred;
          if (!XCAFDoc_ShapeTool::GetReferredShape(component, referred)) continue;
          addNode(referred, component, XCAFDoc_ShapeTool::GetLocation(component), myIndex, depth + 1);
        }
      } else {
        TopoDS_Shape shape = XCAFDoc_ShapeTool::GetShape(shapeLabel);
        if (!shape.IsNull()) {
          nodes[myIndex].shape = shape;
          collectColors(shapeLabel, nodes[myIndex].faceColors);
        }
      }
    };

    NCollection_Sequence<TDF_Label> roots;
    shapeTool->GetFreeShapes(roots);
    for (const TDF_Label& root : roots) addNode(root, root, TopLoc_Location(), -1, 0);
  }
};

namespace {

template <typename Fn>
SmolEditStatus runCatching(char* error, size_t errorLength, Fn&& fn) {
  try {
    return fn();
  } catch (const smol::ImportError& e) {
    smol::writeError(error, errorLength, e.message);
    return SMOL_EDIT_FAILED;
  } catch (const Standard_Failure& e) {
    smol::writeError(error, errorLength, std::string("OpenCascade: ") + e.what());
    return SMOL_EDIT_INTERNAL;
  } catch (const std::exception& e) {
    smol::writeError(error, errorLength, e.what());
    return SMOL_EDIT_INTERNAL;
  }
}

void writeStlFromSession(SmolSession* session, int outFd, bool ascii, const SmolImportOptions& options) {
  smol::FdOutBuf outBuf(outFd);
  std::ostream os(&outBuf);
  if (ascii) os << "solid SmolStep\n";

  uint32_t totalTris = 0;
  std::vector<std::array<float, 12>> binTris;

  for (size_t i = 0; i < session->nodes.size(); i++) {
    const auto& n = session->nodes[i];
    if (n.shape.IsNull()) continue;
    smol::MeshCacheKey key{n.shape.TShape().get(), n.color, n.version, options.relativeDeflection,
                           options.angularDeflection};
    auto it = session->meshCache.find(key);
    if (it == session->meshCache.end()) {
      it = session->meshCache.emplace(key, smol::meshShapeToCache(n, options)).first;
    }
    const auto& mesh = it->second;
    gp_Trsf w = session->worldTrsf((uint32_t)i);
    for (size_t t = 0; t + 2 < mesh.indices.size(); t += 3) {
      auto pt = [&](uint32_t idx) -> gp_Pnt {
        const auto& v = mesh.vertices[idx];
        return gp_Pnt(v.position[0], v.position[1], v.position[2]).Transformed(w);
      };
      gp_Pnt a = pt(mesh.indices[t]), b = pt(mesh.indices[t + 1]), c = pt(mesh.indices[t + 2]);
      gp_Vec norm = gp_Vec(a, b).Crossed(gp_Vec(a, c));
      if (norm.Magnitude() > 1e-12) norm.Normalize();
      if (ascii) {
        os << "  facet normal " << norm.X() << " " << norm.Y() << " " << norm.Z() << "\n"
           << "    outer loop\n"
           << "      vertex " << a.X() << " " << a.Y() << " " << a.Z() << "\n"
           << "      vertex " << b.X() << " " << b.Y() << " " << b.Z() << "\n"
           << "      vertex " << c.X() << " " << c.Y() << " " << c.Z() << "\n"
           << "    endloop\n  endfacet\n";
      } else {
        binTris.push_back({(float)norm.X(), (float)norm.Y(), (float)norm.Z(), (float)a.X(), (float)a.Y(), (float)a.Z(),
                           (float)b.X(), (float)b.Y(), (float)b.Z(), (float)c.X(), (float)c.Y(), (float)c.Z()});
      }
      totalTris++;
    }
  }

  if (ascii) {
    os << "endsolid SmolStep\n";
    outBuf.flush();
    if (!outBuf.ok()) throw std::runtime_error("failed to write ASCII STL");
  } else {
    char header[80] = {};
    std::snprintf(header, sizeof header, "SmolStep binary STL");
    smol::writeAllFd(outFd, header, 80);
    smol::writeAllFd(outFd, &totalTris, 4);
    const uint16_t attr = 0;
    for (const auto& tri : binTris) {
      smol::writeAllFd(outFd, tri.data(), 48);
      smol::writeAllFd(outFd, &attr, 2);
    }
  }
}

}  // namespace

// MARK: - C API

extern "C" {

SmolSession* smol_session_create(void) { return new SmolSession(); }

void smol_session_destroy(SmolSession* session) { delete session; }

SmolEditStatus smol_session_new(SmolSession* session) {
  if (!session) return SMOL_EDIT_INVALID_ARG;
  session->nodes.clear();
  session->undoStack.clear();
  session->redoStack.clear();
  session->meshCache.clear();
  session->dirty = false;
  return SMOL_EDIT_OK;
}

SmolEditStatus smol_session_open(SmolSession* session, int inFd, const SmolImportOptions* /*options*/, char* error,
                                 size_t errorLength) {
  if (!session || inFd < 0) return SMOL_EDIT_INVALID_ARG;
  return runCatching(error, errorLength, [&]() -> SmolEditStatus {
    smol::MappedFile input(inFd);
    Handle(XCAFApp_Application) app = XCAFApp_Application::GetApplication();
    Handle(TDocStd_Document) doc;
    app->NewDocument("BinXCAF", doc);
    XCAFDoc_DocumentTool::SetLengthUnit(doc, 1.0, UnitsMethods_LengthUnit_Millimeter);
    Message::DefaultMessenger()->RemovePrinters(STANDARD_TYPE(Message_PrinterOStream));

    bool iges = false;
    if (smol::isStepHeader(input)) {
      smol::MappedInBuf buf(input.data(), input.size());
      std::istream is(&buf);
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
      if (reader.ReadStream("input.step", is) != IFSelect_RetDone) {
        smol::writeError(error, errorLength, "not a readable STEP file");
        return SMOL_EDIT_FAILED;
      }
      if (!reader.Transfer(doc)) {
        smol::writeError(error, errorLength, "STEP file has no transferable shapes");
        return SMOL_EDIT_FAILED;
      }
    } else if (smol::isIgesHeader(input)) {
      iges = true;
      IGESCAFControl_Reader reader;
      reader.SetColorMode(true);
      reader.SetNameMode(true);
      reader.SetLayerMode(false);
      std::string path = "/dev/fd/" + std::to_string(inFd);
      if (reader.ReadFile(path.c_str()) != IFSelect_RetDone) {
        smol::writeError(error, errorLength, "not a readable IGES file");
        return SMOL_EDIT_FAILED;
      }
      if (!reader.Transfer(doc)) {
        smol::writeError(error, errorLength, "IGES file has no transferable shapes");
        return SMOL_EDIT_FAILED;
      }
    } else {
      app->Close(doc);
      smol::writeError(error, errorLength, "editing supports STEP and IGES files");
      return SMOL_EDIT_FAILED;
    }

    session->importFromXcaf(doc, iges);
    app->Close(doc);
    return SMOL_EDIT_OK;
  });
}

SmolEditStatus smol_session_export_blob(SmolSession* session, int outFd, const SmolImportOptions* options, char* error,
                                        size_t errorLength) {
  if (!session || outFd < 0) return SMOL_EDIT_INVALID_ARG;
  const SmolImportOptions opts = options ? *options : SMOL_IMPORT_DEFAULTS;
  return runCatching(error, errorLength, [&]() -> SmolEditStatus {
    if (session->nodes.empty()) {
      smol::writeEmptyBlob(outFd);
      return SMOL_EDIT_OK;
    }

    smol::BlobBuilder b;
    std::unordered_map<smol::MeshCacheKey, uint32_t, smol::MeshCacheKeyHash> emittedParts;

    for (size_t i = 0; i < session->nodes.size(); i++) {
      const auto& n = session->nodes[i];
      uint32_t parent = n.parent < 0 ? SMOL_NONE : (uint32_t)n.parent;
      uint32_t nodeIdx = b.pushNode(n.name, smol::trsfToAffine(n.local), parent, n.depth);

      if (!n.shape.IsNull()) {
        smol::MeshCacheKey key{n.shape.TShape().get(), n.color, n.version, opts.relativeDeflection,
                               opts.angularDeflection};
        auto pit = emittedParts.find(key);
        if (pit != emittedParts.end()) {
          b.nodes[nodeIdx].part = pit->second;
        } else {
          auto cit = session->meshCache.find(key);
          if (cit == session->meshCache.end()) {
            cit = session->meshCache.emplace(key, smol::meshShapeToCache(n, opts)).first;
          }
          const auto& cached = cit->second;
          if (!cached.vertices.empty()) {
            SmolPart part = b.beginPart(n.name);
            b.vertices.insert(b.vertices.end(), cached.vertices.begin(), cached.vertices.end());
            b.indices.insert(b.indices.end(), cached.indices.begin(), cached.indices.end());
            b.edgeVertices.insert(b.edgeVertices.end(), cached.edgeVertices.begin(), cached.edgeVertices.end());
            uint32_t partIdx = b.finishPart(part);
            emittedParts.emplace(key, partIdx);
            b.nodes[nodeIdx].part = partIdx;
          }
        }
      }
      b.commitNode(nodeIdx);
    }

    if (b.vertices.empty()) {
      smol::writeEmptyBlob(outFd);
      return SMOL_EDIT_OK;
    }
    b.finish("document has no geometry");
    b.write(outFd);
    return SMOL_EDIT_OK;
  });
}

SmolEditStatus smol_session_export_step(SmolSession* session, int outFd, char* error, size_t errorLength) {
  if (!session || outFd < 0) return SMOL_EDIT_INVALID_ARG;
  return runCatching(error, errorLength, [&]() -> SmolEditStatus {
    Handle(TDocStd_Document) doc = session->toXcafDocument();
    Handle(XCAFApp_Application) app = XCAFApp_Application::GetApplication();
    Interface_Static::SetCVal("write.step.unit", "MM");
    STEPCAFControl_Writer writer;
    writer.SetColorMode(true);
    writer.SetNameMode(true);
    writer.SetLayerMode(false);
    if (!writer.Transfer(doc, STEPControl_AsIs)) {
      app->Close(doc);
      smol::writeError(error, errorLength, "failed to transfer shapes for STEP export");
      return SMOL_EDIT_FAILED;
    }
    smol::FdOutBuf outBuf(outFd);
    std::ostream os(&outBuf);
    IFSelect_ReturnStatus status = writer.WriteStream(os);
    outBuf.flush();
    app->Close(doc);
    if (status != IFSelect_RetDone || !outBuf.ok()) {
      smol::writeError(error, errorLength, "failed to write STEP output");
      return SMOL_EDIT_IO_FAILED;
    }
    return SMOL_EDIT_OK;
  });
}

SmolEditStatus smol_session_export_iges(SmolSession* session, int outFd, char* error, size_t errorLength) {
  if (!session || outFd < 0) return SMOL_EDIT_INVALID_ARG;
  return runCatching(error, errorLength, [&]() -> SmolEditStatus {
    Handle(TDocStd_Document) doc = session->toXcafDocument();
    Handle(XCAFApp_Application) app = XCAFApp_Application::GetApplication();
    IGESCAFControl_Writer writer;
    writer.SetColorMode(true);
    writer.SetNameMode(true);
    writer.SetLayerMode(false);
    if (!writer.Transfer(doc)) {
      app->Close(doc);
      smol::writeError(error, errorLength, "failed to transfer shapes for IGES export");
      return SMOL_EDIT_FAILED;
    }
    std::string path = "/dev/fd/" + std::to_string(outFd);
    bool ok = writer.Write(path.c_str());
    app->Close(doc);
    if (!ok) {
      smol::writeError(error, errorLength, "failed to write IGES output");
      return SMOL_EDIT_IO_FAILED;
    }
    return SMOL_EDIT_OK;
  });
}

SmolEditStatus smol_session_export_stl(SmolSession* session, int outFd, int ascii, const SmolImportOptions* options,
                                       char* error, size_t errorLength) {
  if (!session || outFd < 0) return SMOL_EDIT_INVALID_ARG;
  const SmolImportOptions opts = options ? *options : SMOL_IMPORT_DEFAULTS;
  return runCatching(error, errorLength, [&]() -> SmolEditStatus {
    writeStlFromSession(session, outFd, ascii != 0, opts);
    return SMOL_EDIT_OK;
  });
}

uint32_t smol_session_node_count(const SmolSession* session) {
  return session ? (uint32_t)session->nodes.size() : 0;
}

int smol_session_can_undo(const SmolSession* session) {
  return (session && !session->undoStack.empty()) ? 1 : 0;
}

int smol_session_can_redo(const SmolSession* session) {
  return (session && !session->redoStack.empty()) ? 1 : 0;
}

int smol_session_is_dirty(const SmolSession* session) { return (session && session->dirty) ? 1 : 0; }

void smol_session_mark_saved(SmolSession* session) {
  if (session) session->dirty = false;
}

SmolEditStatus smol_session_undo(SmolSession* session, char* error, size_t errorLength) {
  if (!session) return SMOL_EDIT_INVALID_ARG;
  if (session->undoStack.empty()) {
    smol::writeError(error, errorLength, "nothing to undo");
    return SMOL_EDIT_FAILED;
  }
  session->redoStack.push_back(std::move(session->nodes));
  session->nodes = std::move(session->undoStack.back());
  session->undoStack.pop_back();
  session->dirty = true;
  return SMOL_EDIT_OK;
}

SmolEditStatus smol_session_redo(SmolSession* session, char* error, size_t errorLength) {
  if (!session) return SMOL_EDIT_INVALID_ARG;
  if (session->redoStack.empty()) {
    smol::writeError(error, errorLength, "nothing to redo");
    return SMOL_EDIT_FAILED;
  }
  session->undoStack.push_back(std::move(session->nodes));
  session->nodes = std::move(session->redoStack.back());
  session->redoStack.pop_back();
  session->dirty = true;
  return SMOL_EDIT_OK;
}

SmolEditStatus smol_session_add_primitive(SmolSession* session, SmolPrimitiveKind kind, const char* name,
                                          const double params[4], const double origin[3], uint32_t* outNodeId,
                                          char* error, size_t errorLength) {
  if (!session || !params) return SMOL_EDIT_INVALID_ARG;
  return runCatching(error, errorLength, [&]() -> SmolEditStatus {
    double ox = origin ? origin[0] : 0.0;
    double oy = origin ? origin[1] : 0.0;
    double oz = origin ? origin[2] : 0.0;
    TopoDS_Shape shape;
    std::string defaultName;

    switch (kind) {
      case SMOL_PRIM_BOX: {
        double w = params[0], d = params[1], h = params[2];
        if (w <= 0 || d <= 0 || h <= 0) {
          smol::writeError(error, errorLength, "box dimensions must be positive");
          return SMOL_EDIT_INVALID_ARG;
        }
        bool centered = params[3] != 0.0;
        gp_Pnt p0 = centered ? gp_Pnt(-w / 2, -d / 2, -h / 2) : gp_Pnt(0, 0, 0);
        shape = BRepPrimAPI_MakeBox(p0, w, d, h).Shape();
        defaultName = "Box";
        break;
      }
      case SMOL_PRIM_CYLINDER: {
        double r = params[0], h = params[1];
        if (r <= 0 || h <= 0) {
          smol::writeError(error, errorLength, "cylinder radius and height must be positive");
          return SMOL_EDIT_INVALID_ARG;
        }
        shape = BRepPrimAPI_MakeCylinder(r, h).Shape();
        defaultName = "Cylinder";
        break;
      }
      case SMOL_PRIM_SPHERE: {
        double r = params[0];
        if (r <= 0) {
          smol::writeError(error, errorLength, "sphere radius must be positive");
          return SMOL_EDIT_INVALID_ARG;
        }
        shape = BRepPrimAPI_MakeSphere(r).Shape();
        defaultName = "Sphere";
        break;
      }
      case SMOL_PRIM_CONE: {
        double r1 = params[0], r2 = params[1], h = params[2];
        if (r1 < 0 || r2 < 0 || (r1 == 0 && r2 == 0) || h <= 0) {
          smol::writeError(error, errorLength, "cone radii and height are invalid");
          return SMOL_EDIT_INVALID_ARG;
        }
        shape = BRepPrimAPI_MakeCone(r1, r2, h).Shape();
        defaultName = "Cone";
        break;
      }
      case SMOL_PRIM_TORUS: {
        double rMajor = params[0], rMinor = params[1];
        if (rMajor <= 0 || rMinor <= 0 || rMinor >= rMajor) {
          smol::writeError(error, errorLength, "torus radii must satisfy 0 < minor < major");
          return SMOL_EDIT_INVALID_ARG;
        }
        shape = BRepPrimAPI_MakeTorus(rMajor, rMinor).Shape();
        defaultName = "Torus";
        break;
      }
      default:
        smol::writeError(error, errorLength, "unknown primitive kind");
        return SMOL_EDIT_INVALID_ARG;
    }

    session->pushUndo();
    smol::SessionNode node;
    node.parent = -1;
    node.depth = 0;
    node.name = (name && name[0]) ? name : defaultName + " " + std::to_string(session->nodes.size() + 1);
    node.shape = shape;
    if (ox != 0.0 || oy != 0.0 || oz != 0.0) node.local.SetTranslation(gp_Vec(ox, oy, oz));
    node.version = session->nextVersion++;
    uint32_t id = (uint32_t)session->nodes.size();
    session->nodes.push_back(std::move(node));
    if (outNodeId) *outNodeId = id;
    return SMOL_EDIT_OK;
  });
}

SmolEditStatus smol_session_translate(SmolSession* session, uint32_t nodeId, double dx, double dy, double dz,
                                      char* error, size_t errorLength) {
  if (!session) return SMOL_EDIT_INVALID_ARG;
  if (nodeId >= session->nodes.size()) {
    smol::writeError(error, errorLength, "node not found");
    return SMOL_EDIT_NOT_FOUND;
  }
  session->pushUndo();
  gp_Trsf t;
  t.SetTranslation(gp_Vec(dx, dy, dz));
  // Pre-multiply in parent frame so world-space translation matches expectation for root nodes.
  t.Multiply(session->nodes[nodeId].local);
  session->nodes[nodeId].local = t;
  return SMOL_EDIT_OK;
}

SmolEditStatus smol_session_rotate(SmolSession* session, uint32_t nodeId, const double axisOrigin[3],
                                   const double axisDir[3], double angleDeg, char* error, size_t errorLength) {
  if (!session || !axisOrigin || !axisDir) return SMOL_EDIT_INVALID_ARG;
  if (nodeId >= session->nodes.size()) {
    smol::writeError(error, errorLength, "node not found");
    return SMOL_EDIT_NOT_FOUND;
  }
  double len = std::sqrt(axisDir[0] * axisDir[0] + axisDir[1] * axisDir[1] + axisDir[2] * axisDir[2]);
  if (len < 1e-12) {
    smol::writeError(error, errorLength, "rotation axis cannot be zero");
    return SMOL_EDIT_INVALID_ARG;
  }
  return runCatching(error, errorLength, [&]() -> SmolEditStatus {
    session->pushUndo();
    gp_Ax1 ax(gp_Pnt(axisOrigin[0], axisOrigin[1], axisOrigin[2]), gp_Dir(axisDir[0], axisDir[1], axisDir[2]));
    gp_Trsf r;
    r.SetRotation(ax, angleDeg * smol::kPi / 180.0);
    r.Multiply(session->nodes[nodeId].local);
    session->nodes[nodeId].local = r;
    return SMOL_EDIT_OK;
  });
}

SmolEditStatus smol_session_scale(SmolSession* session, uint32_t nodeId, const double center[3], double sx, double sy,
                                  double sz, char* error, size_t errorLength) {
  if (!session || !center || sx <= 0 || sy <= 0 || sz <= 0) return SMOL_EDIT_INVALID_ARG;
  if (nodeId >= session->nodes.size()) {
    smol::writeError(error, errorLength, "node not found");
    return SMOL_EDIT_NOT_FOUND;
  }
  if (session->nodes[nodeId].shape.IsNull()) {
    smol::writeError(error, errorLength, "select a solid part to scale");
    return SMOL_EDIT_FAILED;
  }
  return runCatching(error, errorLength, [&]() -> SmolEditStatus {
    TopoDS_Shape ws = session->worldShape(nodeId);
    TopoDS_Shape scaled;
    if (std::abs(sx - sy) < 1e-9 && std::abs(sy - sz) < 1e-9) {
      gp_Trsf t;
      t.SetScale(gp_Pnt(center[0], center[1], center[2]), sx);
      scaled = BRepBuilderAPI_Transform(ws, t, Standard_True).Shape();
    } else {
      gp_Trsf toOrigin, fromOrigin;
      toOrigin.SetTranslation(gp_Vec(-center[0], -center[1], -center[2]));
      fromOrigin.SetTranslation(gp_Vec(center[0], center[1], center[2]));
      gp_GTrsf g;
      g.SetVectorialPart(gp_Mat(sx, 0, 0, 0, sy, 0, 0, 0, sz));
      TopoDS_Shape centered = BRepBuilderAPI_Transform(ws, toOrigin, Standard_True).Shape();
      TopoDS_Shape stretched = BRepBuilderAPI_GTransform(centered, g, Standard_True).Shape();
      scaled = BRepBuilderAPI_Transform(stretched, fromOrigin, Standard_True).Shape();
    }
    session->pushUndo();
    session->nodes[nodeId].shape = scaled;
    session->nodes[nodeId].local = session->parentWorldInv(nodeId);
    session->nodes[nodeId].faceColors.clear();
    session->nodes[nodeId].version = session->nextVersion++;
    return SMOL_EDIT_OK;
  });
}

SmolEditStatus smol_session_mirror(SmolSession* session, uint32_t nodeId, const double planeOrigin[3],
                                   const double planeNormal[3], int copy, uint32_t* outNodeId, char* error,
                                   size_t errorLength) {
  if (!session || !planeOrigin || !planeNormal) return SMOL_EDIT_INVALID_ARG;
  if (nodeId >= session->nodes.size()) {
    smol::writeError(error, errorLength, "node not found");
    return SMOL_EDIT_NOT_FOUND;
  }
  double len = std::sqrt(planeNormal[0] * planeNormal[0] + planeNormal[1] * planeNormal[1] +
                         planeNormal[2] * planeNormal[2]);
  if (len < 1e-12) return SMOL_EDIT_INVALID_ARG;
  return runCatching(error, errorLength, [&]() -> SmolEditStatus {
    TopoDS_Shape ws = session->worldShape(nodeId);
    if (ws.IsNull()) {
      smol::writeError(error, errorLength, "select a solid part to mirror");
      return SMOL_EDIT_FAILED;
    }
    gp_Ax2 plane(gp_Pnt(planeOrigin[0], planeOrigin[1], planeOrigin[2]),
                 gp_Dir(planeNormal[0], planeNormal[1], planeNormal[2]));
    gp_Trsf m;
    m.SetMirror(plane);
    TopoDS_Shape mirrored = BRepBuilderAPI_Transform(ws, m, Standard_True).Shape();
    session->pushUndo();
    if (copy) {
      smol::SessionNode dup;
      dup.parent = -1;
      dup.depth = 0;
      dup.name = session->nodes[nodeId].name + " (Mirror)";
      dup.shape = mirrored;
      dup.color = session->nodes[nodeId].color;
      dup.version = session->nextVersion++;
      uint32_t id = (uint32_t)session->nodes.size();
      session->nodes.push_back(std::move(dup));
      if (outNodeId) *outNodeId = id;
    } else {
      session->nodes[nodeId].shape = mirrored;
      session->nodes[nodeId].local = session->parentWorldInv(nodeId);
      session->nodes[nodeId].faceColors.clear();
      session->nodes[nodeId].version = session->nextVersion++;
      if (outNodeId) *outNodeId = nodeId;
    }
    return SMOL_EDIT_OK;
  });
}

SmolEditStatus smol_session_duplicate(SmolSession* session, uint32_t nodeId, double dx, double dy, double dz,
                                      uint32_t* outNodeId, char* error, size_t errorLength) {
  if (!session) return SMOL_EDIT_INVALID_ARG;
  if (nodeId >= session->nodes.size()) {
    smol::writeError(error, errorLength, "node not found");
    return SMOL_EDIT_NOT_FOUND;
  }
  const auto& src = session->nodes[nodeId];
  if (src.shape.IsNull()) {
    smol::writeError(error, errorLength, "select a part to duplicate");
    return SMOL_EDIT_FAILED;
  }
  session->pushUndo();
  smol::SessionNode dup = src;
  dup.parent = -1;
  dup.depth = 0;
  dup.name = src.name + " Copy";
  gp_Trsf w = session->worldTrsf(nodeId);
  gp_Trsf shift;
  shift.SetTranslation(gp_Vec(dx, dy, dz));
  shift.Multiply(w);
  dup.local = shift;
  // Keeps same shape TShape and version -> shares cached mesh with zero re-meshing!
  uint32_t id = (uint32_t)session->nodes.size();
  session->nodes.push_back(std::move(dup));
  if (outNodeId) *outNodeId = id;
  return SMOL_EDIT_OK;
}

SmolEditStatus smol_session_linear_pattern(SmolSession* session, uint32_t nodeId, uint32_t count, double stepX,
                                           double stepY, double stepZ, char* error, size_t errorLength) {
  if (!session || count < 2) return SMOL_EDIT_INVALID_ARG;
  if (nodeId >= session->nodes.size() || session->nodes[nodeId].shape.IsNull()) {
    smol::writeError(error, errorLength, "select a valid part to pattern");
    return SMOL_EDIT_NOT_FOUND;
  }
  session->pushUndo();
  smol::SessionNode src = session->nodes[nodeId];
  gp_Trsf w = session->worldTrsf(nodeId);
  for (uint32_t k = 1; k < count; k++) {
    smol::SessionNode dup = src;
    dup.parent = -1;
    dup.depth = 0;
    dup.name = src.name + " " + std::to_string(k + 1);
    gp_Trsf shift;
    shift.SetTranslation(gp_Vec(stepX * k, stepY * k, stepZ * k));
    shift.Multiply(w);
    dup.local = shift;
    session->nodes.push_back(std::move(dup));
  }
  return SMOL_EDIT_OK;
}

SmolEditStatus smol_session_circular_pattern(SmolSession* session, uint32_t nodeId, uint32_t count,
                                             const double axisOrigin[3], const double axisDir[3], double totalAngleDeg,
                                             char* error, size_t errorLength) {
  if (!session || !axisOrigin || !axisDir || count < 2) return SMOL_EDIT_INVALID_ARG;
  if (nodeId >= session->nodes.size() || session->nodes[nodeId].shape.IsNull()) {
    smol::writeError(error, errorLength, "select a valid part to pattern");
    return SMOL_EDIT_NOT_FOUND;
  }
  double len = std::sqrt(axisDir[0] * axisDir[0] + axisDir[1] * axisDir[1] + axisDir[2] * axisDir[2]);
  if (len < 1e-12) return SMOL_EDIT_INVALID_ARG;
  return runCatching(error, errorLength, [&]() -> SmolEditStatus {
    session->pushUndo();
    smol::SessionNode src = session->nodes[nodeId];
    gp_Trsf w = session->worldTrsf(nodeId);
    gp_Ax1 ax(gp_Pnt(axisOrigin[0], axisOrigin[1], axisOrigin[2]), gp_Dir(axisDir[0], axisDir[1], axisDir[2]));
    double stepDeg = totalAngleDeg / (double)count;
    for (uint32_t k = 1; k < count; k++) {
      smol::SessionNode dup = src;
      dup.parent = -1;
      dup.depth = 0;
      dup.name = src.name + " " + std::to_string(k + 1);
      gp_Trsf rot;
      rot.SetRotation(ax, stepDeg * k * smol::kPi / 180.0);
      rot.Multiply(w);
      dup.local = rot;
      session->nodes.push_back(std::move(dup));
    }
    return SMOL_EDIT_OK;
  });
}

SmolEditStatus smol_session_boolean(SmolSession* session, SmolBooleanOp op, uint32_t targetNodeId,
                                    uint32_t toolNodeId, int keepTool, uint32_t* outNodeId, char* error,
                                    size_t errorLength) {
  if (!session || targetNodeId == toolNodeId) return SMOL_EDIT_INVALID_ARG;
  if (targetNodeId >= session->nodes.size() || toolNodeId >= session->nodes.size()) {
    smol::writeError(error, errorLength, "target or tool node not found");
    return SMOL_EDIT_NOT_FOUND;
  }
  return runCatching(error, errorLength, [&]() -> SmolEditStatus {
    TopoDS_Shape a = session->worldShape(targetNodeId);
    TopoDS_Shape b = session->worldShape(toolNodeId);
    if (a.IsNull() || b.IsNull()) {
      smol::writeError(error, errorLength, "both operands must be solid parts");
      return SMOL_EDIT_FAILED;
    }

    TopoDS_Shape result;
    if (op == SMOL_BOOL_UNION) {
      BRepAlgoAPI_Fuse algo(a, b);
      algo.Build();
      if (!algo.IsDone()) {
        smol::writeError(error, errorLength, "boolean union failed");
        return SMOL_EDIT_FAILED;
      }
      result = algo.Shape();
    } else if (op == SMOL_BOOL_SUBTRACT) {
      BRepAlgoAPI_Cut algo(a, b);
      algo.Build();
      if (!algo.IsDone()) {
        smol::writeError(error, errorLength, "boolean subtract failed");
        return SMOL_EDIT_FAILED;
      }
      result = algo.Shape();
    } else if (op == SMOL_BOOL_INTERSECT) {
      BRepAlgoAPI_Common algo(a, b);
      algo.Build();
      if (!algo.IsDone()) {
        smol::writeError(error, errorLength, "boolean intersect failed");
        return SMOL_EDIT_FAILED;
      }
      result = algo.Shape();
    } else {
      return SMOL_EDIT_INVALID_ARG;
    }

    session->pushUndo();
    session->nodes[targetNodeId].shape = result;
    session->nodes[targetNodeId].local = session->parentWorldInv(targetNodeId);
    session->nodes[targetNodeId].faceColors.clear();
    session->nodes[targetNodeId].version = session->nextVersion++;
    uint32_t outId = targetNodeId;
    if (!keepTool) {
      session->removeSubtree(toolNodeId);
      if (toolNodeId < outId) outId--;
    }
    if (outNodeId) *outNodeId = outId;
    return SMOL_EDIT_OK;
  });
}

SmolEditStatus smol_session_fillet_edges(SmolSession* session, uint32_t nodeId, const uint32_t* edgeIndices,
                                         uint32_t edgeCount, double radius, char* error, size_t errorLength) {
  if (!session || radius <= 0) return SMOL_EDIT_INVALID_ARG;
  if (nodeId >= session->nodes.size()) return SMOL_EDIT_NOT_FOUND;
  return runCatching(error, errorLength, [&]() -> SmolEditStatus {
    TopoDS_Shape ws = session->worldShape(nodeId);
    if (ws.IsNull()) {
      smol::writeError(error, errorLength, "select a solid part to fillet");
      return SMOL_EDIT_FAILED;
    }
    NCollection_IndexedMap<TopoDS_Shape, TopTools_ShapeMapHasher> edgeMap;
    TopExp::MapShapes(ws, TopAbs_EDGE, edgeMap);
    BRepFilletAPI_MakeFillet fillet(ws);
    if (!edgeIndices || edgeCount == 0) {
      for (int i = 1; i <= edgeMap.Extent(); i++) {
        const TopoDS_Edge& e = TopoDS::Edge(edgeMap(i));
        if (!BRep_Tool::Degenerated(e)) fillet.Add(radius, e);
      }
    } else {
      for (uint32_t k = 0; k < edgeCount; k++) {
        int idx = (int)edgeIndices[k] + 1;
        if (idx >= 1 && idx <= edgeMap.Extent()) fillet.Add(radius, TopoDS::Edge(edgeMap(idx)));
      }
    }
    fillet.Build();
    if (!fillet.IsDone()) {
      smol::writeError(error, errorLength, "fillet failed (radius may be too large for geometry)");
      return SMOL_EDIT_FAILED;
    }
    session->pushUndo();
    session->nodes[nodeId].shape = fillet.Shape();
    session->nodes[nodeId].local = session->parentWorldInv(nodeId);
    session->nodes[nodeId].faceColors.clear();
    session->nodes[nodeId].version = session->nextVersion++;
    return SMOL_EDIT_OK;
  });
}

SmolEditStatus smol_session_fillet(SmolSession* session, uint32_t nodeId, double radius, char* error,
                                   size_t errorLength) {
  return smol_session_fillet_edges(session, nodeId, nullptr, 0, radius, error, errorLength);
}

SmolEditStatus smol_session_chamfer_edges(SmolSession* session, uint32_t nodeId, const uint32_t* edgeIndices,
                                          uint32_t edgeCount, double distance, char* error, size_t errorLength) {
  if (!session || distance <= 0) return SMOL_EDIT_INVALID_ARG;
  if (nodeId >= session->nodes.size()) return SMOL_EDIT_NOT_FOUND;
  return runCatching(error, errorLength, [&]() -> SmolEditStatus {
    TopoDS_Shape ws = session->worldShape(nodeId);
    if (ws.IsNull()) {
      smol::writeError(error, errorLength, "select a solid part to chamfer");
      return SMOL_EDIT_FAILED;
    }
    NCollection_IndexedMap<TopoDS_Shape, TopTools_ShapeMapHasher> edgeMap;
    TopExp::MapShapes(ws, TopAbs_EDGE, edgeMap);
    NCollection_IndexedDataMap<TopoDS_Shape, NCollection_List<TopoDS_Shape>, TopTools_ShapeMapHasher> edgeFaces;
    TopExp::MapShapesAndAncestors(ws, TopAbs_EDGE, TopAbs_FACE, edgeFaces);
    BRepFilletAPI_MakeChamfer chamfer(ws);
    auto addEdge = [&](const TopoDS_Edge& e) {
      if (BRep_Tool::Degenerated(e) || !edgeFaces.Contains(e) || edgeFaces.FindFromKey(e).IsEmpty()) return;
      chamfer.Add(distance, e);
    };
    if (!edgeIndices || edgeCount == 0) {
      for (int i = 1; i <= edgeMap.Extent(); i++) addEdge(TopoDS::Edge(edgeMap(i)));
    } else {
      for (uint32_t k = 0; k < edgeCount; k++) {
        int idx = (int)edgeIndices[k] + 1;
        if (idx >= 1 && idx <= edgeMap.Extent()) addEdge(TopoDS::Edge(edgeMap(idx)));
      }
    }
    chamfer.Build();
    if (!chamfer.IsDone()) {
      smol::writeError(error, errorLength, "chamfer failed (distance may be too large for geometry)");
      return SMOL_EDIT_FAILED;
    }
    session->pushUndo();
    session->nodes[nodeId].shape = chamfer.Shape();
    session->nodes[nodeId].local = session->parentWorldInv(nodeId);
    session->nodes[nodeId].faceColors.clear();
    session->nodes[nodeId].version = session->nextVersion++;
    return SMOL_EDIT_OK;
  });
}

SmolEditStatus smol_session_chamfer(SmolSession* session, uint32_t nodeId, double distance, char* error,
                                    size_t errorLength) {
  return smol_session_chamfer_edges(session, nodeId, nullptr, 0, distance, error, errorLength);
}

SmolEditStatus smol_session_shell(SmolSession* session, uint32_t nodeId, double thickness,
                                  const uint32_t* openFaceIndices, uint32_t openFaceCount, char* error,
                                  size_t errorLength) {
  if (!session || std::abs(thickness) < 1e-6) return SMOL_EDIT_INVALID_ARG;
  if (nodeId >= session->nodes.size()) return SMOL_EDIT_NOT_FOUND;
  return runCatching(error, errorLength, [&]() -> SmolEditStatus {
    TopoDS_Shape ws = session->worldShape(nodeId);
    if (ws.IsNull()) {
      smol::writeError(error, errorLength, "select a solid part to shell");
      return SMOL_EDIT_FAILED;
    }
    NCollection_IndexedMap<TopoDS_Shape, TopTools_ShapeMapHasher> faceMap;
    TopExp::MapShapes(ws, TopAbs_FACE, faceMap);
    NCollection_List<TopoDS_Shape> facesToRemove;
    for (uint32_t k = 0; k < openFaceCount && openFaceIndices; k++) {
      int idx = (int)openFaceIndices[k] + 1;
      if (idx >= 1 && idx <= faceMap.Extent()) facesToRemove.Append(faceMap(idx));
    }
    BRepOffsetAPI_MakeThickSolid sheller;
    sheller.MakeThickSolidByJoin(ws, facesToRemove, thickness, 1e-3);
    sheller.Build();
    if (!sheller.IsDone()) {
      smol::writeError(error, errorLength, "shell operation failed");
      return SMOL_EDIT_FAILED;
    }
    session->pushUndo();
    session->nodes[nodeId].shape = sheller.Shape();
    session->nodes[nodeId].local = session->parentWorldInv(nodeId);
    session->nodes[nodeId].faceColors.clear();
    session->nodes[nodeId].version = session->nextVersion++;
    return SMOL_EDIT_OK;
  });
}

SmolEditStatus smol_session_extrude_face(SmolSession* session, uint32_t nodeId, uint32_t faceIndex, double distance,
                                         SmolExtrudeMode mode, uint32_t* outNodeId, char* error, size_t errorLength) {
  if (!session || std::abs(distance) < 1e-6) return SMOL_EDIT_INVALID_ARG;
  if (nodeId >= session->nodes.size()) return SMOL_EDIT_NOT_FOUND;
  return runCatching(error, errorLength, [&]() -> SmolEditStatus {
    TopoDS_Shape ws = session->worldShape(nodeId);
    if (ws.IsNull()) return SMOL_EDIT_FAILED;
    NCollection_IndexedMap<TopoDS_Shape, TopTools_ShapeMapHasher> faceMap;
    TopExp::MapShapes(ws, TopAbs_FACE, faceMap);
    int idx = (int)faceIndex + 1;
    if (idx < 1 || idx > faceMap.Extent()) {
      smol::writeError(error, errorLength, "face index out of range");
      return SMOL_EDIT_INVALID_ARG;
    }
    TopoDS_Face face = TopoDS::Face(faceMap(idx));
    // Compute face normal using surface handle (for planar faces it is exact everywhere).
    Handle(Geom_Surface) surf = BRep_Tool::Surface(face);
    if (surf.IsNull()) return SMOL_EDIT_FAILED;
    double u1, u2, v1, v2;
    BRepTools::UVBounds(face, u1, u2, v1, v2);
    gp_Pnt p;
    gp_Vec du, dv;
    surf->D1((u1 + u2) * 0.5, (v1 + v2) * 0.5, p, du, dv);
    gp_Vec normal = du.Crossed(dv);
    if (normal.Magnitude() < 1e-12) {
      smol::writeError(error, errorLength, "degenerate face normal");
      return SMOL_EDIT_FAILED;
    }
    normal.Normalize();
    if (face.Orientation() == TopAbs_REVERSED) normal.Reverse();
    gp_Vec vec = normal * distance;
    TopoDS_Shape prism = BRepPrimAPI_MakePrism(face, vec).Shape();

    session->pushUndo();
    if (mode == SMOL_EXTRUDE_NEW_BODY) {
      smol::SessionNode node;
      node.parent = -1;
      node.depth = 0;
      node.name = session->nodes[nodeId].name + " Extrude";
      node.shape = prism;
      node.version = session->nextVersion++;
      uint32_t id = (uint32_t)session->nodes.size();
      session->nodes.push_back(std::move(node));
      if (outNodeId) *outNodeId = id;
    } else if (mode == SMOL_EXTRUDE_UNION) {
      BRepAlgoAPI_Fuse algo(ws, prism);
      algo.Build();
      if (!algo.IsDone()) {
        session->undoStack.pop_back();
        smol::writeError(error, errorLength, "extrude union failed");
        return SMOL_EDIT_FAILED;
      }
      session->nodes[nodeId].shape = algo.Shape();
      session->nodes[nodeId].local = session->parentWorldInv(nodeId);
      session->nodes[nodeId].faceColors.clear();
      session->nodes[nodeId].version = session->nextVersion++;
      if (outNodeId) *outNodeId = nodeId;
    } else {
      BRepAlgoAPI_Cut algo(ws, prism);
      algo.Build();
      if (!algo.IsDone()) {
        session->undoStack.pop_back();
        smol::writeError(error, errorLength, "extrude cut failed");
        return SMOL_EDIT_FAILED;
      }
      session->nodes[nodeId].shape = algo.Shape();
      session->nodes[nodeId].local = session->parentWorldInv(nodeId);
      session->nodes[nodeId].faceColors.clear();
      session->nodes[nodeId].version = session->nextVersion++;
      if (outNodeId) *outNodeId = nodeId;
    }
    return SMOL_EDIT_OK;
  });
}

SmolEditStatus smol_session_split_by_plane(SmolSession* session, uint32_t nodeId, const double planeOrigin[3],
                                           const double planeNormal[3], uint32_t* outNodeIdA, uint32_t* outNodeIdB,
                                           char* error, size_t errorLength) {
  if (!session || !planeOrigin || !planeNormal) return SMOL_EDIT_INVALID_ARG;
  if (nodeId >= session->nodes.size()) return SMOL_EDIT_NOT_FOUND;
  double len = std::sqrt(planeNormal[0] * planeNormal[0] + planeNormal[1] * planeNormal[1] +
                         planeNormal[2] * planeNormal[2]);
  if (len < 1e-12) return SMOL_EDIT_INVALID_ARG;
  return runCatching(error, errorLength, [&]() -> SmolEditStatus {
    TopoDS_Shape ws = session->worldShape(nodeId);
    if (ws.IsNull()) {
      smol::writeError(error, errorLength, "select a solid part to split");
      return SMOL_EDIT_FAILED;
    }
    Bnd_Box box;
    BRepBndLib::Add(ws, box);
    double extent = box.IsVoid() ? 1000.0 : std::max(std::sqrt(box.SquareExtent()) * 4.0, 100.0);

    gp_Pnt o(planeOrigin[0], planeOrigin[1], planeOrigin[2]);
    gp_Dir n(planeNormal[0], planeNormal[1], planeNormal[2]);
    gp_Pln pln(o, n);
    TopoDS_Face splitFace = BRepBuilderAPI_MakeFace(pln, -extent, extent, -extent, extent).Face();

    // Two opposing half-spaces from the splitting plane.
    gp_Pnt posRef = o.Translated(gp_Vec(n) * (extent * 0.5));
    gp_Pnt negRef = o.Translated(gp_Vec(n) * (-extent * 0.5));
    TopoDS_Shape halfPos = BRepPrimAPI_MakeHalfSpace(splitFace, posRef).Solid();
    TopoDS_Shape halfNeg = BRepPrimAPI_MakeHalfSpace(splitFace, negRef).Solid();

    BRepAlgoAPI_Common partA(ws, halfPos);
    partA.Build();
    BRepAlgoAPI_Common partB(ws, halfNeg);
    partB.Build();
    if (!partA.IsDone() || !partB.IsDone()) {
      smol::writeError(error, errorLength, "split operation failed");
      return SMOL_EDIT_FAILED;
    }

    session->pushUndo();
    std::string baseName = session->nodes[nodeId].name;
    uint32_t col = session->nodes[nodeId].color;
    session->nodes[nodeId].name = baseName + " A";
    session->nodes[nodeId].shape = partA.Shape();
    session->nodes[nodeId].local = session->parentWorldInv(nodeId);
    session->nodes[nodeId].faceColors.clear();
    session->nodes[nodeId].version = session->nextVersion++;

    smol::SessionNode nodeB;
    nodeB.parent = -1;
    nodeB.depth = 0;
    nodeB.name = baseName + " B";
    nodeB.shape = partB.Shape();
    nodeB.color = col;
    nodeB.version = session->nextVersion++;
    uint32_t idB = (uint32_t)session->nodes.size();
    session->nodes.push_back(std::move(nodeB));

    if (outNodeIdA) *outNodeIdA = nodeId;
    if (outNodeIdB) *outNodeIdB = idB;
    return SMOL_EDIT_OK;
  });
}

SmolEditStatus smol_session_delete_node(SmolSession* session, uint32_t nodeId, char* error, size_t errorLength) {
  if (!session) return SMOL_EDIT_INVALID_ARG;
  if (nodeId >= session->nodes.size()) {
    smol::writeError(error, errorLength, "node not found");
    return SMOL_EDIT_NOT_FOUND;
  }
  session->pushUndo();
  session->removeSubtree(nodeId);
  return SMOL_EDIT_OK;
}

SmolEditStatus smol_session_rename_node(SmolSession* session, uint32_t nodeId, const char* name, char* error,
                                        size_t errorLength) {
  if (!session || !name) return SMOL_EDIT_INVALID_ARG;
  if (nodeId >= session->nodes.size()) {
    smol::writeError(error, errorLength, "node not found");
    return SMOL_EDIT_NOT_FOUND;
  }
  session->pushUndo();
  session->nodes[nodeId].name = name;
  return SMOL_EDIT_OK;
}

SmolEditStatus smol_session_set_color(SmolSession* session, uint32_t nodeId, double r, double g, double b, double a,
                                      char* error, size_t errorLength) {
  if (!session) return SMOL_EDIT_INVALID_ARG;
  if (nodeId >= session->nodes.size()) {
    smol::writeError(error, errorLength, "node not found");
    return SMOL_EDIT_NOT_FOUND;
  }
  session->pushUndo();
  uint32_t packed = a <= 0.0 ? 0 : smol::packColor(r, g, b, a);
  session->nodes[nodeId].color = packed;
  session->nodes[nodeId].version = session->nextVersion++;
  return SMOL_EDIT_OK;
}

SmolEditStatus smol_session_measure_node(SmolSession* session, uint32_t nodeId, SmolMeasurement* outMeasure,
                                         char* error, size_t errorLength) {
  if (!session || !outMeasure) return SMOL_EDIT_INVALID_ARG;
  if (nodeId >= session->nodes.size()) {
    smol::writeError(error, errorLength, "node not found");
    return SMOL_EDIT_NOT_FOUND;
  }
  return runCatching(error, errorLength, [&]() -> SmolEditStatus {
    TopoDS_Shape ws = session->worldShape(nodeId);
    std::memset(outMeasure, 0, sizeof *outMeasure);
    if (ws.IsNull()) {
      smol::writeError(error, errorLength, "node has no solid geometry");
      return SMOL_EDIT_FAILED;
    }

    GProp_GProps vprops, sprops;
    BRepGProp::VolumeProperties(ws, vprops);
    BRepGProp::SurfaceProperties(ws, sprops);
    outMeasure->volumeMm3 = std::abs(vprops.Mass());
    outMeasure->surfaceAreaMm2 = std::abs(sprops.Mass());
    gp_Pnt com = vprops.CentreOfMass();
    outMeasure->centerOfMass[0] = com.X();
    outMeasure->centerOfMass[1] = com.Y();
    outMeasure->centerOfMass[2] = com.Z();

    Bnd_Box box;
    BRepBndLib::Add(ws, box);
    if (!box.IsVoid()) {
      double xmin, ymin, zmin, xmax, ymax, zmax;
      box.Get(xmin, ymin, zmin, xmax, ymax, zmax);
      outMeasure->boundsMin[0] = xmin;
      outMeasure->boundsMin[1] = ymin;
      outMeasure->boundsMin[2] = zmin;
      outMeasure->boundsMax[0] = xmax;
      outMeasure->boundsMax[1] = ymax;
      outMeasure->boundsMax[2] = zmax;
    }

    NCollection_IndexedMap<TopoDS_Shape, TopTools_ShapeMapHasher> faces, edges, solids;
    TopExp::MapShapes(ws, TopAbs_FACE, faces);
    TopExp::MapShapes(ws, TopAbs_EDGE, edges);
    TopExp::MapShapes(ws, TopAbs_SOLID, solids);
    outMeasure->faceCount = (uint32_t)faces.Extent();
    outMeasure->edgeCount = (uint32_t)edges.Extent();
    outMeasure->solidCount = (uint32_t)solids.Extent();
    return SMOL_EDIT_OK;
  });
}

SmolEditStatus smol_session_align_to_ground(SmolSession* session, uint32_t nodeId, char* error, size_t errorLength) {
  if (!session) return SMOL_EDIT_INVALID_ARG;
  if (nodeId >= session->nodes.size()) {
    smol::writeError(error, errorLength, "node not found");
    return SMOL_EDIT_NOT_FOUND;
  }
  return runCatching(error, errorLength, [&]() -> SmolEditStatus {
    TopoDS_Shape ws = session->worldShape(nodeId);
    if (ws.IsNull()) {
      smol::writeError(error, errorLength, "node has no solid geometry");
      return SMOL_EDIT_FAILED;
    }
    Bnd_Box box;
    BRepBndLib::Add(ws, box);
    if (box.IsVoid()) return SMOL_EDIT_FAILED;
    double xmin, ymin, zmin, xmax, ymax, zmax;
    box.Get(xmin, ymin, zmin, xmax, ymax, zmax);
    if (std::abs(zmin) < 1e-6) return SMOL_EDIT_OK;
    session->pushUndo();
    gp_Trsf t;
    t.SetTranslation(gp_Vec(0, 0, -zmin));
    t.Multiply(session->nodes[nodeId].local);
    session->nodes[nodeId].local = t;
    return SMOL_EDIT_OK;
  });
}

SmolEditStatus smol_session_center_on_origin(SmolSession* session, uint32_t nodeId, char* error, size_t errorLength) {
  if (!session) return SMOL_EDIT_INVALID_ARG;
  if (nodeId >= session->nodes.size()) {
    smol::writeError(error, errorLength, "node not found");
    return SMOL_EDIT_NOT_FOUND;
  }
  return runCatching(error, errorLength, [&]() -> SmolEditStatus {
    TopoDS_Shape ws = session->worldShape(nodeId);
    if (ws.IsNull()) {
      smol::writeError(error, errorLength, "node has no solid geometry");
      return SMOL_EDIT_FAILED;
    }
    Bnd_Box box;
    BRepBndLib::Add(ws, box);
    if (box.IsVoid()) return SMOL_EDIT_FAILED;
    double xmin, ymin, zmin, xmax, ymax, zmax;
    box.Get(xmin, ymin, zmin, xmax, ymax, zmax);
    double cx = (xmin + xmax) * 0.5, cy = (ymin + ymax) * 0.5, cz = (zmin + zmax) * 0.5;
    session->pushUndo();
    gp_Trsf t;
    t.SetTranslation(gp_Vec(-cx, -cy, -cz));
    t.Multiply(session->nodes[nodeId].local);
    session->nodes[nodeId].local = t;
    return SMOL_EDIT_OK;
  });
}

SmolEditStatus smol_session_pick_face(SmolSession* session, uint32_t nodeId, const double rayOrigin[3],
                                      const double rayDir[3], uint32_t* outFaceIndex, double outPoint[3],
                                      double outNormal[3], char* error, size_t errorLength) {
  if (!session || !rayOrigin || !rayDir || !outFaceIndex) return SMOL_EDIT_INVALID_ARG;
  if (nodeId >= session->nodes.size()) {
    smol::writeError(error, errorLength, "node not found");
    return SMOL_EDIT_NOT_FOUND;
  }
  double len = std::sqrt(rayDir[0] * rayDir[0] + rayDir[1] * rayDir[1] + rayDir[2] * rayDir[2]);
  if (len < 1e-12) return SMOL_EDIT_INVALID_ARG;
  return runCatching(error, errorLength, [&]() -> SmolEditStatus {
    TopoDS_Shape ws = session->worldShape(nodeId);
    if (ws.IsNull()) return SMOL_EDIT_FAILED;
    NCollection_IndexedMap<TopoDS_Shape, TopTools_ShapeMapHasher> faceMap;
    TopExp::MapShapes(ws, TopAbs_FACE, faceMap);
    gp_Lin ray(gp_Pnt(rayOrigin[0], rayOrigin[1], rayOrigin[2]), gp_Dir(rayDir[0], rayDir[1], rayDir[2]));
    IntCurvesFace_ShapeIntersector intersector;
    intersector.Load(ws, 1e-5);
    intersector.Perform(ray, 0.0, 1e9);
    if (!intersector.IsDone() || intersector.NbPnt() == 0) {
      smol::writeError(error, errorLength, "no face hit by ray");
      return SMOL_EDIT_NOT_FOUND;
    }
    int bestIdx = 1;
    double bestW = intersector.WParameter(1);
    for (int i = 2; i <= intersector.NbPnt(); i++) {
      double w = intersector.WParameter(i);
      if (w >= 0.0 && w < bestW) {
        bestW = w;
        bestIdx = i;
      }
    }
    const TopoDS_Face& hitFace = intersector.Face(bestIdx);
    int idx = faceMap.FindIndex(hitFace);
    if (idx < 1) {
      smol::writeError(error, errorLength, "hit face not found in topology map");
      return SMOL_EDIT_FAILED;
    }
    *outFaceIndex = (uint32_t)(idx - 1);
    if (outPoint) {
      gp_Pnt pt = intersector.Pnt(bestIdx);
      outPoint[0] = pt.X();
      outPoint[1] = pt.Y();
      outPoint[2] = pt.Z();
    }
    if (outNormal) {
      Handle(Geom_Surface) surf = BRep_Tool::Surface(hitFace);
      gp_Pnt p;
      gp_Vec du, dv;
      surf->D1(intersector.UParameter(bestIdx), intersector.VParameter(bestIdx), p, du, dv);
      gp_Vec n = du.Crossed(dv);
      if (n.Magnitude() > 1e-12) n.Normalize();
      if (hitFace.Orientation() == TopAbs_REVERSED) n.Reverse();
      outNormal[0] = n.X();
      outNormal[1] = n.Y();
      outNormal[2] = n.Z();
    }
    return SMOL_EDIT_OK;
  });
}

// MARK: - Module 4: 2D Sketch -> 3D Solid (Extrude, Revolve, Loft, Sweep)

static TopoDS_Wire buildSketchWire(SmolSketchKind kind, const double params[4]) {
  BRepBuilderAPI_MakeWire wb;
  switch (kind) {
    case SMOL_SKETCH_RECT: {
      double hw = params[0] * 0.5, hh = params[1] * 0.5;
      if (hw <= 0 || hh <= 0) throw std::invalid_argument("rectangle size must be positive");
      gp_Pnt p0(-hw, -hh, 0), p1(hw, -hh, 0), p2(hw, hh, 0), p3(-hw, hh, 0);
      wb.Add(BRepBuilderAPI_MakeEdge(p0, p1));
      wb.Add(BRepBuilderAPI_MakeEdge(p1, p2));
      wb.Add(BRepBuilderAPI_MakeEdge(p2, p3));
      wb.Add(BRepBuilderAPI_MakeEdge(p3, p0));
      break;
    }
    case SMOL_SKETCH_ROUNDED_RECT: {
      double hw = params[0] * 0.5, hh = params[1] * 0.5;
      double r = std::min(params[2], std::min(hw, hh) * 0.99);
      if (hw <= 0 || hh <= 0 || r <= 0)
        throw std::invalid_argument("rounded rect params must be positive");
      double ix = hw - r, iy = hh - r;
      double k = r * (1.0 - std::sqrt(0.5));
      gp_Pnt b0(-ix, -hh, 0), b1(ix, -hh, 0), br(ix + r - k, -iy - r + k, 0);
      gp_Pnt r0(hw, -iy, 0), r1(hw, iy, 0), tr(ix + r - k, iy + r - k, 0);
      gp_Pnt t0(ix, hh, 0), t1(-ix, hh, 0), tl(-ix - r + k, iy + r - k, 0);
      gp_Pnt l0(-hw, iy, 0), l1(-hw, -iy, 0), bl(-ix - r + k, -iy - r + k, 0);
      wb.Add(BRepBuilderAPI_MakeEdge(b0, b1));
      wb.Add(BRepBuilderAPI_MakeEdge(GC_MakeArcOfCircle(b1, br, r0).Value()));
      wb.Add(BRepBuilderAPI_MakeEdge(r0, r1));
      wb.Add(BRepBuilderAPI_MakeEdge(GC_MakeArcOfCircle(r1, tr, t0).Value()));
      wb.Add(BRepBuilderAPI_MakeEdge(t0, t1));
      wb.Add(BRepBuilderAPI_MakeEdge(GC_MakeArcOfCircle(t1, tl, l0).Value()));
      wb.Add(BRepBuilderAPI_MakeEdge(l0, l1));
      wb.Add(BRepBuilderAPI_MakeEdge(GC_MakeArcOfCircle(l1, bl, b0).Value()));
      break;
    }
    case SMOL_SKETCH_CIRCLE: {
      double r = params[0];
      if (r <= 0) throw std::invalid_argument("circle radius must be positive");
      gp_Circ circ(gp_Ax2(gp_Pnt(0, 0, 0), gp_Dir(0, 0, 1)), r);
      wb.Add(BRepBuilderAPI_MakeEdge(circ));
      break;
    }
    case SMOL_SKETCH_POLYGON: {
      int sides = std::max(3, (int)std::lround(params[0]));
      double r = params[1];
      if (r <= 0) throw std::invalid_argument("polygon radius must be positive");
      for (int i = 0; i < sides; i++) {
        double a0 = 2.0 * smol::kPi * i / sides;
        double a1 = 2.0 * smol::kPi * ((i + 1) % sides) / sides;
        wb.Add(BRepBuilderAPI_MakeEdge(gp_Pnt(r * std::cos(a0), r * std::sin(a0), 0),
                                       gp_Pnt(r * std::cos(a1), r * std::sin(a1), 0)));
      }
      break;
    }
    case SMOL_SKETCH_SLOT: {
      double len = params[0], w = params[1];
      double r = w * 0.5, hl = len * 0.5;
      if (len <= 0 || r <= 0) throw std::invalid_argument("slot params must be positive");
      gp_Pnt p0(-hl, -r, 0), p1(hl, -r, 0), pr(hl + r, 0, 0), p2(hl, r, 0), p3(-hl, r, 0), pl(-hl - r, 0, 0);
      wb.Add(BRepBuilderAPI_MakeEdge(p0, p1));
      wb.Add(BRepBuilderAPI_MakeEdge(GC_MakeArcOfCircle(p1, pr, p2).Value()));
      wb.Add(BRepBuilderAPI_MakeEdge(p2, p3));
      wb.Add(BRepBuilderAPI_MakeEdge(GC_MakeArcOfCircle(p3, pl, p0).Value()));
      break;
    }
    default:
      throw std::invalid_argument("unknown sketch kind");
  }
  return wb.Wire();
}

SmolEditStatus smol_session_extrude_sketch(SmolSession* session, SmolSketchKind kind, const char* name,
                                           const double params[4], const double planeOrigin[3],
                                           const double planeNormal[3], double distance, uint32_t* outNodeId,
                                           char* error, size_t errorLength) {
  if (!session || !params || std::abs(distance) < 1e-6) return SMOL_EDIT_INVALID_ARG;
  return runCatching(error, errorLength, [&]() -> SmolEditStatus {
    TopoDS_Wire wire = buildSketchWire(kind, params);
    TopoDS_Face face = BRepBuilderAPI_MakeFace(wire, Standard_True).Face();
    TopoDS_Shape solid = BRepPrimAPI_MakePrism(face, gp_Vec(0, 0, distance)).Shape();

    gp_Trsf xform;
    if (planeNormal && (std::abs(planeNormal[0]) > 1e-6 || std::abs(planeNormal[1]) > 1e-6 ||
                        planeNormal[2] < 0.0)) {
      gp_Ax3 from(gp_Pnt(0, 0, 0), gp_Dir(0, 0, 1));
      gp_Ax3 to(planeOrigin ? gp_Pnt(planeOrigin[0], planeOrigin[1], planeOrigin[2]) : gp_Pnt(0, 0, 0),
                gp_Dir(planeNormal[0], planeNormal[1], planeNormal[2]));
      xform.SetTransformation(to, from);
    } else if (planeOrigin) {
      xform.SetTranslation(gp_Vec(planeOrigin[0], planeOrigin[1], planeOrigin[2]));
    }

    session->pushUndo();
    smol::SessionNode node;
    node.parent = -1;
    node.depth = 0;
    node.name = (name && name[0]) ? name : "Extrude " + std::to_string(session->nodes.size() + 1);
    node.shape = solid;
    node.local = xform;
    node.version = session->nextVersion++;
    uint32_t id = (uint32_t)session->nodes.size();
    session->nodes.push_back(std::move(node));
    if (outNodeId) *outNodeId = id;
    return SMOL_EDIT_OK;
  });
}

SmolEditStatus smol_session_revolve_sketch(SmolSession* session, SmolSketchKind kind, const char* name,
                                           const double params[4], double offsetX, double offsetZ, double angleDeg,
                                           uint32_t* outNodeId, char* error, size_t errorLength) {
  if (!session || !params || angleDeg <= 0.0 || angleDeg > 360.0) return SMOL_EDIT_INVALID_ARG;
  return runCatching(error, errorLength, [&]() -> SmolEditStatus {
    TopoDS_Wire wire = buildSketchWire(kind, params);
    // Rotate sketch wire from XY plane onto XZ plane and offset from Z axis.
    gp_Trsf toXZ;
    toXZ.SetRotation(gp_Ax1(gp_Pnt(0, 0, 0), gp_Dir(1, 0, 0)), smol::kPi * 0.5);
    gp_Trsf shift;
    shift.SetTranslation(gp_Vec(offsetX, 0, offsetZ));
    shift.Multiply(toXZ);
    TopoDS_Wire placedWire = TopoDS::Wire(BRepBuilderAPI_Transform(wire, shift, Standard_True).Shape());
    TopoDS_Face face = BRepBuilderAPI_MakeFace(placedWire, Standard_True).Face();
    gp_Ax1 axis(gp_Pnt(0, 0, 0), gp_Dir(0, 0, 1));
    TopoDS_Shape solid = BRepPrimAPI_MakeRevol(face, axis, angleDeg * smol::kPi / 180.0).Shape();

    session->pushUndo();
    smol::SessionNode node;
    node.parent = -1;
    node.depth = 0;
    node.name = (name && name[0]) ? name : "Revolve " + std::to_string(session->nodes.size() + 1);
    node.shape = solid;
    node.version = session->nextVersion++;
    uint32_t id = (uint32_t)session->nodes.size();
    session->nodes.push_back(std::move(node));
    if (outNodeId) *outNodeId = id;
    return SMOL_EDIT_OK;
  });
}

SmolEditStatus smol_session_loft_circle_to_rect(SmolSession* session, const char* name, double bottomRadius,
                                                double rectW, double rectH, double height, uint32_t* outNodeId,
                                                char* error, size_t errorLength) {
  if (!session || bottomRadius <= 0 || rectW <= 0 || rectH <= 0 || height <= 0) return SMOL_EDIT_INVALID_ARG;
  return runCatching(error, errorLength, [&]() -> SmolEditStatus {
    double cParams[4] = {bottomRadius, 0, 0, 0};
    double rParams[4] = {rectW, rectH, 0, 0};
    TopoDS_Wire wBottom = buildSketchWire(SMOL_SKETCH_CIRCLE, cParams);
    gp_Trsf lift;
    lift.SetTranslation(gp_Vec(0, 0, height));
    TopoDS_Wire wTop =
        TopoDS::Wire(BRepBuilderAPI_Transform(buildSketchWire(SMOL_SKETCH_RECT, rParams), lift, Standard_True).Shape());

    BRepOffsetAPI_ThruSections loft(Standard_True, Standard_False);
    loft.AddWire(wBottom);
    loft.AddWire(wTop);
    loft.Build();
    if (!loft.IsDone()) {
      smol::writeError(error, errorLength, "loft operation failed");
      return SMOL_EDIT_FAILED;
    }

    session->pushUndo();
    smol::SessionNode node;
    node.parent = -1;
    node.depth = 0;
    node.name = (name && name[0]) ? name : "Loft " + std::to_string(session->nodes.size() + 1);
    node.shape = loft.Shape();
    node.version = session->nextVersion++;
    uint32_t id = (uint32_t)session->nodes.size();
    session->nodes.push_back(std::move(node));
    if (outNodeId) *outNodeId = id;
    return SMOL_EDIT_OK;
  });
}

SmolEditStatus smol_session_sweep_pipe(SmolSession* session, const char* name, double radius, const double* points,
                                       uint32_t pointCount, uint32_t* outNodeId, char* error, size_t errorLength) {
  if (!session || !points || radius <= 0 || pointCount < 2) return SMOL_EDIT_INVALID_ARG;
  return runCatching(error, errorLength, [&]() -> SmolEditStatus {
    TColgp_Array1OfPnt arr(1, (int)pointCount);
    for (uint32_t i = 0; i < pointCount; i++) {
      arr.SetValue((int)i + 1, gp_Pnt(points[3 * i], points[3 * i + 1], points[3 * i + 2]));
    }
    Handle(Geom_BSplineCurve) curve = GeomAPI_PointsToBSpline(arr).Curve();
    if (curve.IsNull()) {
      smol::writeError(error, errorLength, "failed to fit sweep path curve");
      return SMOL_EDIT_FAILED;
    }
    TopoDS_Edge pathEdge = BRepBuilderAPI_MakeEdge(curve);
    TopoDS_Wire spine = BRepBuilderAPI_MakeWire(pathEdge);

    // Build circular profile perpendicular to the path tangent at start point.
    gp_Pnt p0;
    gp_Vec t0;
    curve->D1(curve->FirstParameter(), p0, t0);
    if (t0.Magnitude() < 1e-12) {
      smol::writeError(error, errorLength, "degenerate sweep tangent");
      return SMOL_EDIT_FAILED;
    }
    gp_Circ profileCirc(gp_Ax2(p0, gp_Dir(t0)), radius);
    TopoDS_Wire profileWire = BRepBuilderAPI_MakeWire(BRepBuilderAPI_MakeEdge(profileCirc));
    TopoDS_Face profileFace = BRepBuilderAPI_MakeFace(profileWire, Standard_True).Face();

    BRepOffsetAPI_MakePipe pipe(spine, profileFace);
    pipe.Build();
    if (!pipe.IsDone()) {
      smol::writeError(error, errorLength, "sweep pipe failed");
      return SMOL_EDIT_FAILED;
    }

    session->pushUndo();
    smol::SessionNode node;
    node.parent = -1;
    node.depth = 0;
    node.name = (name && name[0]) ? name : "Sweep " + std::to_string(session->nodes.size() + 1);
    node.shape = pipe.Shape();
    node.version = session->nextVersion++;
    uint32_t id = (uint32_t)session->nodes.size();
    session->nodes.push_back(std::move(node));
    if (outNodeId) *outNodeId = id;
    return SMOL_EDIT_OK;
  });
}

SmolEditStatus smol_session_add_hole(SmolSession* session, uint32_t nodeId, const double center[3],
                                     const double dir[3], double diameter, double depth, double cboreDiameter,
                                     double cboreDepth, char* error, size_t errorLength) {
  if (!session || !center || !dir || diameter <= 0.0 || depth <= 0.0) return SMOL_EDIT_INVALID_ARG;
  if (nodeId >= session->nodes.size()) {
    smol::writeError(error, errorLength, "node not found");
    return SMOL_EDIT_NOT_FOUND;
  }
  double len = std::sqrt(dir[0] * dir[0] + dir[1] * dir[1] + dir[2] * dir[2]);
  if (len < 1e-12) return SMOL_EDIT_INVALID_ARG;
  return runCatching(error, errorLength, [&]() -> SmolEditStatus {
    TopoDS_Shape ws = session->worldShape(nodeId);
    if (ws.IsNull()) {
      smol::writeError(error, errorLength, "select a solid part to drill");
      return SMOL_EDIT_FAILED;
    }
    gp_Pnt p(center[0], center[1], center[2]);
    gp_Dir d(dir[0], dir[1], dir[2]);
    gp_Ax2 ax(p, d);
    // Main bore cylinder (extended slightly backward to guarantee clean coplanar cut)
    gp_Pnt startP = p.Translated(gp_Vec(d) * (-0.01));
    TopoDS_Shape tool = BRepPrimAPI_MakeCylinder(gp_Ax2(startP, d), diameter * 0.5, depth + 0.01).Shape();
    if (cboreDiameter > diameter && cboreDepth > 0.0) {
      TopoDS_Shape cbore =
          BRepPrimAPI_MakeCylinder(gp_Ax2(startP, d), cboreDiameter * 0.5, cboreDepth + 0.01).Shape();
      BRepAlgoAPI_Fuse fuseTool(tool, cbore);
      fuseTool.Build();
      if (fuseTool.IsDone()) tool = fuseTool.Shape();
    }
    BRepAlgoAPI_Cut cut(ws, tool);
    cut.Build();
    if (!cut.IsDone()) {
      smol::writeError(error, errorLength, "hole cut operation failed");
      return SMOL_EDIT_FAILED;
    }
    session->pushUndo();
    session->nodes[nodeId].shape = cut.Shape();
    session->nodes[nodeId].local = session->parentWorldInv(nodeId);
    session->nodes[nodeId].faceColors.clear();
    session->nodes[nodeId].version = session->nextVersion++;
    (void)ax;
    return SMOL_EDIT_OK;
  });
}

}  // extern "C"
