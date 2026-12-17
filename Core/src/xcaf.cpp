// CAD formats with exact geometry, read through OpenCascade's XCAF document: assembly tree,
// names, colors and units. Parts are B-reps, meshed here.
#include "builder.h"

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

#include <algorithm>
#include <cmath>
#include <cstring>
#include <istream>
#include <map>
#include <streambuf>
#include <string>
#include <vector>

namespace smol {
namespace {

// Read-only std::streambuf over a memory-mapped file.
class MappedBuffer : public std::streambuf {
 public:
  MappedBuffer(const char* data, size_t size) {
    char* p = const_cast<char*>(data);  // get area only: never written through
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

std::string labelName(const TDF_Label& label) {
  Handle(TDataStd_Name) name;
  if (!label.FindAttribute(TDataStd_Name::GetID(), name)) return {};
  TCollection_AsciiString utf8(name->Get());
  return utf8.ToCString();
}

Affine toAffine(const gp_Trsf& t) {
  // gp_Trsf is a 3x4 affine matrix with rows/columns starting at 1.
  Affine a;
  for (int row = 0; row < 3; row++)
    for (int col = 0; col < 4; col++) a.m[row][col] = t.Value(row + 1, col + 1);
  return a;
}

struct XcafReader {
  SmolImportOptions options;
  BlobBuilder& b;
  std::map<std::string, uint32_t> partByEntry;  // XCAF label entry -> part index

  // Face colors from styles. Styles may sit on the part, a solid, a shell or a face; the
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
      double r, g, bl;
      rgba.GetRGB().Values(r, g, bl, Quantity_TOC_sRGB);
      uint32_t packed = packColor(r, g, bl, rgba.Alpha());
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
    SmolPart part = b.beginPart(labelName(label));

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
        const uint32_t base = (uint32_t)b.vertices.size() - part.vertexStart;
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
          b.vertices.push_back(v);
        }
        for (int i = 1; i <= tri->NbTriangles(); i++) {
          int a, bb, c;
          tri->Triangle(i).Get(a, bb, c);
          if (reversed) std::swap(bb, c);
          b.indices.insert(b.indices.end(), {base + a - 1, base + bb - 1, base + c - 1});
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
          b.edgeVertices.insert(b.edgeVertices.end(), {(float)p0.X(), (float)p0.Y(), (float)p0.Z(), (float)p1.X(),
                                                       (float)p1.Y(), (float)p1.Z()});
        }
      }
    }

    uint32_t index = b.finishPart(part);
    partByEntry.emplace(entry.ToCString(), index);
    return index;
  }

  // Adds `shapeLabel` (an assembly or part prototype) as a node. `nameLabel` carries the
  // occurrence name, `location` the placement relative to the parent node. Subtrees without
  // geometry are dropped, and an assembly holding a single part becomes that part, so
  // exporters' wrapper products (KiCad components, single-body products) read as one node.
  void addNode(const TDF_Label& shapeLabel, const TDF_Label& nameLabel, const TopLoc_Location& location,
               uint32_t parent, uint32_t depth) {
    std::string name = displayName(nameLabel);
    if (name.empty()) name = displayName(shapeLabel);
    const Affine local = toAffine(location.Transformation());
    const uint32_t index = b.pushNode(name, local, parent, depth);

    if (XCAFDoc_ShapeTool::IsAssembly(shapeLabel)) {
      NCollection_Sequence<TDF_Label> components;
      XCAFDoc_ShapeTool::GetComponents(shapeLabel, components, false);
      for (const TDF_Label& component : components) {
        TDF_Label referred;
        if (!XCAFDoc_ShapeTool::GetReferredShape(component, referred)) continue;
        addNode(referred, component, XCAFDoc_ShapeTool::GetLocation(component), index, depth + 1);
      }
      b.collapseSingleLeaf(index, local);
    } else {
      uint32_t part = addPart(shapeLabel);
      if (b.parts[part].vertexCount > 0) b.nodes[index].part = part;
    }

    if (b.nodes[index].part == SMOL_NONE && b.nodes[index].childCount == 0) {
      b.dropLastNode();  // nothing to show below this node; it is the last one pushed
      return;
    }
    b.commitNode(index);
  }

  // Occurrence or product name; XCAF's generated reference names ("=>[0:1:1:3]") count as none.
  static std::string displayName(const TDF_Label& label) {
    std::string name = labelName(label);
    // "Open CASCADE STEP translator 7.9 1" is what OCCT writes for unnamed products.
    if (name.rfind("=>[", 0) == 0 || name.rfind("Open CASCADE STEP translator", 0) == 0) return {};
    return name;
  }
};

}  // namespace

void importStep(const MappedFile& input, const SmolImportOptions& options, BlobBuilder& builder) {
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

  XcafReader r{options, builder, {}};
  NCollection_Sequence<TDF_Label> roots;
  XCAFDoc_DocumentTool::ShapeTool(doc->Main())->GetFreeShapes(roots);
  for (const TDF_Label& root : roots) r.addNode(root, root, TopLoc_Location(), SMOL_NONE, 0);
  app->Close(doc);
  builder.finish("STEP file has no surfaces to show");
}

}  // namespace smol
