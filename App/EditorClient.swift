import Foundation
import simd
import XPC

/// Exact B-Rep mass properties and topology counts returned by the editor service.
struct PartMeasurement: Sendable {
    var volumeMm3: Double
    var surfaceAreaMm2: Double
    var centerOfMass: SIMD3<Double>
    var boundsMin: SIMD3<Double>
    var boundsMax: SIMD3<Double>
    var faceCount: Int
    var edgeCount: Int
    var solidCount: Int

    var volumeCm3: Double { volumeMm3 / 1000.0 }
}

enum PrimitiveKind: Int64, CaseIterable {
    case box = 0
    case cylinder = 1
    case sphere = 2
    case cone = 3
    case torus = 4

    var title: String {
        switch self {
        case .box: "Box"
        case .cylinder: "Cylinder"
        case .sphere: "Sphere"
        case .cone: "Cone"
        case .torus: "Torus"
        }
    }
}

enum BooleanOp: Int64 {
    case union = 0
    case subtract = 1
    case intersect = 2
}

enum ExtrudeMode: Int64 {
    case newBody = 0
    case union = 1
    case subtract = 2
}

enum SketchKind: Int64, CaseIterable {
    case rect = 0
    case roundedRect = 1
    case circle = 2
    case polygon = 3
    case slot = 4
}

enum ExportFormat {
    case step
    case iges
    case stlBinary
    case stlASCII
}

struct EditResult: Sendable {
    let model: MeshModel?
    let canUndo: Bool
    let canRedo: Bool
    let isDirty: Bool
    let nodeCount: Int
    let outNodeId: Int?
}

/// Manages one persistent XPC editing session with OpenCascade in SmolStepEditor.
final class EditorClient: @unchecked Sendable {
    enum EditorError: LocalizedError {
        case failed(String)
        case serviceUnavailable

        var errorDescription: String? {
            switch self {
            case .failed(let message): message
            case .serviceUnavailable: "The CAD editor service stopped unexpectedly."
            }
        }
    }

    private static let serviceName = "dev.rocry.smolstep.editor"
    private let connection: xpc_connection_t
    private let queue = DispatchQueue(label: "dev.rocry.smolstep.editor-client")
    private let tempDir: URL
    private var isClosed = false

    init() {
        connection = xpc_connection_create(Self.serviceName, nil)
        xpc_connection_set_event_handler(connection) { _ in }
        xpc_connection_resume(connection)
        tempDir = FileManager.default.temporaryDirectory
            .appending(path: "smolstep-edit-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    deinit {
        close()
    }

    func close() {
        queue.sync {
            guard !isClosed else { return }
            isClosed = true
            xpc_connection_cancel(connection)
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - Session lifecycle

    func newDocument() async throws -> EditResult {
        try await sendBlobCommand("new")
    }

    func open(fileURL: URL) async throws -> EditResult {
        let input = try FileHandle(forReadingFrom: fileURL)
        defer { try? input.close() }
        return try await sendBlobCommand("open") { msg in
            xpc_dictionary_set_fd(msg, "in", input.fileDescriptor)
        }
    }

    func markSaved() async throws {
        _ = try await send("mark_saved")
    }

    // MARK: - Export

    func export(to url: URL, format: ExportFormat) async throws {
        let tempURL = tempDir.appending(path: "export-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        guard FileManager.default.createFile(atPath: tempURL.path, contents: nil) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let output = try FileHandle(forUpdating: tempURL)
        defer { try? output.close() }
        let cmd: String
        var ascii: Int64 = 0
        switch format {
        case .step: cmd = "export_step"
        case .iges: cmd = "export_iges"
        case .stlBinary: cmd = "export_stl"; ascii = 0
        case .stlASCII: cmd = "export_stl"; ascii = 1
        }
        _ = try await send(cmd) { msg in
            xpc_dictionary_set_fd(msg, "out", output.fileDescriptor)
            if cmd == "export_stl" { xpc_dictionary_set_int64(msg, "ascii", ascii) }
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: url)
        }
    }

    // MARK: - Undo / Redo

    func undo() async throws -> EditResult { try await sendBlobCommand("undo") }
    func redo() async throws -> EditResult { try await sendBlobCommand("redo") }

    // MARK: - Primitives

    func addPrimitive(_ kind: PrimitiveKind, name: String? = nil, params: [Double],
                      origin: SIMD3<Double> = .zero) async throws -> EditResult {
        try await sendBlobCommand("add_primitive") { msg in
            xpc_dictionary_set_int64(msg, "kind", kind.rawValue)
            if let name { xpc_dictionary_set_string(msg, "name", name) }
            for i in 0..<min(params.count, 4) { xpc_dictionary_set_double(msg, "p\(i)", params[i]) }
            xpc_dictionary_set_double(msg, "ox", origin.x)
            xpc_dictionary_set_double(msg, "oy", origin.y)
            xpc_dictionary_set_double(msg, "oz", origin.z)
        }
    }

    // MARK: - Transforms

    func translate(nodeId: Int, delta: SIMD3<Double>) async throws -> EditResult {
        try await sendBlobCommand("translate") { msg in
            xpc_dictionary_set_int64(msg, "nodeId", Int64(nodeId))
            xpc_dictionary_set_double(msg, "dx", delta.x)
            xpc_dictionary_set_double(msg, "dy", delta.y)
            xpc_dictionary_set_double(msg, "dz", delta.z)
        }
    }

    func rotate(nodeId: Int, origin: SIMD3<Double>, axis: SIMD3<Double>, angleDeg: Double) async throws -> EditResult {
        try await sendBlobCommand("rotate") { msg in
            xpc_dictionary_set_int64(msg, "nodeId", Int64(nodeId))
            xpc_dictionary_set_double(msg, "ox", origin.x)
            xpc_dictionary_set_double(msg, "oy", origin.y)
            xpc_dictionary_set_double(msg, "oz", origin.z)
            xpc_dictionary_set_double(msg, "ax", axis.x)
            xpc_dictionary_set_double(msg, "ay", axis.y)
            xpc_dictionary_set_double(msg, "az", axis.z)
            xpc_dictionary_set_double(msg, "angle", angleDeg)
        }
    }

    func scale(nodeId: Int, center: SIMD3<Double>, factors: SIMD3<Double>) async throws -> EditResult {
        try await sendBlobCommand("scale") { msg in
            xpc_dictionary_set_int64(msg, "nodeId", Int64(nodeId))
            xpc_dictionary_set_double(msg, "cx", center.x)
            xpc_dictionary_set_double(msg, "cy", center.y)
            xpc_dictionary_set_double(msg, "cz", center.z)
            xpc_dictionary_set_double(msg, "sx", factors.x)
            xpc_dictionary_set_double(msg, "sy", factors.y)
            xpc_dictionary_set_double(msg, "sz", factors.z)
        }
    }

    func mirror(nodeId: Int, origin: SIMD3<Double>, normal: SIMD3<Double>, copy: Bool) async throws -> EditResult {
        try await sendBlobCommand("mirror") { msg in
            xpc_dictionary_set_int64(msg, "nodeId", Int64(nodeId))
            xpc_dictionary_set_double(msg, "ox", origin.x)
            xpc_dictionary_set_double(msg, "oy", origin.y)
            xpc_dictionary_set_double(msg, "oz", origin.z)
            xpc_dictionary_set_double(msg, "nx", normal.x)
            xpc_dictionary_set_double(msg, "ny", normal.y)
            xpc_dictionary_set_double(msg, "nz", normal.z)
            xpc_dictionary_set_int64(msg, "copy", copy ? 1 : 0)
        }
    }

    func duplicate(nodeId: Int, offset: SIMD3<Double> = .zero) async throws -> EditResult {
        try await sendBlobCommand("duplicate") { msg in
            xpc_dictionary_set_int64(msg, "nodeId", Int64(nodeId))
            xpc_dictionary_set_double(msg, "dx", offset.x)
            xpc_dictionary_set_double(msg, "dy", offset.y)
            xpc_dictionary_set_double(msg, "dz", offset.z)
        }
    }

    func linearPattern(nodeId: Int, count: Int, step: SIMD3<Double>) async throws -> EditResult {
        try await sendBlobCommand("linear_pattern") { msg in
            xpc_dictionary_set_int64(msg, "nodeId", Int64(nodeId))
            xpc_dictionary_set_int64(msg, "count", Int64(count))
            xpc_dictionary_set_double(msg, "dx", step.x)
            xpc_dictionary_set_double(msg, "dy", step.y)
            xpc_dictionary_set_double(msg, "dz", step.z)
        }
    }

    func circularPattern(nodeId: Int, count: Int, origin: SIMD3<Double>, axis: SIMD3<Double>,
                         totalAngleDeg: Double = 360) async throws -> EditResult {
        try await sendBlobCommand("circular_pattern") { msg in
            xpc_dictionary_set_int64(msg, "nodeId", Int64(nodeId))
            xpc_dictionary_set_int64(msg, "count", Int64(count))
            xpc_dictionary_set_double(msg, "ox", origin.x)
            xpc_dictionary_set_double(msg, "oy", origin.y)
            xpc_dictionary_set_double(msg, "oz", origin.z)
            xpc_dictionary_set_double(msg, "ax", axis.x)
            xpc_dictionary_set_double(msg, "ay", axis.y)
            xpc_dictionary_set_double(msg, "az", axis.z)
            xpc_dictionary_set_double(msg, "angle", totalAngleDeg)
        }
    }

    // MARK: - Booleans & Direct Modeling

    func boolean(_ op: BooleanOp, target: Int, tool: Int, keepTool: Bool = false) async throws -> EditResult {
        try await sendBlobCommand("boolean") { msg in
            xpc_dictionary_set_int64(msg, "op", op.rawValue)
            xpc_dictionary_set_int64(msg, "target", Int64(target))
            xpc_dictionary_set_int64(msg, "tool", Int64(tool))
            xpc_dictionary_set_int64(msg, "keepTool", keepTool ? 1 : 0)
        }
    }

    func fillet(nodeId: Int, radius: Double) async throws -> EditResult {
        try await sendBlobCommand("fillet") { msg in
            xpc_dictionary_set_int64(msg, "nodeId", Int64(nodeId))
            xpc_dictionary_set_double(msg, "radius", radius)
        }
    }

    func chamfer(nodeId: Int, distance: Double) async throws -> EditResult {
        try await sendBlobCommand("chamfer") { msg in
            xpc_dictionary_set_int64(msg, "nodeId", Int64(nodeId))
            xpc_dictionary_set_double(msg, "distance", distance)
        }
    }

    func shell(nodeId: Int, thickness: Double) async throws -> EditResult {
        try await sendBlobCommand("shell") { msg in
            xpc_dictionary_set_int64(msg, "nodeId", Int64(nodeId))
            xpc_dictionary_set_double(msg, "thickness", thickness)
        }
    }

    func extrudeFace(nodeId: Int, faceIndex: Int, distance: Double, mode: ExtrudeMode = .union) async throws -> EditResult {
        try await sendBlobCommand("extrude_face") { msg in
            xpc_dictionary_set_int64(msg, "nodeId", Int64(nodeId))
            xpc_dictionary_set_int64(msg, "faceIndex", Int64(faceIndex))
            xpc_dictionary_set_double(msg, "distance", distance)
            xpc_dictionary_set_int64(msg, "mode", mode.rawValue)
        }
    }

    func splitByPlane(nodeId: Int, origin: SIMD3<Double>, normal: SIMD3<Double>) async throws -> EditResult {
        try await sendBlobCommand("split") { msg in
            xpc_dictionary_set_int64(msg, "nodeId", Int64(nodeId))
            xpc_dictionary_set_double(msg, "ox", origin.x)
            xpc_dictionary_set_double(msg, "oy", origin.y)
            xpc_dictionary_set_double(msg, "oz", origin.z)
            xpc_dictionary_set_double(msg, "nx", normal.x)
            xpc_dictionary_set_double(msg, "ny", normal.y)
            xpc_dictionary_set_double(msg, "nz", normal.z)
        }
    }

    // MARK: - Scene metadata

    func delete(nodeId: Int) async throws -> EditResult {
        try await sendBlobCommand("delete") { msg in
            xpc_dictionary_set_int64(msg, "nodeId", Int64(nodeId))
        }
    }

    func rename(nodeId: Int, name: String) async throws -> EditResult {
        try await sendBlobCommand("rename") { msg in
            xpc_dictionary_set_int64(msg, "nodeId", Int64(nodeId))
            xpc_dictionary_set_string(msg, "name", name)
        }
    }

    func setColor(nodeId: Int, r: Double, g: Double, b: Double, a: Double = 1.0) async throws -> EditResult {
        try await sendBlobCommand("set_color") { msg in
            xpc_dictionary_set_int64(msg, "nodeId", Int64(nodeId))
            xpc_dictionary_set_double(msg, "r", r)
            xpc_dictionary_set_double(msg, "g", g)
            xpc_dictionary_set_double(msg, "b", b)
            xpc_dictionary_set_double(msg, "a", a)
        }
    }

    func alignToGround(nodeId: Int) async throws -> EditResult {
        try await sendBlobCommand("align_to_ground") { msg in
            xpc_dictionary_set_int64(msg, "nodeId", Int64(nodeId))
        }
    }

    func centerOnOrigin(nodeId: Int) async throws -> EditResult {
        try await sendBlobCommand("center_on_origin") { msg in
            xpc_dictionary_set_int64(msg, "nodeId", Int64(nodeId))
        }
    }

    func pickFace(nodeId: Int, origin: SIMD3<Double>, direction: SIMD3<Double>) async throws
        -> (faceIndex: Int, point: SIMD3<Double>, normal: SIMD3<Double>) {
        let reply = try await send("pick_face") { msg in
            xpc_dictionary_set_int64(msg, "nodeId", Int64(nodeId))
            xpc_dictionary_set_double(msg, "ox", origin.x)
            xpc_dictionary_set_double(msg, "oy", origin.y)
            xpc_dictionary_set_double(msg, "oz", origin.z)
            xpc_dictionary_set_double(msg, "dx", direction.x)
            xpc_dictionary_set_double(msg, "dy", direction.y)
            xpc_dictionary_set_double(msg, "dz", direction.z)
        }.value
        return (
            faceIndex: Int(xpc_dictionary_get_int64(reply, "faceIndex")),
            point: SIMD3(xpc_dictionary_get_double(reply, "px"),
                         xpc_dictionary_get_double(reply, "py"),
                         xpc_dictionary_get_double(reply, "pz")),
            normal: SIMD3(xpc_dictionary_get_double(reply, "nx"),
                          xpc_dictionary_get_double(reply, "ny"),
                          xpc_dictionary_get_double(reply, "nz"))
        )
    }

    // MARK: - Module 4: Sketch -> Solid (Extrude, Revolve, Loft, Sweep)

    func extrudeSketch(_ kind: SketchKind, name: String? = nil, params: [Double],
                       origin: SIMD3<Double> = .zero, normal: SIMD3<Double> = SIMD3(0, 0, 1),
                       distance: Double) async throws -> EditResult {
        try await sendBlobCommand("extrude_sketch") { msg in
            xpc_dictionary_set_int64(msg, "kind", kind.rawValue)
            if let name { xpc_dictionary_set_string(msg, "name", name) }
            for i in 0..<min(params.count, 4) { xpc_dictionary_set_double(msg, "p\(i)", params[i]) }
            xpc_dictionary_set_double(msg, "ox", origin.x)
            xpc_dictionary_set_double(msg, "oy", origin.y)
            xpc_dictionary_set_double(msg, "oz", origin.z)
            xpc_dictionary_set_double(msg, "nx", normal.x)
            xpc_dictionary_set_double(msg, "ny", normal.y)
            xpc_dictionary_set_double(msg, "nz", normal.z)
            xpc_dictionary_set_double(msg, "distance", distance)
        }
    }

    func revolveSketch(_ kind: SketchKind, name: String? = nil, params: [Double],
                       offsetX: Double, offsetZ: Double = 0, angleDeg: Double = 360) async throws -> EditResult {
        try await sendBlobCommand("revolve_sketch") { msg in
            xpc_dictionary_set_int64(msg, "kind", kind.rawValue)
            if let name { xpc_dictionary_set_string(msg, "name", name) }
            for i in 0..<min(params.count, 4) { xpc_dictionary_set_double(msg, "p\(i)", params[i]) }
            xpc_dictionary_set_double(msg, "offsetX", offsetX)
            xpc_dictionary_set_double(msg, "offsetZ", offsetZ)
            xpc_dictionary_set_double(msg, "angle", angleDeg)
        }
    }

    func loftCircleToRect(name: String? = nil, radius: Double, width: Double, depth: Double,
                          height: Double) async throws -> EditResult {
        try await sendBlobCommand("loft_circle_to_rect") { msg in
            if let name { xpc_dictionary_set_string(msg, "name", name) }
            xpc_dictionary_set_double(msg, "radius", radius)
            xpc_dictionary_set_double(msg, "width", width)
            xpc_dictionary_set_double(msg, "depth", depth)
            xpc_dictionary_set_double(msg, "height", height)
        }
    }

    func sweepPipe(name: String? = nil, radius: Double, points: [SIMD3<Double>]) async throws -> EditResult {
        try await sendBlobCommand("sweep_pipe") { msg in
            if let name { xpc_dictionary_set_string(msg, "name", name) }
            xpc_dictionary_set_double(msg, "radius", radius)
            xpc_dictionary_set_int64(msg, "count", Int64(min(points.count, 4)))
            for i in 0..<min(points.count, 4) {
                xpc_dictionary_set_double(msg, "x\(i)", points[i].x)
                xpc_dictionary_set_double(msg, "y\(i)", points[i].y)
                xpc_dictionary_set_double(msg, "z\(i)", points[i].z)
            }
        }
    }

    // MARK: - Module 5: Fusion 360-style 1-click Hole / Counterbore

    func addHole(nodeId: Int, center: SIMD3<Double>, direction: SIMD3<Double> = SIMD3(0, 0, -1),
                 diameter: Double, depth: Double, cboreDiameter: Double = 0,
                 cboreDepth: Double = 0) async throws -> EditResult {
        try await sendBlobCommand("add_hole") { msg in
            xpc_dictionary_set_int64(msg, "nodeId", Int64(nodeId))
            xpc_dictionary_set_double(msg, "cx", center.x)
            xpc_dictionary_set_double(msg, "cy", center.y)
            xpc_dictionary_set_double(msg, "cz", center.z)
            xpc_dictionary_set_double(msg, "dx", direction.x)
            xpc_dictionary_set_double(msg, "dy", direction.y)
            xpc_dictionary_set_double(msg, "dz", direction.z)
            xpc_dictionary_set_double(msg, "diameter", diameter)
            xpc_dictionary_set_double(msg, "depth", depth)
            xpc_dictionary_set_double(msg, "cboreDiameter", cboreDiameter)
            xpc_dictionary_set_double(msg, "cboreDepth", cboreDepth)
        }
    }

    // MARK: - Exact Measurements

    func measure(nodeId: Int) async throws -> PartMeasurement {
        let reply = try await send("measure") { msg in
            xpc_dictionary_set_int64(msg, "nodeId", Int64(nodeId))
        }.value
        return PartMeasurement(
            volumeMm3: xpc_dictionary_get_double(reply, "volumeMm3"),
            surfaceAreaMm2: xpc_dictionary_get_double(reply, "surfaceAreaMm2"),
            centerOfMass: SIMD3(xpc_dictionary_get_double(reply, "comX"),
                                xpc_dictionary_get_double(reply, "comY"),
                                xpc_dictionary_get_double(reply, "comZ")),
            boundsMin: SIMD3(xpc_dictionary_get_double(reply, "minX"),
                             xpc_dictionary_get_double(reply, "minY"),
                             xpc_dictionary_get_double(reply, "minZ")),
            boundsMax: SIMD3(xpc_dictionary_get_double(reply, "maxX"),
                             xpc_dictionary_get_double(reply, "maxY"),
                             xpc_dictionary_get_double(reply, "maxZ")),
            faceCount: Int(xpc_dictionary_get_int64(reply, "faceCount")),
            edgeCount: Int(xpc_dictionary_get_int64(reply, "edgeCount")),
            solidCount: Int(xpc_dictionary_get_int64(reply, "solidCount")))
    }

    // MARK: - XPC Transport

    private func sendBlobCommand(_ cmd: String, _ configure: (xpc_object_t) -> Void = { _ in }) async throws -> EditResult {
        let blobURL = tempDir.appending(path: "scene-\(UUID().uuidString).smolblob")
        defer { try? FileManager.default.removeItem(at: blobURL) }
        guard FileManager.default.createFile(atPath: blobURL.path, contents: nil) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let output = try FileHandle(forUpdating: blobURL)
        defer { try? output.close() }
        let reply = try await send(cmd) { msg in
            xpc_dictionary_set_fd(msg, "out", output.fileDescriptor)
            configure(msg)
        }.value
        let model = try? MeshModel(contentsOf: blobURL)
        let nodeIdVal = xpc_dictionary_get_value(reply, "outNodeId")
        let outNodeId = nodeIdVal.map { Int(xpc_int64_get_value($0)) }
        return EditResult(
            model: model,
            canUndo: xpc_dictionary_get_bool(reply, "canUndo"),
            canRedo: xpc_dictionary_get_bool(reply, "canRedo"),
            isDirty: xpc_dictionary_get_bool(reply, "isDirty"),
            nodeCount: Int(xpc_dictionary_get_int64(reply, "nodeCount")),
            outNodeId: outNodeId)
    }

    private struct SendableReply: @unchecked Sendable {
        let value: xpc_object_t
    }

    private func send(_ cmd: String, _ configure: (xpc_object_t) -> Void = { _ in }) async throws -> SendableReply {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<SendableReply, Error>) in
            let msg = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_string(msg, "cmd", cmd)
            configure(msg)
            xpc_connection_send_message_with_reply(connection, msg, queue) { reply in
                guard xpc_get_type(reply) == XPC_TYPE_DICTIONARY else {
                    continuation.resume(throwing: EditorError.serviceUnavailable)
                    return
                }
                let status = xpc_dictionary_get_int64(reply, "status")
                if status == 0 {
                    continuation.resume(returning: SendableReply(value: reply))
                } else {
                    let text = xpc_dictionary_get_string(reply, "error").map { String(cString: $0) } ?? "Operation failed."
                    continuation.resume(throwing: EditorError.failed(text))
                }
            }
        }
    }
}
