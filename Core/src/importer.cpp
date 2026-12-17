#include "smolstep/importer.h"

#include "builder.h"

#include <Standard_Failure.hxx>

#include <cstdio>
#include <cstring>
#include <string>

namespace smol {
namespace {

enum class Format { step, threeMF, stl };

// The format comes from the content, not the name: the services only get descriptors.
Format detectFormat(const MappedFile& input) {
  const char* p = input.data();
  const size_t size = input.size();
  if (size >= 4 && std::memcmp(p, "PK\x03\x04", 4) == 0) return Format::threeMF;
  size_t i = 0;
  if (size >= 3 && std::memcmp(p, "\xEF\xBB\xBF", 3) == 0) i = 3;
  while (i < size && i < 4096 && (p[i] == ' ' || p[i] == '\t' || p[i] == '\r' || p[i] == '\n')) i++;
  if (size - i >= 12 && std::memcmp(p + i, "ISO-10303-21", 12) == 0) return Format::step;
  if (isStl(input)) return Format::stl;
  throw ImportError{SMOL_IMPORT_READ_FAILED, "not a STEP, 3MF or STL file"};
}

void run(int inFd, int outFd, const SmolImportOptions& options) {
  MappedFile input(inFd);
  BlobBuilder builder;
  switch (detectFormat(input)) {
    case Format::step: importStep(input, options, builder); break;
    case Format::threeMF: import3mf(input, builder); break;
    case Format::stl: importStl(input, builder); break;
  }
  builder.write(outFd);
}

}  // namespace
}  // namespace smol

extern "C" SmolImportStatus smol_import(int inFd, int outFd, const SmolImportOptions* options, char* error,
                                        size_t errorLength) {
  auto fail = [&](SmolImportStatus status, const std::string& message) {
    if (error && errorLength) std::snprintf(error, errorLength, "%s", message.c_str());
    return status;
  };
  try {
    smol::run(inFd, outFd, options ? *options : SMOL_IMPORT_DEFAULTS);
    return SMOL_IMPORT_OK;
  } catch (const smol::ImportError& e) {
    return fail(e.status, e.message);
  } catch (const Standard_Failure& e) {
    return fail(SMOL_IMPORT_INTERNAL, std::string("OpenCascade: ") + e.what());
  } catch (const std::exception& e) {
    return fail(SMOL_IMPORT_INTERNAL, e.what());
  }
}
