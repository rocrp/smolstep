// step-probe: measure what SmolStep's core will do with a STEP file.
// Reads with XCAF (tree, names, colors), meshes each unique part once, copies triangles and
// edge polylines into flat buffers, drops the OCCT document, and reports time and memory.
#include <BRepBndLib.hxx>
#include <BRepMesh_IncrementalMesh.hxx>
#include <BRep_Tool.hxx>
#include <Bnd_Box.hxx>
#include <IFSelect_ReturnStatus.hxx>
#include <Poly_PolygonOnTriangulation.hxx>
#include <Poly_Triangulation.hxx>
#include <STEPCAFControl_Reader.hxx>
#include <TDF_Label.hxx>
#include <NCollection_Sequence.hxx>
#include <NCollection_IndexedDataMap.hxx>
#include <TopTools_ListOfShape.hxx>
#include <TopTools_ShapeMapHasher.hxx>
#include <XCAFPrs_Style.hxx>
#include <TDataStd_Name.hxx>
#include <TDocStd_Document.hxx>
#include <TopExp.hxx>
#include <TopExp_Explorer.hxx>
#include <TopoDS.hxx>
#include <UnitsMethods_LengthUnit.hxx>
#include <XCAFApp_Application.hxx>
#include <XCAFDoc_DocumentTool.hxx>
#include <XCAFDoc_ShapeTool.hxx>
#include <XCAFPrs.hxx>

#include <mach/mach.h>
#include <malloc/malloc.h>
#include <sys/resource.h>
#include <unistd.h>

#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <map>
#include <string>
#include <vector>

namespace {

double mib(double bytes) { return bytes / (1024.0 * 1024.0); }

// Physical footprint: what Activity Monitor shows as Memory and what jetsam limits count.
double residentBytes() {
  task_vm_info_data_t info{};
  mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
  if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) return -1;
  return (double)info.phys_footprint;
}

double mallocInUse() {
  malloc_statistics_t st{};
  malloc_zone_statistics(nullptr, &st);
  return (double)st.size_in_use;
}

double peakBytes() {
  rusage ru{};
  getrusage(RUSAGE_SELF, &ru);
  return (double)ru.ru_maxrss;  // bytes on macOS
}

using Clock = std::chrono::steady_clock;
double secondsSince(Clock::time_point t) { return std::chrono::duration<double>(Clock::now() - t).count(); }

struct Buffers {
  std::vector<float> positions;   // xyz per vertex
  std::vector<float> normals;     // xyz per vertex
  std::vector<uint32_t> indices;  // 3 per triangle
  std::vector<float> edgePoints;  // xyz per point, polylines
  std::vector<uint32_t> edgeStarts;
  size_t bytes() const {
    return positions.size() * 4 + normals.size() * 4 + indices.size() * 4 + edgePoints.size() * 4 +
           edgeStarts.size() * 4;
  }
};

struct Stats {
  int assemblies = 0, instances = 0, maxDepth = 0;
};

void walk(const Handle(XCAFDoc_ShapeTool) & tool, const TDF_Label& label, int depth, Stats& st,
          std::map<int, std::pair<TDF_Label, int>>& parts) {
  st.maxDepth = std::max(st.maxDepth, depth);
  if (XCAFDoc_ShapeTool::IsAssembly(label)) {
    st.assemblies++;
    NCollection_Sequence<TDF_Label> comps;
    XCAFDoc_ShapeTool::GetComponents(label, comps, false);
    for (const TDF_Label& comp : comps) {
      TDF_Label ref;
      if (XCAFDoc_ShapeTool::GetReferredShape(comp, ref)) walk(tool, ref, depth + 1, st, parts);
    }
    return;
  }
  st.instances++;
  int tag = label.Tag();
  auto it = parts.find(tag);
  if (it == parts.end())
    parts.emplace(tag, std::make_pair(label, 1));
  else
    it->second.second++;
}

}  // namespace

int main(int argc, char** argv) {
  if (argc < 2) {
    std::fprintf(stderr, "usage: step-probe FILE.step [relative-deflection=0.001] [angular-rad=0.35]\n");
    return 2;
  }
  const char* path = argv[1];
  const double relDefl = argc > 2 ? std::atof(argv[2]) : 0.001;
  const double angDefl = argc > 3 ? std::atof(argv[3]) : 0.35;
  std::printf("file: %s\nfp_start_mib: %.1f\n", path, mib(residentBytes()));

  Buffers buf;
  Stats st;
  size_t prototypes = 0, faces = 0, coloredFaces = 0, nullTriFaces = 0, styledShapes = 0;
  {
    Handle(XCAFApp_Application) app = XCAFApp_Application::GetApplication();
    Handle(TDocStd_Document) doc;
    app->NewDocument("BinXCAF", doc);
    XCAFDoc_DocumentTool::SetLengthUnit(doc, 1.0, UnitsMethods_LengthUnit_Millimeter);

    auto t0 = Clock::now();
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
      if (reader.ReadFile(path) != IFSelect_RetDone) {
        std::fprintf(stderr, "error: cannot read %s\n", path);
        return 1;
      }
      std::printf("read_s: %.3f\nfp_after_read_mib: %.1f\n", secondsSince(t0), mib(residentBytes()));
      auto t1 = Clock::now();
      if (!reader.Transfer(doc)) {
        std::fprintf(stderr, "error: transfer failed for %s\n", path);
        return 1;
      }
      std::printf("transfer_s: %.3f\nfp_after_transfer_mib: %.1f\n", secondsSince(t1), mib(residentBytes()));
    }
    std::printf("fp_after_reader_freed_mib: %.1f\n", mib(residentBytes()));

    Handle(XCAFDoc_ShapeTool) tool = XCAFDoc_DocumentTool::ShapeTool(doc->Main());
    NCollection_Sequence<TDF_Label> roots;
    tool->GetFreeShapes(roots);
    std::map<int, std::pair<TDF_Label, int>> parts;
    for (const TDF_Label& r : roots) walk(tool, r, 0, st, parts);
    prototypes = parts.size();

    auto t2 = Clock::now();
    for (auto& [tag, entry] : parts) {
      TopoDS_Shape shape = XCAFDoc_ShapeTool::GetShape(entry.first);
      if (shape.IsNull()) continue;
      Bnd_Box box;
      BRepBndLib::Add(shape, box);
      double diag = box.IsVoid() ? 1.0 : std::sqrt(box.SquareExtent());
      double lin = std::max(diag * relDefl, 0.001);
      BRepMesh_IncrementalMesh mesher(shape, lin, false, angDefl, std::getenv("PROBE_SERIAL") == nullptr);
      if (std::getenv("PROBE_VERBOSE")) {
        int nf = 0;
        for (TopExp_Explorer ex(shape, TopAbs_FACE); ex.More(); ex.Next()) nf++;
        Handle(TDataStd_Name) name;
        std::string n = entry.first.FindAttribute(TDataStd_Name::GetID(), name)
                            ? TCollection_AsciiString(name->Get()).ToCString() : "?";
        std::fprintf(stderr, "  part %-40s faces %5d diag %8.2f fp %.1f\n", n.c_str(), nf, diag, mib(residentBytes()));
      }
    }
    std::printf("mesh_s: %.3f\nfp_after_mesh_mib: %.1f\nmalloc_in_use_after_mesh_mib: %.1f\n", secondsSince(t2), mib(residentBytes()), mib(mallocInUse()));
    malloc_zone_pressure_relief(nullptr, 0);
    std::printf("fp_after_mesh_relief_mib: %.1f\n", mib(residentBytes()));

    auto t3 = Clock::now();
    for (auto& [tag, entry] : parts) {
      TopoDS_Shape shape = XCAFDoc_ShapeTool::GetShape(entry.first);
      if (shape.IsNull()) continue;
      NCollection_IndexedDataMap<TopoDS_Shape, XCAFPrs_Style, TopTools_ShapeMapHasher> styles;
      XCAFPrs::CollectStyleSettings(entry.first, TopLoc_Location(), styles);
      for (int si = 1; si <= styles.Extent(); si++)
        if (styles(si).IsSetColorSurf()) styledShapes++;
      for (TopExp_Explorer ex(shape, TopAbs_FACE); ex.More(); ex.Next()) {
        const TopoDS_Face& face = TopoDS::Face(ex.Current());
        faces++;
        if (styles.Contains(face)) coloredFaces++;
        TopLoc_Location loc;
        Handle(Poly_Triangulation) tri = BRep_Tool::Triangulation(face, loc);
        if (tri.IsNull()) {
          nullTriFaces++;
          continue;
        }
        if (!tri->HasNormals()) tri->ComputeNormals();
        const gp_Trsf trsf = loc.Transformation();
        const uint32_t base = (uint32_t)(buf.positions.size() / 3);
        for (int i = 1; i <= tri->NbNodes(); i++) {
          gp_Pnt p = tri->Node(i).Transformed(trsf);
          gp_Dir n = tri->Normal(i).Transformed(trsf);
          buf.positions.insert(buf.positions.end(), {(float)p.X(), (float)p.Y(), (float)p.Z()});
          buf.normals.insert(buf.normals.end(), {(float)n.X(), (float)n.Y(), (float)n.Z()});
        }
        const bool reversed = face.Orientation() == TopAbs_REVERSED;
        for (int i = 1; i <= tri->NbTriangles(); i++) {
          int a, b, c;
          tri->Triangle(i).Get(a, b, c);
          if (reversed) std::swap(b, c);
          buf.indices.insert(buf.indices.end(), {base + a - 1, base + b - 1, base + c - 1});
        }
      }
      // Feature edges: each edge once, from the triangulation of one adjacent face.
      NCollection_IndexedDataMap<TopoDS_Shape, NCollection_List<TopoDS_Shape>, TopTools_ShapeMapHasher> edgeFaces;
      TopExp::MapShapesAndAncestors(shape, TopAbs_EDGE, TopAbs_FACE, edgeFaces);
      for (int i = 1; i <= edgeFaces.Extent(); i++) {
        const TopoDS_Edge& edge = TopoDS::Edge(edgeFaces.FindKey(i));
        if (BRep_Tool::Degenerated(edge) || edgeFaces(i).IsEmpty()) continue;
        const TopoDS_Face& face = TopoDS::Face(edgeFaces(i).First());
        TopLoc_Location loc;
        Handle(Poly_Triangulation) tri = BRep_Tool::Triangulation(face, loc);
        if (tri.IsNull()) continue;
        Handle(Poly_PolygonOnTriangulation) poly = BRep_Tool::PolygonOnTriangulation(edge, tri, loc);
        if (poly.IsNull()) continue;
        const gp_Trsf trsf = loc.Transformation();
        buf.edgeStarts.push_back((uint32_t)(buf.edgePoints.size() / 3));
        const auto& nodes = poly->Nodes();
        for (int k = nodes.Lower(); k <= nodes.Upper(); k++) {
          gp_Pnt p = tri->Node(nodes(k)).Transformed(trsf);
          buf.edgePoints.insert(buf.edgePoints.end(), {(float)p.X(), (float)p.Y(), (float)p.Z()});
        }
      }
    }
    std::printf("extract_s: %.3f\nfp_after_extract_mib: %.1f\n", secondsSince(t3), mib(residentBytes()));
    std::printf("total_s: %.3f\n", secondsSince(t0));
    app->Close(doc);
  }
  malloc_zone_pressure_relief(nullptr, 0);

  std::printf("assemblies: %d\ninstances: %d\nunique_parts: %zu\nmax_depth: %d\n", st.assemblies,
              st.instances, prototypes, st.maxDepth);
  std::printf("faces: %zu\ncolored_faces: %zu\nstyled_shapes: %zu\nunmeshed_faces: %zu\n", faces, coloredFaces, styledShapes, nullTriFaces);
  std::printf("triangles: %zu\nvertices: %zu\nedge_polylines: %zu\nedge_points: %zu\n", buf.indices.size() / 3,
              buf.positions.size() / 3, buf.edgeStarts.size(), buf.edgePoints.size() / 3);
  std::printf("malloc_in_use_end_mib: %.1f\n", mib(mallocInUse()));
  std::printf("buffers_mib: %.1f\nfp_after_doc_closed_mib: %.1f\npeak_fp_mib: %.1f\n", mib(buf.bytes()),
              mib(residentBytes()), mib(peakBytes()));
  if (std::getenv("PROBE_PAUSE")) {
    std::fflush(stdout);
    pause();
  }
  return 0;
}
