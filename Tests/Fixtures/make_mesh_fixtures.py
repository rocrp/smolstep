#!/usr/bin/env python3
"""Write the small 3MF and STL test fixtures next to this script.

Run: python3 Tests/Fixtures/make_mesh_fixtures.py. The files are committed; rerun only to change them.
"""

import struct
import zipfile
from pathlib import Path

HERE = Path(__file__).parent
CORE = "http://schemas.microsoft.com/3dmanufacturing/core/2015/02"
PROD = "http://schemas.microsoft.com/3dmanufacturing/production/2015/06"
CONTENT_TYPES = (
    '<?xml version="1.0" encoding="UTF-8"?>\n'
    '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
    '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
    '<Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/>'
    "</Types>"
)
RELS = (
    '<?xml version="1.0" encoding="UTF-8"?>\n'
    '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
    '<Relationship Target="/3D/3dmodel.model" Id="rel0" '
    'Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/></Relationships>'
)


def box(x0, y0, z0, x1, y1, z1):
    """Vertices and outward-facing triangles of an axis-aligned box."""
    v = [(x, y, z) for z in (z0, z1) for y in (y0, y1) for x in (x0, x1)]
    t = [(0, 2, 3), (0, 3, 1), (4, 5, 7), (4, 7, 6), (0, 1, 5), (0, 5, 4),
         (2, 6, 7), (2, 7, 3), (0, 4, 6), (0, 6, 2), (1, 3, 7), (1, 7, 5)]
    return v, t


def wedge():
    """A triangular prism 10 x 10 x 10 units: a ramp."""
    v = [(0, 0, 0), (10, 0, 0), (0, 0, 10), (0, 10, 0), (10, 10, 0), (0, 10, 10)]
    t = [(0, 1, 2), (3, 5, 4), (0, 4, 1), (0, 3, 4), (0, 5, 3), (0, 2, 5), (1, 5, 2), (1, 4, 5)]
    return v, t


def mesh_xml(v, t, triangle_attrs=lambda i: ""):
    verts = "".join(f'<vertex x="{x}" y="{y}" z="{z}"/>' for x, y, z in v)
    tris = "".join(f'<triangle v1="{a}" v2="{b}" v3="{c}"{triangle_attrs(i)}/>' for i, (a, b, c) in enumerate(t))
    return f"<mesh><vertices>{verts}</vertices><triangles>{tris}</triangles></mesh>"


def package(name, files):
    with zipfile.ZipFile(HERE / name, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("[Content_Types].xml", CONTENT_TYPES)
        z.writestr("_rels/.rels", RELS)
        for path, text in files.items():
            z.writestr(path, text)


def plain():
    """Core spec in centimetres: base material colors, a component object with a mirrored
    copy, and a build item scaled along Z."""
    cube = box(0, 0, 0, 1, 1, 1)
    ramp = wedge()
    model = (
        f'<?xml version="1.0" encoding="UTF-8"?>\n<model unit="centimeter" xmlns="{CORE}"><resources>'
        '<basematerials id="1"><base name="Red" displaycolor="#FF0000"/><base name="Blue" displaycolor="#0000FFFF"/></basematerials>'
        f'<object id="2" type="model" name="Cube" pid="1" pindex="0">{mesh_xml(*cube)}</object>'
        f'<object id="3" type="model" name="Ramp">{mesh_xml([(x / 10, y / 10, z / 10) for x, y, z in ramp[0]], ramp[1], lambda i: " pid=\"1\" p1=\"1\"" if i == 0 else "")}</object>'
        '<object id="4" type="model" name="Pair"><components>'
        '<component objectid="2"/>'
        '<component objectid="2" transform="-1 0 0 0 1 0 0 0 1 3 0 0"/>'
        "</components></object>"
        f'<object id="5" type="support" name="Support">{mesh_xml(*box(0, 0, 0, 9, 9, 9))}</object>'
        "</resources><build>"
        '<item objectid="4"/>'
        '<item objectid="3" transform="1 0 0 0 1 0 0 0 2 5 0 0"/>'
        '<item objectid="5"/>'
        "</build></model>"
    )
    package("plain.3mf", {"3D/3dmodel.model": model})


def bambu():
    """Bambu Studio layout: every object in its own model file behind a component, names and
    extruders in model_settings.config, filament colors in project_settings.config."""
    def sub(objects):
        body = "".join(f'<object id="{i}" type="model">{mesh_xml(*m)}</object>' for i, m in objects)
        return (f'<?xml version="1.0" encoding="UTF-8"?>\n<model unit="millimeter" xmlns="{CORE}" xmlns:p="{PROD}" '
                f'requiredextensions="p"><resources>{body}</resources><build/></model>')

    root = (
        f'<?xml version="1.0" encoding="UTF-8"?>\n<model unit="millimeter" xmlns="{CORE}" xmlns:p="{PROD}" '
        'requiredextensions="p"><resources>'
        '<object id="2" type="model"><components>'
        '<component p:path="/3D/Objects/object_1.model" objectid="1" transform="1 0 0 0 1 0 0 0 1 0 0 0"/>'
        "</components></object>"
        '<object id="6" type="model"><components>'
        '<component p:path="/3D/Objects/object_3.model" objectid="3" transform="1 0 0 0 1 0 0 0 1 0 0 0"/>'
        '<component p:path="/3D/Objects/object_3.model" objectid="4" transform="1 0 0 0 1 0 0 0 1 0 0 5"/>'
        '<component p:path="/3D/Objects/object_3.model" objectid="5" transform="1 0 0 0 1 0 0 0 1 0 0 0"/>'
        "</components></object>"
        '</resources><build>'
        '<item objectid="2" transform="0 1 0 -1 0 0 0 0 1 100 100 0" printable="1"/>'
        '<item objectid="6" transform="1 0 0 0 1 0 0 0 1 150 100 0" printable="1"/>'
        "</build></model>"
    )
    settings = """<?xml version="1.0" encoding="UTF-8"?>
<config>
  <object id="2">
    <metadata key="name" value="Lid"/>
    <metadata key="extruder" value="2"/>
    <part id="1" subtype="normal_part">
      <metadata key="name" value="Lid.stl"/>
    </part>
  </object>
  <object id="6">
    <metadata key="name" value="Base &amp; Insert"/>
    <metadata key="extruder" value="1"/>
    <part id="3" subtype="normal_part"><metadata key="name" value="Body"/></part>
    <part id="4" subtype="normal_part"><metadata key="name" value="Insert"/><metadata key="extruder" value="2"/></part>
    <part id="5" subtype="modifier_part"><metadata key="name" value="Modifier"/></part>
  </object>
  <plate><metadata key="plater_id" value="1"/><model_instance><metadata key="object_id" value="2"/></model_instance></plate>
</config>
"""
    project = '{\n    "filament_colour": [\n        "#FF0000",\n        "#00FF00"\n    ],\n    "layer_height": "0.2"\n}\n'
    package("bambu.3mf", {
        "3D/3dmodel.model": root,
        "3D/Objects/object_1.model": sub([(1, box(0, 0, 0, 40, 20, 2))]),
        "3D/Objects/object_3.model": sub([(3, box(0, 0, 0, 30, 30, 5)), (4, box(10, 10, 0, 20, 20, 3)),
                                          (5, box(0, 0, 0, 30, 30, 1))]),
        "Metadata/model_settings.config": settings,
        "Metadata/project_settings.config": project,
    })


def prusa():
    """PrusaSlicer layout: one mesh per object, split into volumes by triangle range in
    Slic3r_PE_model.config; extruder colors in Slic3r_PE.config."""
    v, t = [], []
    for b in (box(0, 0, 0, 10, 10, 10), box(20, 0, 0, 30, 10, 10), box(0, 0, 0, 30, 10, 1)):
        t += [(a + len(v), b_ + len(v), c + len(v)) for a, b_, c in b[1]]
        v += b[0]
    model = (
        f'<?xml version="1.0" encoding="UTF-8"?>\n<model unit="millimeter" xmlns="{CORE}" '
        'xmlns:slic3rpe="http://schemas.slic3r.org/3mf/2017/06"><metadata name="Application">PrusaSlicer-2.9.0</metadata>'
        f'<resources><object id="1" type="model">{mesh_xml(v, t)}</object></resources>'
        '<build><item objectid="1" transform="1 0 0 0 1 0 0 0 1 100 100 0" printable="1"/></build></model>'
    )
    config = """<?xml version="1.0" encoding="UTF-8"?>
<config>
 <object id="1" instances_count="1">
  <metadata type="object" key="name" value="Twin"/>
  <volume firstid="0" lastid="11">
   <metadata type="volume" key="name" value="Left"/>
   <metadata type="volume" key="volume_type" value="ModelPart"/>
   <metadata type="volume" key="extruder" value="0"/>
  </volume>
  <volume firstid="12" lastid="23">
   <metadata type="volume" key="name" value="Right"/>
   <metadata type="volume" key="volume_type" value="ModelPart"/>
   <metadata type="volume" key="extruder" value="2"/>
  </volume>
  <volume firstid="24" lastid="35">
   <metadata type="volume" key="name" value="Infill modifier"/>
   <metadata type="volume" key="volume_type" value="ParameterModifier"/>
  </volume>
 </object>
</config>
"""
    ini = "; generated by PrusaSlicer 2.9.0\n\n; extruder_colour = #FF0000;\"\"\n; filament_colour = #808080;#0000FF\n"
    package("prusa.3mf", {"3D/3dmodel.model": model, "Metadata/Slic3r_PE_model.config": config,
                          "Metadata/Slic3r_PE.config": ini})


if __name__ == "__main__":
    plain()
    bambu()
    prusa()
