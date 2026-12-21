import CryptoKit
import Foundation
import OSLog

private let log = Logger(subsystem: "dev.rocry.smolstep", category: "state")

/// Per-file view state, saved outside the STEP file (docs/decisions.md 13).
///
/// Nodes are identified by their name path ("Assembly/Board/U3", with "#2" for the second
/// sibling of the same name), so state survives re-exports that change the file's bytes.
/// Saved under both the file's path and its content hash; either one finds it again.
struct SavedState: Codable {
    struct Group: Codable {
        var name: String
        var members: [String]
        var locked: Bool
    }

    var groups: [Group] = []
    var locked: [String] = []    // node paths
    var hidden: [String] = []    // node paths and group names prefixed with "group:"
    var explode: Float = 0
    var explodeAxis = "auto"
    var section = Section()
    var showEdges = true
    var xray = false

    struct Section: Codable {
        var enabled = false
        var axis = 2
        var position: Float = 0.5
        var flipped = false
    }

    static func load(fileURL: URL, contentKey: String) -> SavedState? {
        for url in [location(forPath: fileURL), location(forContent: contentKey)].compactMap({ $0 }) {
            guard let data = try? Data(contentsOf: url) else { continue }
            do {
                return try JSONDecoder().decode(SavedState.self, from: data)
            } catch {
                log.error("ignoring unreadable state \(url.lastPathComponent, privacy: .public): \(error)")
            }
        }
        return nil
    }

    func save(fileURL: URL, contentKey: String) {
        do {
            let data = try JSONEncoder().encode(self)
            for url in [Self.location(forPath: fileURL), Self.location(forContent: contentKey)].compactMap({ $0 }) {
                try data.write(to: url, options: .atomic)
            }
        } catch {
            log.error("cannot save state: \(error)")
        }
    }

    private static func directory() -> URL? {
        let dir = URL.applicationSupportDirectory.appending(path: "State", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        } catch {
            log.error("cannot create state directory: \(error)")
            return nil
        }
    }

    private static func location(forPath url: URL) -> URL? {
        let digest = SHA256.hash(data: Data(url.standardizedFileURL.path.utf8)).prefix(16)
            .map { String(format: "%02x", $0) }.joined()
        return directory()?.appending(path: "path-\(digest).json")
    }

    private static func location(forContent key: String) -> URL? {
        directory()?.appending(path: "content-\(key.prefix(32)).json")
    }

    /// Sandbox-safe locations in Application Support for per-document parameters and feature history JSON.
    /// Saved under both the file's path and content hash so moved/renamed documents retain saved metadata.
    static func historyURLs(forPath url: URL, contentKey: String?) -> [URL] {
        let dir = URL.applicationSupportDirectory.appending(path: "History", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            log.error("cannot create history directory: \(error)")
            return []
        }
        let digest = SHA256.hash(data: Data(url.standardizedFileURL.path.utf8)).prefix(16)
            .map { String(format: "%02x", $0) }.joined()
        var urls = [dir.appending(path: "history-\(digest).json")]
        if let contentKey, !contentKey.isEmpty {
            urls.append(dir.appending(path: "history-content-\(contentKey.prefix(32)).json"))
        }
        return urls
    }
}

extension MeshModel {
    /// Name path of every node, unique within the model.
    func namePaths() -> [String] {
        var paths = Array(repeating: "", count: nodes.count)
        var seen = [String: Int]()  // parent path + name -> count so far
        for (i, node) in nodes.enumerated() {
            let parentPath = node.parent.map { paths[$0] } ?? ""
            let name = node.name.isEmpty ? (node.part == nil ? "Assembly" : "Part") : node.name
            let base = parentPath.isEmpty ? name : "\(parentPath)/\(name)"
            let count = (seen[base] ?? 0) + 1
            seen[base] = count
            paths[i] = count == 1 ? base : "\(base)#\(count)"
        }
        return paths
    }
}
