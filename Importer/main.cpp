// SmolStep importer XPC service.
//
// Request:  { "in": fd of the STEP file, "out": fd of an empty file to receive the blob }
// Reply:    { "status": int64 SmolImportStatus, "error": string (when status != 0) }
//
// Imports run one at a time (OCCT's STEP reader is not thread-safe). When no import is
// pending, the service exits so the memory OCCT used goes back to the system; Info.plist sets
// MallocLargeCache=0 so a long-lived instance also returns freed mesh buffers.
#include "smolstep/importer.h"

#include <dispatch/dispatch.h>
#include <unistd.h>
#include <xpc/xpc.h>

#include <atomic>
#include <cstdlib>

static std::atomic<int> pending{0};
static dispatch_queue_t importQueue;

static void handleRequest(xpc_connection_t peer, xpc_object_t request) {
  xpc_object_t reply = xpc_dictionary_create_reply(request);
  if (!reply) return;
  int in = xpc_dictionary_dup_fd(request, "in");
  int out = xpc_dictionary_dup_fd(request, "out");
  if (in < 0 || out < 0) {
    xpc_dictionary_set_int64(reply, "status", SMOL_IMPORT_IO_FAILED);
    xpc_dictionary_set_string(reply, "error", "request is missing file descriptors");
  } else {
    char error[1024] = {};
    SmolImportStatus status = smol_import(in, out, &SMOL_IMPORT_DEFAULTS, error, sizeof error);
    xpc_dictionary_set_int64(reply, "status", status);
    if (status != SMOL_IMPORT_OK) xpc_dictionary_set_string(reply, "error", error);
  }
  if (in >= 0) close(in);
  if (out >= 0) {
    fsync(out);
    close(out);
  }
  xpc_connection_send_message(peer, reply);
  xpc_release(reply);
}

static void handleConnection(xpc_connection_t peer) {
  xpc_connection_set_event_handler(peer, ^(xpc_object_t event) {
    if (xpc_get_type(event) != XPC_TYPE_DICTIONARY) return;
    xpc_retain(event);
    xpc_retain(peer);
    pending++;
    dispatch_async(importQueue, ^{
      handleRequest(peer, event);
      xpc_release(event);
      if (--pending == 0) {
        xpc_connection_send_barrier(peer, ^{
          if (pending == 0) exit(0);
        });
      }
      xpc_release(peer);
    });
  });
  xpc_connection_resume(peer);
}

int main() {
  importQueue = dispatch_queue_create("dev.rocry.smolstep.importer.import", DISPATCH_QUEUE_SERIAL);
  xpc_main(handleConnection);
}
