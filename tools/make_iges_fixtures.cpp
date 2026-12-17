// make-iges-fixtures DIR: write the IGES test fixtures with OpenCascade.
//   inch_assembly.igs  in inches: an assembly of a red plate 4 x 2 x 0.25 in and two blue pins,
//                      which OpenCascade writes as one named group, and a separate green shim
//   surfaces.igs       surfaces only, no solid: a 30 x 20 mm rectangle and a 10 mm cylinder wall
// The files are committed; rerun only to change them (`just iges-fixtures`). Reruns may
// reorder name and color entities.
#include <BRepBuilderAPI_MakeFace.hxx>
#include <BRepPrimAPI_MakeBox.hxx>
#include <BRepPrimAPI_MakeCylinder.hxx>
#include <BRep_Builder.hxx>
#include <Geom_CylindricalSurface.hxx>
#include <IGESCAFControl_Writer.hxx>
#include <IGESControl_Controller.hxx>
#include <IGESData_IGESModel.hxx>
#include <Interface_Static.hxx>
#include <TCollection_HAsciiString.hxx>
#include <Quantity_Color.hxx>
#include <TDataStd_Name.hxx>
#include <TDocStd_Document.hxx>
#include <TopoDS_Compound.hxx>
#include <UnitsMethods_LengthUnit.hxx>
#include <XCAFApp_Application.hxx>
#include <XCAFDoc_ColorTool.hxx>
#include <XCAFDoc_DocumentTool.hxx>
#include <XCAFDoc_ShapeTool.hxx>
#include <gp_Ax3.hxx>
#include <gp_Pln.hxx>

#include <cstdio>
#include <string>

static Handle(TDocStd_Document) newDocument(UnitsMethods_LengthUnit unit) {
  Handle(TDocStd_Document) doc;
  XCAFApp_Application::GetApplication()->NewDocument("BinXCAF", doc);
  XCAFDoc_DocumentTool::SetLengthUnit(doc, 1.0, unit);
  return doc;
}

// brep: 1 writes B-rep solids (MSBO), 0 trimmed surfaces as older CAD tools do.
static void write(const Handle(TDocStd_Document)& doc, const std::string& path, const char* unit, int brep) {
  IGESControl_Controller::Init();
  Interface_Static::SetCVal("write.iges.unit", unit);
  Interface_Static::SetIVal("write.iges.brep.mode", brep);
  IGESCAFControl_Writer writer;
  if (!writer.Transfer(doc)) {
    std::fprintf(stderr, "cannot transfer %s\n", path.c_str());
    std::exit(1);
  }
  // Fixed author and dates instead of the login name and the time, so reruns are identical.
  IGESData_GlobalSection& header = writer.Model()->ChangeGlobalSection();
  header.SetAuthorName(new TCollection_HAsciiString("SmolStep"));
  header.SetCompanyName(new TCollection_HAsciiString(""));
  header.SetDate(new TCollection_HAsciiString("20261217.000000"));
  header.SetLastChangeDate(new TCollection_HAsciiString("20261217.000000"));
  if (!writer.Write(path.c_str())) {
    std::fprintf(stderr, "cannot write %s\n", path.c_str());
    std::exit(1);
  }
}

int main(int argc, char** argv) {
  if (argc != 2) {
    std::fprintf(stderr, "usage: make-iges-fixtures DIR\n");
    return 2;
  }
  const std::string dir = argv[1];

  {
    Handle(TDocStd_Document) doc = newDocument(UnitsMethods_LengthUnit_Inch);
    Handle(XCAFDoc_ShapeTool) shapes = XCAFDoc_DocumentTool::ShapeTool(doc->Main());
    Handle(XCAFDoc_ColorTool) colors = XCAFDoc_DocumentTool::ColorTool(doc->Main());
    TDF_Label assembly = shapes->NewShape();
    TDataStd_Name::Set(assembly, "BRACKET");
    TDF_Label plate = shapes->AddShape(BRepPrimAPI_MakeBox(4, 2, 0.25).Shape(), false);
    TDataStd_Name::Set(plate, "PLATE");
    colors->SetColor(plate, Quantity_Color(1, 0, 0, Quantity_TOC_sRGB), XCAFDoc_ColorSurf);
    TDF_Label pin = shapes->AddShape(BRepPrimAPI_MakeCylinder(0.125, 1).Shape(), false);
    TDataStd_Name::Set(pin, "PIN");
    colors->SetColor(pin, Quantity_Color(0, 0, 1, Quantity_TOC_sRGB), XCAFDoc_ColorSurf);
    gp_Trsf at;
    shapes->AddComponent(assembly, plate, TopLoc_Location(at));
    at.SetTranslation(gp_Vec(0.5, 1, 0.25));
    shapes->AddComponent(assembly, pin, TopLoc_Location(at));
    at.SetTranslation(gp_Vec(3.5, 1, 0.25));
    shapes->AddComponent(assembly, pin, TopLoc_Location(at));
    shapes->UpdateAssemblies();
    TDF_Label shim = shapes->AddShape(BRepPrimAPI_MakeBox(gp_Pnt(5, 0, 0), 1, 1, 0.1).Shape(), false);
    TDataStd_Name::Set(shim, "SHIM");
    colors->SetColor(shim, Quantity_Color(0, 1, 0, Quantity_TOC_sRGB), XCAFDoc_ColorSurf);
    write(doc, dir + "/inch_assembly.igs", "INCH", 1);
  }

  {
    Handle(TDocStd_Document) doc = newDocument(UnitsMethods_LengthUnit_Millimeter);
    Handle(XCAFDoc_ShapeTool) shapes = XCAFDoc_DocumentTool::ShapeTool(doc->Main());
    TopoDS_Face sheet = BRepBuilderAPI_MakeFace(gp_Pln(), 0, 30, 0, 20).Face();
    Handle(Geom_CylindricalSurface) wall = new Geom_CylindricalSurface(gp_Ax3(gp_Pnt(50, 10, 0), gp_Dir(0, 0, 1)), 5);
    TopoDS_Face tube = BRepBuilderAPI_MakeFace(wall, 0, 2 * M_PI, 0, 10, 1e-7).Face();
    TopoDS_Compound both;
    BRep_Builder builder;
    builder.MakeCompound(both);
    builder.Add(both, sheet);
    builder.Add(both, tube);
    TDF_Label label = shapes->AddShape(both, false);
    TDataStd_Name::Set(label, "SURFACES");
    write(doc, dir + "/surfaces.igs", "MM", 0);
  }
  return 0;
}
