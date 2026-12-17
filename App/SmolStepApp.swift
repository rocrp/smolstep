import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// STEP (ISO 10303-21). Other apps declare their own identifiers for .step files, so the
    /// document type also lists those (see Info.plist) and opens any file with these extensions.
    static let step = UTType(importedAs: "org.iso.step", conformingTo: .data)
}

@main
struct SmolStepApp: App {
    var body: some Scene {
        DocumentGroup(viewing: StepDocument.self) { file in
            DocumentView(fileURL: file.fileURL)
        }
    }
}

/// Placeholder document: the viewer reads the file itself (through the importer service), so
/// SwiftUI only supplies the URL, window, recent-files menu and Open panel.
struct StepDocument: FileDocument {
    /// Our declared type plus whatever other apps on this Mac declared for .step/.stp files
    /// (for example Shapr3D's com.shapr3d.step), so the Open panel accepts all of them.
    static let readableContentTypes: [UTType] = {
        var types: [UTType] = [.step]
        for ext in ["step", "stp"] {
            if let type = UTType(filenameExtension: ext), !types.contains(type) { types.append(type) }
        }
        return types
    }()

    init(configuration: ReadConfiguration) throws {}

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        throw CocoaError(.featureUnsupported)
    }
}
