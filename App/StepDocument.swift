import AppKit

/// A STEP file opened for viewing. The document does not read the file itself: the window
/// imports it through the importer service, so this only keeps the URL.
final class StepDocument: NSDocument {
    override nonisolated class var autosavesInPlace: Bool { false }

    override nonisolated func read(from url: URL, ofType typeName: String) throws {}

    override func makeWindowControllers() {
        addWindowController(DocumentWindowController(fileURL: fileURL))
    }

    override var isDocumentEdited: Bool { false }
}

/// Opens any .step/.stp file as a STEP document, whatever type another installed app has
/// claimed for the extension.
final class StepDocumentController: NSDocumentController {
    override func typeForContents(of url: URL) throws -> String {
        if ["step", "stp"].contains(url.pathExtension.lowercased()) { return "org.iso.step" }
        return try super.typeForContents(of: url)
    }
}
