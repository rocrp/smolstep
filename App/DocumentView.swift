import SwiftUI

/// One row of the part tree.
struct TreeItem: Identifiable, Hashable {
    let id: Int
    let name: String
    let isAssembly: Bool
    let children: [TreeItem]?

    static func build(_ model: MeshModel, _ index: Int) -> TreeItem {
        let node = model.nodes[index]
        let kids = model.children[index].map { build(model, $0) }
        let fallback = node.part == nil ? "Assembly" : "Part"
        return TreeItem(id: index, name: node.name.isEmpty ? fallback : node.name, isAssembly: node.part == nil,
                        children: kids.isEmpty ? nil : kids)
    }
}

struct DocumentView: View {
    let fileURL: URL?

    private enum LoadState {
        case loading
        case loaded(MeshModel, [TreeItem])
        case failed(String)
    }

    @State private var state = LoadState.loading
    @State private var selection: Set<Int> = []
    @State private var showEdges = true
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
            case .loaded(let model, let tree):
                NavigationSplitView {
                    List(tree, children: \.children, selection: $selection) { item in
                        Label(item.name, systemImage: item.isAssembly ? "square.stack.3d.up" : "cube")
                            .lineLimit(1)
                    }
                    .navigationSplitViewColumnWidth(min: 180, ideal: 240)
                } detail: {
                    ViewerView(model: model, selection: selection, showEdges: showEdges, fitRequest: fitRequest)
                        .overlay(alignment: .bottomLeading) { sizeLabel(model) }
                }
            }
        }
        .frame(minWidth: 640, minHeight: 420)
        .toolbar {
            ToolbarItemGroup {
                Toggle(isOn: $showEdges) { Label("Edges", systemImage: "square.dashed") }
                    .help("Show edges")
                Button { fitRequest += 1 } label: { Label("Fit", systemImage: "arrow.up.left.and.arrow.down.right") }
                    .help("Fit model in window (double-click)")
                    .keyboardShortcut("0", modifiers: .command)
            }
        }
        .task(id: fileURL) { await load() }
    }

    private func sizeLabel(_ model: MeshModel) -> some View {
        let size: SIMD3<Float>
        let title: String
        if selection.count == 1, let index = selection.first {
            size = model.nodes[index].size
            title = model.nodes[index].name
        } else {
            size = model.boundsMax - model.boundsMin
            title = "Overall"
        }
        let text = [size.x, size.y, size.z].map { $0.formatted(.number.precision(.fractionLength(2))) }
            .joined(separator: " × ")
        return Text("\(title): \(text) mm")
            .font(.callout.monospacedDigit())
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.regularMaterial, in: .rect(cornerRadius: 6))
            .padding(10)
            .textSelection(.enabled)
    }

    private func load() async {
        guard let fileURL else {
            state = .failed("The file has no location on disk.")
            return
        }
        do {
            let model = try await ImportClient.load(fileURL)
            state = .loaded(model, model.roots.map { TreeItem.build(model, $0) })
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}
