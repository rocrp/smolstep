import Foundation

/// Structured parametric feature record for associative history replay & persistence.
struct FeatureStep: Codable, Equatable, Identifiable {
    let id: UUID
    var label: String
    var opKind: String
    var expressions: [String]
    var targetNodeId: Int?
    var enabled: Bool

    init(id: UUID = UUID(), label: String, opKind: String, expressions: [String] = [],
         targetNodeId: Int? = nil, enabled: Bool = true) {
        self.id = id
        self.label = label
        self.opKind = opKind
        self.expressions = expressions
        self.targetNodeId = targetNodeId
        self.enabled = enabled
    }
}

/// Manages associative parametric history with Undo/Redo synchronization & JSON persistence.
@MainActor
final class FeatureHistory {
    private(set) var steps: [FeatureStep] = []
    private var redoStack: [FeatureStep] = []
    var onChange: (() -> Void)?

    var labels: [String] { steps.filter(\.enabled).map(\.label) }
    var canUndo: Bool { !steps.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    func record(label: String, opKind: String, expressions: [String] = [], targetNodeId: Int? = nil) {
        steps.append(FeatureStep(label: label, opKind: opKind, expressions: expressions, targetNodeId: targetNodeId))
        redoStack.removeAll()
        onChange?()
    }

    func didUndo() {
        if let last = steps.popLast() {
            redoStack.append(last)
            onChange?()
        }
    }

    func didRedo() {
        if let last = redoStack.popLast() {
            steps.append(last)
            onChange?()
        }
    }

    /// Rolls back active history to the given index (inclusive).
    func rollback(to index: Int) -> Int {
        guard index >= 0 && index < steps.count else { return 0 }
        let removeCount = steps.count - 1 - index
        for _ in 0..<removeCount { didUndo() }
        return removeCount
    }

    /// Persists steps + user parameters to JSON alongside the document.
    func saveJSON(to url: URL, parameters: [UserParameter], steps snapshotSteps: [FeatureStep]? = nil) throws {
        struct Payload: Codable {
            struct ParamDTO: Codable {
                let name: String
                let expression: String
                let unit: String
                let comment: String
            }
            let steps: [FeatureStep]
            let parameters: [ParamDTO]
        }
        let payload = Payload(
            steps: snapshotSteps ?? steps,
            parameters: parameters.map { .init(name: $0.name, expression: $0.expression, unit: $0.unit, comment: $0.comment) }
        )
        let data = try JSONEncoder().encode(payload)
        try data.write(to: url, options: .atomic)
    }

    func loadJSON(from url: URL) -> [UserParameter]? {
        struct Payload: Codable {
            struct ParamDTO: Codable {
                let name: String
                let expression: String
                let unit: String
                let comment: String
            }
            let steps: [FeatureStep]
            let parameters: [ParamDTO]
        }
        guard let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return nil }
        steps = payload.steps
        redoStack.removeAll()
        onChange?()
        return payload.parameters.map {
            UserParameter(name: $0.name, expression: $0.expression, unit: $0.unit, comment: $0.comment)
        }
    }
}
