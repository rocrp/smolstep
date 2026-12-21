import AppKit

/// A CAD model document (STEP, IGES, 3MF, STL, or a new blank document).
/// Viewing uses the fast read-only importer cache; editing lazily attaches a SmolStepEditor
/// XPC session with exact OpenCascade B-Rep geometry and undo/redo.
final class StepDocument: NSDocument {
    override nonisolated class var autosavesInPlace: Bool { false }

    weak var editorWindow: DocumentWindowController?

    override nonisolated func read(from url: URL, ofType typeName: String) throws {}

    override func makeWindowControllers() {
        let controller = DocumentWindowController(fileURL: fileURL)
        editorWindow = controller
        addWindowController(controller)
    }

    override var isDocumentEdited: Bool {
        MainActor.assumeIsolated {
            editorWindow?.isDirty ?? false
        }
    }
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
