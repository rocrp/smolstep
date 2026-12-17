import SwiftUI

struct DocumentView: View {
    let fileURL: URL?

    private enum LoadState {
        case loading
        case loaded(DocumentState)
        case failed(String)
    }

    @State private var state = LoadState.loading
    @State private var fitRequest = 0

    var body: some View {
        Group {
            switch state {
            case .loading:
                ProgressView("Opening \(fileURL?.lastPathComponent ?? "file")…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                ContentUnavailableView("Can’t Open File", systemImage: "exclamationmark.triangle",
                                       description: Text(message))
            case .loaded(let document):
                LoadedView(document: document, fitRequest: $fitRequest)
            }
        }
        .frame(minWidth: 720, minHeight: 440)
        .task(id: fileURL) { await load() }
    }

    private func load() async {
        guard let fileURL else {
            state = .failed("The file has no location on disk.")
            return
        }
        do {
            state = .loaded(DocumentState(model: try await ImportClient.load(fileURL)))
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}

private struct LoadedView: View {
    @Bindable var document: DocumentState
    @Binding var fitRequest: Int

    var body: some View {
        NavigationSplitView {
            PartTree(document: document)
                .navigationSplitViewColumnWidth(min: 180, ideal: 240)
        } detail: {
            ViewerView(document: document, fitRequest: fitRequest)
                .overlay(alignment: .bottomLeading) { SizeLabel(document: document) }
        }
        .toolbar {
            ToolbarItem {
                HStack(spacing: 6) {
                    Image(systemName: "rectangle.expand.vertical")
                        .foregroundStyle(.secondary)
                    Slider(value: $document.explode, in: 0...1)
                        .frame(width: 160)
                    Picker("Direction", selection: $document.explodeAxis) {
                        Text("Auto").tag(ExplodeAxis.auto)
                        Text("X").tag(ExplodeAxis.x)
                        Text("Y").tag(ExplodeAxis.y)
                        Text("Z").tag(ExplodeAxis.z)
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                .help("Explode")
            }
            ToolbarItemGroup {
                Toggle(isOn: $document.showEdges) { Label("Edges", systemImage: "square.dashed") }
                    .help("Show edges")
                Button { fitRequest += 1 } label: { Label("Fit", systemImage: "arrow.up.left.and.arrow.down.right") }
                    .help("Fit model in window (double-click)")
                    .keyboardShortcut("0", modifiers: .command)
            }
        }
    }
}

private struct PartTree: View {
    @Bindable var document: DocumentState

    var body: some View {
        List(document.tree, children: \.children, selection: $document.selection) { item in
            HStack(spacing: 4) {
                Label(item.name, systemImage: icon(item.kind)).lineLimit(1)
                Spacer(minLength: 0)
                if document.rigid.contains(item.id) {
                    Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary)
                        .help("Moves as one block when exploding")
                }
            }
        }
        .contextMenu(forSelectionType: ExplodeKey.self) { keys in
            if document.groupableSelection != nil, keys == document.selection {
                Button("Group") { document.groupSelection() }
            }
            if keys.count == 1, let key = keys.first {
                if document.canLock(key) {
                    Button(document.rigid.contains(key) ? "Unlock" : "Lock (Explode as One)") {
                        document.toggleLock(key)
                    }
                }
                if case .group(let id) = key {
                    Button("Ungroup") { document.ungroup(id) }
                }
            }
        }
    }

    private func icon(_ kind: TreeItem.Kind) -> String {
        switch kind {
        case .assembly: "square.stack.3d.up"
        case .part: "cube"
        case .group: "square.on.square.dashed"
        }
    }
}

private struct SizeLabel: View {
    let document: DocumentState

    var body: some View {
        let (title, size) = document.selectionBounds
        let text = [size.x, size.y, size.z].map { $0.formatted(.number.precision(.fractionLength(2))) }
            .joined(separator: " × ")
        Text("\(title): \(text) mm")
            .font(.callout.monospacedDigit())
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.regularMaterial, in: .rect(cornerRadius: 6))
            .padding(10)
            .textSelection(.enabled)
    }
}
