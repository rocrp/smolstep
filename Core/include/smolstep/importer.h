// SmolStep importer: STEP in, mesh cache blob (see blob.h) out.
#ifndef SMOLSTEP_IMPORTER_H
#define SMOLSTEP_IMPORTER_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
  double relativeDeflection;  // chord error as a fraction of each part's bounding-box diagonal
  double angularDeflection;   // radians
} SmolImportOptions;

// Defaults used for every blob in the cache. Changing them must change the cache key.
static const SmolImportOptions SMOL_IMPORT_DEFAULTS = {0.001, 0.35};

typedef enum {
  SMOL_IMPORT_OK = 0,
  SMOL_IMPORT_READ_FAILED = 1,      // not a readable STEP file
  SMOL_IMPORT_TRANSFER_FAILED = 2,  // STEP read but no shapes transferred
  SMOL_IMPORT_EMPTY = 3,            // transferred but nothing to mesh
  SMOL_IMPORT_IO_FAILED = 4,        // could not map the input or write the output
  SMOL_IMPORT_INTERNAL = 5,         // OCCT raised an exception
} SmolImportStatus;

// Reads STEP from inFd (a regular file, read from offset 0) and writes a complete blob to outFd
// (an empty, writable regular file). On failure writes a message to error (if non-NULL) and the
// contents of outFd are unspecified. Not thread-safe: OCCT's STEP reader uses global state.
SmolImportStatus smol_import(int inFd, int outFd, const SmolImportOptions* options, char* error,
                             size_t errorLength);

#ifdef __cplusplus
}
#endif

#endif
