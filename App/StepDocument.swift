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
