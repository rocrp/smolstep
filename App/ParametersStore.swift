import Foundation

/// A single named CAD parameter (Fusion 360 / Shapr3D style `fx` variable).
struct UserParameter: Equatable, Identifiable {
    let id: UUID
    var name: String
    var expression: String
    var unit: String
    var comment: String

    init(id: UUID = UUID(), name: String, expression: String, unit: String = "mm", comment: String = "") {
        self.id = id
        self.name = name
        self.expression = expression
        self.unit = unit
        self.comment = comment
    }
}

/// Per-document named parameters store with a safe arithmetic expression evaluator.
/// Supports `+`, `-`, `*`, `/`, unary `-`, parentheses, and referencing other parameters by name.
@MainActor
final class ParametersStore {
    var parameters: [UserParameter] {
        didSet { onChange?() }
    }
    var onChange: (() -> Void)?

    init(parameters: [UserParameter] = ParametersStore.defaultParameters()) {
        self.parameters = parameters
    }

    static func defaultParameters() -> [UserParameter] {
        [
            UserParameter(name: "width", expression: "40", comment: "Housing width"),
            UserParameter(name: "height", expression: "28", comment: "Housing height"),
            UserParameter(name: "wall", expression: "3.5", comment: "Shell wall thickness"),
            UserParameter(name: "bore_d", expression: "width * 0.4", comment: "Center bore diameter"),
            UserParameter(name: "cbore_d", expression: "bore_d + 6", comment: "Counterbore diameter"),
            UserParameter(name: "fillet_r", expression: "wall * 0.5", comment: "Edge fillet radius"),
        ]
    }

    func set(name: String, expression: String, unit: String = "mm", comment: String = "") {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let idx = parameters.firstIndex(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            parameters[idx].expression = expression
            parameters[idx].unit = unit
            if !comment.isEmpty { parameters[idx].comment = comment }
        } else {
            parameters.append(UserParameter(name: trimmed, expression: expression, unit: unit, comment: comment))
        }
    }

    func remove(name: String) {
        parameters.removeAll { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Evaluates a numeric string or expression (e.g. `"width / 2"`, `"(wall + 1) * 3"`, `"12.5"`).
    func evaluate(_ input: String) -> Double? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let plain = Double(trimmed) { return plain }
        var env: [String: String] = [:]
        for p in parameters {
            env[p.name.lowercased()] = p.expression
        }
        return Self.evaluateExpression(trimmed, env: env, visiting: [])
    }

    /// Evaluates a specific stored parameter by name.
    func value(for name: String) -> Double? {
        guard let p = parameters.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            return nil
        }
        return evaluate(p.expression)
    }

    nonisolated private static func evaluateExpression(_ expr: String, env: [String: String], visiting: Set<String>) -> Double? {
        var parser = ExpressionParser(input: expr, env: env, visiting: visiting)
        guard let value = parser.parseExpression() else { return nil }
        parser.skipWhitespace()
        guard parser.isAtEnd, value.isFinite else { return nil }
        return value
    }

    private struct ExpressionParser {
        let chars: [Character]
        let env: [String: String]
        let visiting: Set<String>
        var index = 0

        init(input: String, env: [String: String], visiting: Set<String>) {
            self.chars = Array(input)
            self.env = env
            self.visiting = visiting
        }

        var isAtEnd: Bool { index >= chars.count }

        mutating func skipWhitespace() {
            while index < chars.count && chars[index].isWhitespace {
                index += 1
            }
        }

        mutating func parseExpression() -> Double? {
            guard var lhs = parseTerm() else { return nil }
            while true {
                skipWhitespace()
                guard index < chars.count else { break }
                let op = chars[index]
                guard op == "+" || op == "-" else { break }
                index += 1
                guard let rhs = parseTerm() else { return nil }
                lhs = (op == "+") ? (lhs + rhs) : (lhs - rhs)
            }
            return lhs
        }

        mutating func parseTerm() -> Double? {
            guard var lhs = parseFactor() else { return nil }
            while true {
                skipWhitespace()
                guard index < chars.count else { break }
                let op = chars[index]
                guard op == "*" || op == "/" else { break }
                index += 1
                guard let rhs = parseFactor() else { return nil }
                if op == "/" {
                    guard abs(rhs) > 1e-12 else { return nil }
                    lhs /= rhs
                } else {
                    lhs *= rhs
                }
            }
            return lhs
        }

        mutating func parseFactor() -> Double? {
            skipWhitespace()
            guard index < chars.count else { return nil }
            let ch = chars[index]
            if ch == "+" {
                index += 1
                return parseFactor()
            }
            if ch == "-" {
                index += 1
                return parseFactor().map { -$0 }
            }
            if ch == "(" {
                index += 1
                guard let value = parseExpression() else { return nil }
                skipWhitespace()
                guard index < chars.count && chars[index] == ")" else { return nil }
                index += 1
                return value
            }
            if ch.isNumber || ch == "." {
                return parseNumber()
            }
            if ch.isLetter || ch == "_" {
                return parseIdentifier()
            }
            return nil
        }

        mutating func parseNumber() -> Double? {
            let start = index
            var seenDot = false
            while index < chars.count {
                let c = chars[index]
                if c.isNumber {
                    index += 1
                } else if c == "." && !seenDot {
                    seenDot = true
                    index += 1
                } else {
                    break
                }
            }
            return Double(String(chars[start..<index]))
        }

        mutating func parseIdentifier() -> Double? {
            let start = index
            while index < chars.count {
                let c = chars[index]
                if c.isLetter || c.isNumber || c == "_" {
                    index += 1
                } else {
                    break
                }
            }
            let name = String(chars[start..<index]).lowercased()
            guard !visiting.contains(name), let rhsExpr = env[name] else { return nil }
            var nextVisiting = visiting
            nextVisiting.insert(name)
            return ParametersStore.evaluateExpression(rhsExpr, env: env, visiting: nextVisiting)
        }
    }
}
