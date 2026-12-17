import CryptoKit
import Foundation
import OSLog
import XPC

private let log = Logger(subsystem: "dev.rocry.smolstep", category: "import")

/// Turns a STEP file into a mapped MeshModel, using the blob cache or the importer service.
enum ImportClient {
    enum ImportError: LocalizedError {
        case importer(status: Int64, message: String)
        case serviceUnavailable
        var errorDescription: String? {
            switch self {
            case .importer(_, let message): message
            case .serviceUnavailable: "The importer stopped unexpectedly. The file may be too large or malformed."
            }
        }
    }

    /// Must change whenever the blob format or import options change.
    static let cacheVersion = "v1-d0.001-a0.35"

    /// Loads the model and returns it with the file's content key (used for saved state).
    static func load(_ fileURL: URL) async throws -> (MeshModel, String) {
        let key = try await Task.detached(priority: .userInitiated) { try contentKey(of: fileURL) }.value
        let name = "\(key).smolblob"
        for dir in readDirectories() {
            let url = dir.appending(path: name)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            if let model = try? MeshModel(contentsOf: url) {
                log.info("cache hit \(fileURL.lastPathComponent, privacy: .public)")
                return (model, key)
            }
            try? FileManager.default.removeItem(at: url)
        }
        let blobURL = try writeDirectory().appending(path: name)
        let started = ContinuousClock.now
        try await importBlob(from: fileURL, to: blobURL)
        log.info("imported \(fileURL.lastPathComponent, privacy: .public) in \(ContinuousClock.now - started)")
        return (try MeshModel(contentsOf: blobURL), key)
    }

    #if QUICKLOOK
    private static let serviceName = "dev.rocry.smolstep.preview.importer"
    #else
    private static let serviceName = "dev.rocry.smolstep.importer"
    #endif
    /// Shared by the app and the Quick Look extension.
    static let appGroup = "C9FPMJGKC4.dev.rocry.smolstep"

    /// The app writes the shared cache in the app group container. The Quick Look extension
    /// may only read it, so it keeps its own imports in its own container.
    private static var sharedDirectory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appending(path: "Library/Caches/Blobs", directoryHint: .isDirectory)
    }

    private static var localDirectory: URL {
        URL.cachesDirectory.appending(path: "Blobs", directoryHint: .isDirectory)
    }

    private static func readDirectories() -> [URL] {
        #if QUICKLOOK
        [sharedDirectory, localDirectory].compactMap { $0 }
        #else
        [sharedDirectory].compactMap { $0 }
        #endif
    }

    private static func writeDirectory() throws -> URL {
        #if QUICKLOOK
        let dir = localDirectory
        #else
        guard let dir = sharedDirectory else { throw CocoaError(.fileNoSuchFile) }
        #endif
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// SHA-256 of the file contents plus the cache version. Hashes a mapped view of the file:
    /// read buffers would be large allocations that macOS keeps cached in our footprint.
    private static func contentKey(of url: URL) throws -> String {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return "\(digest)-\(cacheVersion)"
    }

    /// Runs the importer service with descriptors for the input and a temporary output file,
    /// then moves the finished blob into place. Retries once if the service went away, which
    /// also happens when an idle instance exits just as a request arrives.
    private static func importBlob(from fileURL: URL, to blobURL: URL) async throws {
        let tempURL = blobURL.deletingLastPathComponent().appending(path: "\(UUID().uuidString).partial")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        for attempt in 1...2 {
            let input = try FileHandle(forReadingFrom: fileURL)
            defer { try? input.close() }
            guard FileManager.default.createFile(atPath: tempURL.path, contents: nil) else {
                throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: tempURL.path])
            }
            let output = try FileHandle(forUpdating: tempURL)
            defer { try? output.close() }
            do {
                try await request(input: input.fileDescriptor, output: output.fileDescriptor)
                try FileManager.default.moveItem(at: tempURL, to: blobURL)
                return
            } catch ImportError.serviceUnavailable where attempt == 1 {
                log.error("importer went away, retrying")
                try? output.truncate(atOffset: 0)
            }
        }
        throw ImportError.serviceUnavailable
    }

    private static func request(input: Int32, output: Int32) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            nonisolated(unsafe) let connection = xpc_connection_create(serviceName, nil)
            xpc_connection_set_event_handler(connection) { _ in }
            xpc_connection_resume(connection)
            let message = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_fd(message, "in", input)
            xpc_dictionary_set_fd(message, "out", output)
            xpc_connection_send_message_with_reply(connection, message, nil) { reply in
                defer { xpc_connection_cancel(connection) }
                guard xpc_get_type(reply) == XPC_TYPE_DICTIONARY else {
                    continuation.resume(throwing: ImportError.serviceUnavailable)
                    return
                }
                let status = xpc_dictionary_get_int64(reply, "status")
                if status == 0 {
                    continuation.resume()
                } else {
                    let message = xpc_dictionary_get_string(reply, "error").map { String(cString: $0) } ?? "Import failed."
                    continuation.resume(throwing: ImportError.importer(status: status, message: message))
                }
            }
        }
    }
}
