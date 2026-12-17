import AppKit

/// A model file (STEP, IGES, 3MF, STL) opened for viewing. The document does not read the file itself:
/// the window imports it through the importer service, so this only keeps the URL.
final class StepDocument: NSDocument {
    override nonisolated class var autosavesInPlace: Bool { false }

    override nonisolated func read(from url: URL, ofType typeName: String) throws {}

    override func makeWindowControllers() {
        addWindowController(DocumentWindowController(fileURL: fileURL))
    }

    override var isDocumentEdited: Bool { false }
}

/// Opens a supported file by its extension, whatever type another installed app has claimed
/// for that extension (docs/decisions.md 29).
final class StepDocumentController: NSDocumentController {
    static let typeByExtension = [
        "step": "org.iso.step", "stp": "org.iso.step",
        "igs": "dev.rocry.smolstep.iges", "iges": "dev.rocry.smolstep.iges",
        "3mf": "dev.rocry.smolstep.3mf",
        "stl": "public.standard-tesselated-geometry-format",
    ]

    override func typeForContents(of url: URL) throws -> String {
        if let type = Self.typeByExtension[url.pathExtension.lowercased()] { return type }
        return try super.typeForContents(of: url)
    }
}
