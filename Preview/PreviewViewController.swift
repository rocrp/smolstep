import AppKit
import MetalKit
import QuickLookUI

/// Quick Look (spacebar) preview: the model with orbit and zoom, no explode UI.
/// Imports through its own importer service and shares the app's blob cache. If the import
/// fails, lists the part names found in the file's text instead.
final class PreviewViewController: NSViewController, QLPreviewingController {
    private var renderer: Renderer?
    private var metalView: ViewerMTKView?

    override func loadView() {
        view = NSView()
    }

    func preparePreviewOfFile(at url: URL) async throws {
        do {
            let (model, _) = try await ImportClient.load(url)
            await MainActor.run { show(model) }
        } catch {
            let names = (try? Self.productNames(in: url)) ?? []
            await MainActor.run { showFallback(error: error, names: names) }
        }
    }

    @MainActor
    private func show(_ model: MeshModel) {
        let metalView = ViewerMTKView(frame: view.bounds, device: nil)
        metalView.autoresizingMask = [.width, .height]
        guard let renderer = Renderer(view: metalView) else { return }
        metalView.renderer = renderer
        metalView.delegate = renderer
        metalView.onFit = { [weak renderer, weak metalView] in
            renderer?.camera.fit(center: model.center, radius: model.radius)
            metalView?.needsDisplay = true
        }
        renderer.load(model)
        view.addSubview(metalView)
        self.renderer = renderer
        self.metalView = metalView
        preferredContentSize = NSSize(width: 800, height: 600)
    }

    @MainActor
    private func showFallback(error: Error, names: [String]) {
        let text = NSTextView()
        text.isEditable = false
        text.drawsBackground = false
        text.font = .systemFont(ofSize: NSFont.systemFontSize)
        var lines = ["SmolStep could not preview this file: \(error.localizedDescription)"]
        if !names.isEmpty { lines += ["", "Parts (\(names.count)):"] + names.prefix(500).map { "• \($0)" } }
        text.string = lines.joined(separator: "\n")
        let scroll = NSScrollView(frame: view.bounds)
        scroll.autoresizingMask = [.width, .height]
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        text.frame = scroll.bounds
        text.autoresizingMask = [.width]
        view.addSubview(scroll)
    }

    /// Distinct PRODUCT('name', …) entries, scanned from the mapped file without parsing STEP.
    nonisolated static func productNames(in url: URL) throws -> [String] {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        let marker = Array("PRODUCT('".utf8)
        var names: [String] = []
        var seen = Set<String>()
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var i = 0
            while i + marker.count < bytes.count, names.count < 5000 {
                if bytes[i] == marker[0], (i == 0 || !Self.isIdentifier(bytes[i - 1])),
                   bytes[i..<i + marker.count].elementsEqual(marker) {
                    var j = i + marker.count
                    while j < bytes.count, bytes[j] != UInt8(ascii: "'"), j - i < 512 { j += 1 }
                    let name = String(decoding: bytes[(i + marker.count)..<j], as: UTF8.self)
                    if !name.isEmpty, seen.insert(name).inserted { names.append(name) }
                    i = j
                }
                i += 1
            }
        }
        return names
    }

    private nonisolated static func isIdentifier(_ byte: UInt8) -> Bool {
        (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) || byte == 95
    }
}
