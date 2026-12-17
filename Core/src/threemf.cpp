// 3MF: a ZIP package of XML model files holding triangle meshes, components and build items.
// Reads the core spec, the Production extension (components in other model files), colors
// from base materials and color groups, and the names, parts and filament colors that
// Bambu Studio and PrusaSlicer keep in their own metadata files.
#include "builder.h"

#include <zlib.h>

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <map>
#include <memory>
#include <set>
#include <string>
#include <string_view>
#include <unordered_map>
#include <vector>

namespace smol {
namespace {

[[noreturn]] void fail(const std::string& message) { throw ImportError{SMOL_IMPORT_READ_FAILED, message}; }

uint16_t le16(const char* p) { return (uint16_t)((uint8_t)p[0] | (uint8_t)p[1] << 8); }
uint32_t le32(const char* p) { return (uint32_t)le16(p) | (uint32_t)le16(p + 2) << 16; }
uint64_t le64(const char* p) { return (uint64_t)le32(p) | (uint64_t)le32(p + 4) << 32; }

std::string lower(std::string_view s) {
  std::string r(s);
  for (char& c : r) c = (char)std::tolower((unsigned char)c);
  return r;
}

// Package part names are case-insensitive and may start with a slash.
std::string partKey(std::string_view name) {
  while (!name.empty() && name.front() == '/') name.remove_prefix(1);
  return lower(name);
}

// MARK: - ZIP

class Zip {
 public:
  Zip(const char* data, size_t size) : data_(data), size_(size) { readDirectory(); }

  bool contains(std::string_view name) const { return entries_.count(partKey(name)) != 0; }

  // The uncompressed bytes of an entry; empty when the package has no such entry.
  std::string read(std::string_view name) const {
    auto it = entries_.find(partKey(name));
    if (it == entries_.end()) return {};
    const Entry& e = it->second;
    if (e.localOffset + 30 > size_ || le32(data_ + e.localOffset) != 0x04034b50) fail("3MF package is damaged");
    uint64_t start = e.localOffset + 30 + le16(data_ + e.localOffset + 26) + le16(data_ + e.localOffset + 28);
    if (start + e.compressedSize > size_) fail("3MF package is truncated");
    if (e.size >= UINT32_MAX || e.compressedSize >= UINT32_MAX) fail("3MF package holds a model file over 4 GB");
    std::string out(e.size, '\0');
    if (e.method == 0) {
      if (e.compressedSize != e.size) fail("3MF package is damaged");
      std::memcpy(out.data(), data_ + start, e.size);
      return out;
    }
    if (e.method != 8) fail("3MF package uses an unsupported compression method");
    z_stream z{};
    if (inflateInit2(&z, -MAX_WBITS) != Z_OK) fail("cannot start decompression");
    z.next_in = (Bytef*)(data_ + start);
    z.avail_in = (uInt)e.compressedSize;
    z.next_out = (Bytef*)out.data();
    z.avail_out = (uInt)e.size;
    int status = inflate(&z, Z_FINISH);
    inflateEnd(&z);
    if (status != Z_STREAM_END || z.total_out != e.size) fail("3MF package is damaged");
    return out;
  }

 private:
  struct Entry {
    uint16_t method;
    uint64_t compressedSize, size, localOffset;
  };
  const char* data_;
  size_t size_;
  std::unordered_map<std::string, Entry> entries_;

  void readDirectory() {
    // End of central directory: the last record with its signature, within 64 KB of the end.
    if (size_ < 22) fail("3MF package is truncated");
    size_t eocd = SIZE_MAX;
    for (size_t i = size_ - 22 + 1; i-- > (size_ > 22 + 65535 ? size_ - 22 - 65535 : 0);) {
      if (le32(data_ + i) == 0x06054b50) {
        eocd = i;
        break;
      }
    }
    if (eocd == SIZE_MAX) fail("3MF package has no ZIP directory");
    uint64_t count = le16(data_ + eocd + 10), offset = le32(data_ + eocd + 16);
    if (eocd >= 20 && le32(data_ + eocd - 20) == 0x07064b50) {  // ZIP64 locator
      uint64_t z64 = le64(data_ + eocd - 20 + 8);
      if (z64 + 56 > size_ || le32(data_ + z64) != 0x06064b50) fail("3MF package has a damaged ZIP64 directory");
      count = le64(data_ + z64 + 32);
      offset = le64(data_ + z64 + 48);
    }
    uint64_t p = offset;
    for (uint64_t n = 0; n < count; n++) {
      if (p + 46 > size_ || le32(data_ + p) != 0x02014b50) fail("3MF package has a damaged ZIP directory");
      const char* h = data_ + p;
      Entry e{le16(h + 10), le32(h + 20), le32(h + 24), le32(h + 42)};
      uint16_t nameLength = le16(h + 28), extraLength = le16(h + 30), commentLength = le16(h + 32);
      if (p + 46 + nameLength + extraLength > size_) fail("3MF package has a damaged ZIP directory");
      std::string_view name(h + 46, nameLength);
      // ZIP64 extra field: the sizes and offset that did not fit, in this order.
      const char* x = h + 46 + nameLength;
      for (const char* xe = x + extraLength; x + 4 <= xe;) {
        uint16_t id = le16(x), length = le16(x + 2);
        const char* f = x + 4;
        if (id == 0x0001) {
          for (uint64_t* field : {&e.size, &e.compressedSize, &e.localOffset}) {
            if (*field != 0xFFFFFFFFu || f + 8 > x + 4 + length) continue;
            *field = le64(f);
            f += 8;
          }
        }
        x += 4 + length;
      }
      entries_[partKey(name)] = e;
      p += 46 + nameLength + extraLength + commentLength;
    }
  }
};

// MARK: - XML

// A minimal pull parser for the XML that 3MF writers produce: elements and attributes, no
// DTDs. Names are reported without namespace prefixes.
class Xml {
 public:
  struct Tag {
    std::string_view name;
    bool closing = false;      // </name>
    bool selfClosing = false;  // <name/>
    std::vector<std::pair<std::string_view, std::string_view>> attributes;  // raw values

    std::string_view raw(std::string_view key) const {
      for (const auto& [k, v] : attributes)
        if (k == key) return v;
      return {};
    }
    bool has(std::string_view key) const {
      for (const auto& a : attributes)
        if (a.first == key) return true;
      return false;
    }
    std::string text(std::string_view key) const { return decode(raw(key)); }
  };

  explicit Xml(std::string_view doc) : p_(doc.data()), end_(doc.data() + doc.size()) {}

  bool next(Tag& tag) {
    for (;;) {
      p_ = (const char*)std::memchr(p_, '<', end_ - p_);
      if (!p_) return false;
      if (startsWith("<?")) {
        skipPast("?>");
      } else if (startsWith("<!--")) {
        skipPast("-->");
      } else if (startsWith("<![CDATA[")) {
        skipPast("]]>");
      } else if (startsWith("<!")) {
        skipPast(">");
      } else {
        break;
      }
    }
    p_++;
    tag.closing = p_ < end_ && *p_ == '/';
    if (tag.closing) p_++;
    tag.name = localName(readName());
    tag.selfClosing = false;
    tag.attributes.clear();
    for (;;) {
      while (p_ < end_ && std::isspace((unsigned char)*p_)) p_++;
      if (p_ >= end_) fail("3MF model XML is truncated");
      if (*p_ == '>') {
        p_++;
        return true;
      }
      if (*p_ == '/') {
        tag.selfClosing = true;
        p_++;
        continue;
      }
      std::string_view key = localName(readName());
      while (p_ < end_ && std::isspace((unsigned char)*p_)) p_++;
      if (p_ >= end_ || *p_ != '=') fail("3MF model XML is malformed");
      p_++;
      while (p_ < end_ && std::isspace((unsigned char)*p_)) p_++;
      if (p_ >= end_ || (*p_ != '"' && *p_ != '\'')) fail("3MF model XML is malformed");
      char quote = *p_++;
      const char* close = (const char*)std::memchr(p_, quote, end_ - p_);
      if (!close) fail("3MF model XML is truncated");
      tag.attributes.emplace_back(key, std::string_view(p_, close - p_));
      p_ = close + 1;
    }
  }

  static std::string decode(std::string_view s) {
    std::string out;
    out.reserve(s.size());
    for (size_t i = 0; i < s.size(); i++) {
      if (s[i] != '&') {
        out += s[i];
        continue;
      }
      size_t semi = s.find(';', i);
      if (semi == std::string_view::npos) {
        out += s[i];
        continue;
      }
      std::string_view entity = s.substr(i + 1, semi - i - 1);
      uint32_t cp = 0;
      if (entity == "amp") cp = '&';
      else if (entity == "lt") cp = '<';
      else if (entity == "gt") cp = '>';
      else if (entity == "quot") cp = '"';
      else if (entity == "apos") cp = '\'';
      else if (entity.size() > 1 && entity[0] == '#')
        cp = (uint32_t)std::strtoul(std::string(entity.substr(entity[1] == 'x' ? 2 : 1)).c_str(), nullptr,
                                    entity[1] == 'x' ? 16 : 10);
      if (cp == 0 || cp > 0x10FFFF) {
        out += s[i];
        continue;
      }
      // UTF-8: a lead byte, then 6 bits per continuation byte.
      int extra = cp < 0x80 ? 0 : cp < 0x800 ? 1 : cp < 0x10000 ? 2 : 3;
      static const uint8_t lead[] = {0x00, 0xC0, 0xE0, 0xF0};
      out += (char)(lead[extra] | cp >> (6 * extra));
      for (int k = extra - 1; k >= 0; k--) out += (char)(0x80 | (cp >> (6 * k) & 0x3F));
      i = semi;
    }
    return out;
  }

 private:
  const char* p_;
  const char* end_;

  bool startsWith(const char* s) const {
    size_t n = std::strlen(s);
    return (size_t)(end_ - p_) >= n && std::memcmp(p_, s, n) == 0;
  }
  void skipPast(const char* s) {
    std::string_view rest(p_, end_ - p_);
    size_t at = rest.find(s);
    p_ = at == std::string_view::npos ? end_ : p_ + at + std::strlen(s);
  }
  std::string_view readName() {
    const char* start = p_;
    while (p_ < end_ && !std::isspace((unsigned char)*p_) && *p_ != '/' && *p_ != '>' && *p_ != '=') p_++;
    return {start, (size_t)(p_ - start)};
  }
  static std::string_view localName(std::string_view name) {
    size_t colon = name.find(':');
    return colon == std::string_view::npos ? name : name.substr(colon + 1);
  }
};

double number(std::string_view s, double fallback = 0) {
  if (s.empty()) return fallback;
  // Attribute values end at a quote, which stops strtod; the service runs in the C locale.
  char* end = nullptr;
  double v = std::strtod(s.data(), &end);
  return end == s.data() ? fallback : v;
}

long integer(std::string_view s, long fallback = -1) {
  if (s.empty()) return fallback;
  char* end = nullptr;
  long v = std::strtol(s.data(), &end, 10);
  return end == s.data() ? fallback : v;
}

// "#RRGGBB" or "#RRGGBBAA" as a packed color; 0 when it is not one.
uint32_t parseColor(std::string_view s) {
  while (!s.empty() && std::isspace((unsigned char)s.front())) s.remove_prefix(1);
  while (!s.empty() && std::isspace((unsigned char)s.back())) s.remove_suffix(1);
  if (s.empty() || s[0] != '#' || (s.size() != 7 && s.size() != 9)) return 0;
  uint32_t v = 0;
  for (char c : s.substr(1)) {
    if (!std::isxdigit((unsigned char)c)) return 0;
    v = v << 4 | (uint32_t)(std::isdigit((unsigned char)c) ? c - '0' : std::tolower((unsigned char)c) - 'a' + 10);
  }
  if (s.size() == 7) v = v << 8 | 0xFF;  // opaque
  auto channel = [&](int shift) { return (v >> shift & 0xFF) / 255.0; };
  return packColor(channel(24), channel(16), channel(8), channel(0));
}

// A 3MF transform: "m00 m01 m02 m10 m11 m12 m20 m21 m22 m30 m31 m32", a 4x3 matrix applied to
// row vectors (p' = [x y z 1] * M), so it is the transpose of Affine's rows.
Affine parseTransform(std::string_view s, double unitScale) {
  Affine a;
  if (s.empty()) return a;
  double v[12];
  const char* p = s.data();
  const char* end = s.data() + s.size();
  for (double& x : v) {
    while (p < end && std::isspace((unsigned char)*p)) p++;
    char* next = nullptr;
    x = std::strtod(p, &next);
    if (next == p || next > end) fail("3MF transform is malformed");
    p = next;
  }
  for (int row = 0; row < 3; row++) {
    for (int col = 0; col < 3; col++) a.m[row][col] = v[col * 3 + row];
    a.m[row][3] = v[9 + row] * unitScale;
  }
  return a;
}

double unitScale(std::string_view unit) {
  if (unit.empty() || unit == "millimeter") return 1;
  if (unit == "micron") return 0.001;
  if (unit == "centimeter") return 10;
  if (unit == "inch") return 25.4;
  if (unit == "foot") return 304.8;
  if (unit == "meter") return 1000;
  fail("3MF model has an unknown unit: " + std::string(unit));
}

// MARK: - Model files

struct Triangle {
  uint32_t v[3];
  long pid = -1;  // property group, -1 for the object's
  long p[3] = {-1, -1, -1};
};

struct Component {
  long objectId;
  std::string path;  // model file, normalized
  Affine transform;
};

struct Object {
  long id = -1;
  std::string name;
  std::string type;
  long pid = -1, pindex = -1;
  std::vector<float> vertices;  // millimetres
  std::vector<Triangle> triangles;
  std::vector<Component> components;
  bool hasMesh = false;
};

struct ModelFile {
  std::string path;
  std::map<long, Object> objects;
  std::map<long, std::vector<uint32_t>> colorGroups;  // base materials and color groups by id
  std::vector<Component> build;                      // only read from the root model
};

ModelFile parseModel(const std::string& path, const std::string& xml) {
  ModelFile model;
  model.path = path;
  Xml parser(xml);
  Xml::Tag tag;
  double scale = 1;
  Object* object = nullptr;
  std::vector<uint32_t>* group = nullptr;
  bool inBuild = false;
  while (parser.next(tag)) {
    const std::string_view name = tag.name;
    if (tag.closing) {
      if (name == "object") object = nullptr;
      else if (name == "basematerials" || name == "colorgroup") group = nullptr;
      else if (name == "build") inBuild = false;
      continue;
    }
    if (name == "vertex" && object) {
      object->vertices.insert(object->vertices.end(), {(float)(number(tag.raw("x")) * scale),
                                                       (float)(number(tag.raw("y")) * scale),
                                                       (float)(number(tag.raw("z")) * scale)});
    } else if (name == "triangle" && object) {
      Triangle t;
      for (int k = 0; k < 3; k++) {
        long v = integer(tag.raw(k == 0 ? "v1" : k == 1 ? "v2" : "v3"));
        if (v < 0) fail("3MF triangle has a missing or negative vertex index");
        t.v[k] = (uint32_t)v;
      }
      t.pid = integer(tag.raw("pid"));
      t.p[0] = integer(tag.raw("p1"));
      t.p[1] = integer(tag.raw("p2"), t.p[0]);
      t.p[2] = integer(tag.raw("p3"), t.p[0]);
      object->triangles.push_back(t);
    } else if (name == "model") {
      scale = unitScale(tag.raw("unit"));
    } else if (name == "object") {
      long id = integer(tag.raw("id"));
      object = &model.objects[id];
      object->id = id;
      object->name = tag.text("name");
      object->type = tag.text("type");
      object->pid = integer(tag.raw("pid"));
      object->pindex = integer(tag.raw("pindex"));
      if (tag.selfClosing) object = nullptr;
    } else if (name == "mesh" && object) {
      object->hasMesh = true;
    } else if (name == "component" && object) {
      std::string p = tag.has("path") ? partKey(tag.text("path")) : path;
      object->components.push_back({integer(tag.raw("objectid")), p, parseTransform(tag.raw("transform"), scale)});
    } else if (name == "basematerials" || name == "colorgroup") {
      group = &model.colorGroups[integer(tag.raw("id"))];
      if (tag.selfClosing) group = nullptr;
    } else if (name == "base" && group) {
      group->push_back(parseColor(tag.raw("displaycolor")));
    } else if (name == "color" && group) {
      group->push_back(parseColor(tag.raw("color")));
    } else if (name == "build") {
      inBuild = !tag.selfClosing;
    } else if (name == "item" && inBuild) {
      std::string p = tag.has("path") ? partKey(tag.text("path")) : path;
      model.build.push_back({integer(tag.raw("objectid")), p, parseTransform(tag.raw("transform"), scale)});
    }
  }
  return model;
}

// MARK: - Slicer metadata

// Bambu Studio and OrcaSlicer: Metadata/model_settings.config names objects and their parts
// (by the component's object id) and gives each an extruder; filament colors are in
// Metadata/project_settings.config.
// PrusaSlicer: Metadata/Slic3r_PE_model.config names objects and splits each object's mesh
// into volumes by triangle range; extruder colors are in Metadata/Slic3r_PE.config.
struct SlicerVolume {
  long firstTriangle = 0, lastTriangle = -1;
  std::string name;
  bool printable = true;  // not a modifier, negative volume or support blocker/enforcer
  long extruder = 0;      // 1-based, 0 for the object's
};

struct SlicerObject {
  std::string name;
  long extruder = 0;
  std::vector<SlicerVolume> volumes;  // PrusaSlicer
};

struct SlicerMetadata {
  std::map<long, SlicerObject> objects;      // by root model object id
  std::map<long, SlicerVolume> bambuParts;   // by the component's object id
  std::vector<uint32_t> extruderColors;      // index 0 is extruder 1

  // Extruder 0 means "not set", which slicers print with the first one.
  uint32_t color(long extruder) const {
    if (extruder < 1) extruder = 1;
    if ((size_t)extruder > extruderColors.size()) return 0;
    return extruderColors[extruder - 1];
  }
};

std::vector<uint32_t> colorList(std::string_view text, std::string_view separators) {
  std::vector<uint32_t> colors;
  size_t i = 0;
  while (i < text.size()) {
    size_t j = text.find_first_of(separators, i);
    if (j == std::string_view::npos) j = text.size();
    colors.push_back(parseColor(text.substr(i, j - i)));
    i = j + 1;
  }
  return colors;
}

// The value of `"key": [ "a", "b" ]` in a JSON text, as strings. Enough for Bambu's settings.
std::vector<std::string> jsonStrings(std::string_view json, std::string_view key) {
  std::vector<std::string> out;
  std::string quoted = "\"" + std::string(key) + "\"";
  size_t at = json.find(quoted);
  if (at == std::string_view::npos) return out;
  size_t open = json.find('[', at), close = json.find(']', at);
  if (open == std::string_view::npos || close == std::string_view::npos || close < open) return out;
  std::string_view list = json.substr(open + 1, close - open - 1);
  for (size_t i = list.find('"'); i != std::string_view::npos; i = list.find('"', i)) {
    size_t end = list.find('"', i + 1);
    if (end == std::string_view::npos) break;
    out.emplace_back(list.substr(i + 1, end - i - 1));
    i = end + 1;
  }
  return out;
}

// `; key = value` line of a PrusaSlicer config.
std::string iniValue(std::string_view text, std::string_view key) {
  std::string needle = "; " + std::string(key) + " = ";
  size_t at = text.find(needle);
  if (at == std::string_view::npos) return {};
  size_t start = at + needle.size(), end = text.find('\n', start);
  return std::string(text.substr(start, end == std::string_view::npos ? std::string_view::npos : end - start));
}

SlicerMetadata readSlicerMetadata(const Zip& zip) {
  SlicerMetadata meta;
  if (std::string config = zip.read("Metadata/model_settings.config"); !config.empty()) {
    Xml parser(config);
    Xml::Tag tag;
    SlicerObject* object = nullptr;
    SlicerVolume* part = nullptr;
    while (parser.next(tag)) {
      if (tag.closing) {
        if (tag.name == "object") object = nullptr;
        if (tag.name == "part") part = nullptr;
        continue;
      }
      if (tag.name == "object") {
        object = &meta.objects[integer(tag.raw("id"))];
      } else if (tag.name == "part" && object) {
        part = &meta.bambuParts[integer(tag.raw("id"))];
        std::string subtype = tag.text("subtype");
        part->printable = subtype.empty() || subtype == "normal_part";
      } else if (tag.name == "metadata" && (object || part)) {
        std::string key = tag.text("key"), value = tag.text("value");
        if (key == "name") (part ? part->name : object->name) = value;
        if (key == "extruder") (part ? part->extruder : object->extruder) = integer(value);
      } else if (tag.name == "plate" || tag.name == "assemble") {
        object = nullptr;
        part = nullptr;
      }
    }
    std::string settings = zip.read("Metadata/project_settings.config");
    for (const std::string& c : jsonStrings(settings, "filament_colour")) meta.extruderColors.push_back(parseColor(c));
  }
  if (std::string config = zip.read("Metadata/Slic3r_PE_model.config"); !config.empty()) {
    Xml parser(config);
    Xml::Tag tag;
    SlicerObject* object = nullptr;
    SlicerVolume* volume = nullptr;
    while (parser.next(tag)) {
      if (tag.closing) {
        if (tag.name == "object") object = nullptr;
        if (tag.name == "volume") volume = nullptr;
        continue;
      }
      if (tag.name == "object") {
        object = &meta.objects[integer(tag.raw("id"))];
      } else if (tag.name == "volume" && object) {
        object->volumes.push_back({integer(tag.raw("firstid"), 0), integer(tag.raw("lastid"), -1), {}, true, 0});
        volume = &object->volumes.back();
      } else if (tag.name == "metadata" && object) {
        std::string key = tag.text("key"), value = tag.text("value");
        if (key == "name") (volume ? volume->name : object->name) = value;
        if (key == "extruder") (volume ? volume->extruder : object->extruder) = integer(value, 0);
        if (key == "volume_type" && volume) volume->printable = value == "ModelPart";
      }
    }
    std::string settings = zip.read("Metadata/Slic3r_PE.config");
    std::vector<uint32_t> extruder = colorList(iniValue(settings, "extruder_colour"), ";");
    std::vector<uint32_t> filament = colorList(iniValue(settings, "filament_colour"), ";");
    meta.extruderColors.resize(std::max(extruder.size(), filament.size()), 0);
    for (size_t i = 0; i < meta.extruderColors.size(); i++)
      meta.extruderColors[i] = i < extruder.size() && extruder[i] ? extruder[i] : i < filament.size() ? filament[i] : 0;
  }
  return meta;
}

// MARK: - Tree

class Reader {
 public:
  Reader(const Zip& zip, BlobBuilder& builder) : zip_(zip), b_(builder) {}

  void run() {
    root_ = rootModelPath();
    const ModelFile& model = file(root_);
    meta_ = readSlicerMetadata(zip_);
    if (model.build.empty()) fail("3MF file has no build items");
    for (const Component& item : model.build) {
      const Object& object = find(item.path, item.objectId);
      addObject(object, item.path, objectName(object, item.path), item.transform, Affine(), SMOL_NONE, 0,
                objectExtruder(object, item.path));
    }
  }

 private:
  const Zip& zip_;
  BlobBuilder& b_;
  SlicerMetadata meta_;
  std::string root_;  // the root model file, whose object ids the slicer metadata uses
  std::map<std::string, std::unique_ptr<ModelFile>> files_;
  std::map<std::string, uint32_t> partByKey_;  // file#object#volume[#bake] -> part

  std::string rootModelPath() {
    std::string rels = zip_.read("_rels/.rels");
    Xml parser(rels);
    Xml::Tag tag;
    while (parser.next(tag)) {
      if (tag.name == "Relationship" && tag.text("Type").find("/3dmodel") != std::string::npos)
        return partKey(tag.text("Target"));
    }
    if (zip_.contains("3D/3dmodel.model")) return partKey("3D/3dmodel.model");
    fail("3MF package has no 3D model");
  }

  const ModelFile& file(const std::string& path) {
    auto& slot = files_[path];
    if (!slot) {
      std::string xml = zip_.read(path);
      if (xml.empty()) fail("3MF package is missing " + path);
      slot = std::make_unique<ModelFile>(parseModel(path, xml));
    }
    return *slot;
  }

  const Object& find(const std::string& path, long id) {
    const ModelFile& f = file(path);
    auto it = f.objects.find(id);
    if (it == f.objects.end()) fail("3MF model refers to object " + std::to_string(id) + " that does not exist");
    return it->second;
  }

  const SlicerObject* slicerObject(const Object& object, const std::string& path) const {
    if (path != root_) return nullptr;
    auto it = meta_.objects.find(object.id);
    return it == meta_.objects.end() ? nullptr : &it->second;
  }

  std::string objectName(const Object& object, const std::string& path) const {
    if (const SlicerObject* s = slicerObject(object, path); s && !s->name.empty()) return s->name;
    if (!object.name.empty()) return object.name;
    return "Object " + std::to_string(object.id);
  }

  long objectExtruder(const Object& object, const std::string& path) const {
    const SlicerObject* s = slicerObject(object, path);
    return s ? s->extruder : 0;
  }

  static bool shown(const Object& object) { return object.type != "support" && object.type != "other"; }

  // Adds an object placed by `world` (relative to the build volume) under `parent`, whose
  // stored world transform is `parentStored`. Stored transforms are rotations plus
  // translations; any scale or mirror is baked into the part's mesh instead, since the viewer
  // treats placements as rigid.
  void addObject(const Object& object, const std::string& path, const std::string& name, const Affine& world,
                 const Affine& parentStored, uint32_t parent, uint32_t depth, long extruder) {
    if (!shown(object)) return;
    std::vector<const Component*> components;
    for (const Component& c : object.components) {
      auto part = meta_.bambuParts.find(c.objectId);
      if (part != meta_.bambuParts.end() && !part->second.printable) continue;
      if (shown(find(c.path, c.objectId))) components.push_back(&c);
    }
    // A single component (Bambu Studio wraps every mesh in one) is shown as its object.
    if (object.components.size() > 0 && components.size() == 1) {
      const Component& c = *components[0];
      const Object& child = find(c.path, c.objectId);
      addObject(child, c.path, name, world * c.transform, parentStored, parent, depth, extruderFor(c, extruder));
      return;
    }

    const Affine stored = world.isRotation() ? world : world.translationOnly();
    const Affine local = parent == SMOL_NONE ? stored : parentStored.inverse() * stored;
    const uint32_t index = b_.pushNode(name, local, parent, depth);
    if (!components.empty()) {
      for (const Component* c : components) {
        const Object& child = find(c->path, c->objectId);
        addObject(child, c->path, componentName(*c, child), world * c->transform, stored, index, depth + 1,
                  extruderFor(*c, extruder));
      }
    } else if (object.hasMesh) {
      const Affine* bake = nullptr;
      Affine linear;
      if (!world.isRotation()) {
        linear = world.linearOnly();
        bake = &linear;
      }
      const SlicerObject* s = slicerObject(object, path);
      std::vector<const SlicerVolume*> volumes;
      if (s)
        for (const SlicerVolume& v : s->volumes)
          if (v.printable) volumes.push_back(&v);
      if (s && !s->volumes.empty() && volumes.empty()) {
        // Only modifiers: nothing to print, nothing to show.
      } else if (volumes.size() > 1) {
        for (const SlicerVolume* v : volumes) {
          uint32_t child = b_.pushNode(v->name.empty() ? name : v->name, Affine(), index, depth + 1);
          b_.nodes[child].part = meshPart(object, path, v, bake, v->extruder ? v->extruder : extruder, name);
          if (b_.parts[b_.nodes[child].part].vertexCount == 0) {
            b_.dropLastNode();
            continue;
          }
          b_.commitNode(child);
        }
      } else {
        const SlicerVolume* v = volumes.empty() ? nullptr : volumes[0];
        long e = v && v->extruder ? v->extruder : extruder;
        uint32_t part = meshPart(object, path, v, bake, e, name);
        if (b_.parts[part].vertexCount > 0) b_.nodes[index].part = part;
      }
    }
    if (b_.nodes[index].part == SMOL_NONE && b_.nodes[index].childCount == 0) {
      b_.dropLastNode();
      return;
    }
    b_.commitNode(index);
  }

  long extruderFor(const Component& c, long inherited) const {
    auto part = meta_.bambuParts.find(c.objectId);
    return part != meta_.bambuParts.end() && part->second.extruder ? part->second.extruder : inherited;
  }

  std::string componentName(const Component& c, const Object& child) const {
    auto part = meta_.bambuParts.find(c.objectId);
    if (part != meta_.bambuParts.end() && !part->second.name.empty()) return part->second.name;
    if (!child.name.empty()) return child.name;
    return "Object " + std::to_string(child.id);
  }

  uint32_t meshPart(const Object& object, const std::string& path, const SlicerVolume* volume, const Affine* bake,
                    long extruder, const std::string& name) {
    std::string key = path + "#" + std::to_string(object.id) + "#" +
                      (volume ? std::to_string(volume->firstTriangle) : "") + "#" + std::to_string(extruder);
    if (bake) {
      for (const auto& row : bake->m)
        for (double v : row) key += "#" + std::to_string(v);
    }
    auto found = partByKey_.find(key);
    if (found != partByKey_.end()) return found->second;

    const ModelFile& f = file(path);
    size_t first = 0, last = object.triangles.size();
    if (volume) {
      first = (size_t)std::clamp<long>(volume->firstTriangle, 0, (long)last);
      last = (size_t)std::clamp<long>(volume->lastTriangle + 1, (long)first, (long)last);
    }
    const uint32_t fallback = meta_.color(extruder);
    std::vector<uint32_t> triangles, colors;
    triangles.reserve((last - first) * 3);
    colors.reserve(last - first);
    for (size_t i = first; i < last; i++) {
      const Triangle& t = object.triangles[i];
      triangles.insert(triangles.end(), {t.v[0], t.v[1], t.v[2]});
      // A triangle without pid uses the object's group; one without p1 the object's index.
      // Per-corner indices (a gradient) are shown with the first corner's color.
      long pid = t.pid >= 0 ? t.pid : object.pid;
      long index = t.p[0] >= 0 ? t.p[0] : object.pindex;
      uint32_t color = 0;
      auto group = f.colorGroups.find(pid);
      if (group != f.colorGroups.end() && index >= 0 && (size_t)index < group->second.size())
        color = group->second[index];
      colors.push_back(color ? color : fallback);
    }
    uint32_t part = b_.addMeshPart(name, object.vertices.data(), object.vertices.size() / 3, triangles.data(),
                                   triangles.size() / 3, colors.data(), bake);
    partByKey_.emplace(key, part);
    return part;
  }
};

}  // namespace

void import3mf(const MappedFile& input, BlobBuilder& builder) {
  Zip zip(input.data(), input.size());
  Reader(zip, builder).run();
  builder.finish("3MF file has no triangles to show");
}

}  // namespace smol
