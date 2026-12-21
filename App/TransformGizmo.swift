import Foundation
import simd

/// Hit-testable Shapr3D-style 3D Transform Gizmo (X/Y/Z translate arrows + rotate rings)
/// with built-in SnapEngine for grid, origin, and bounding-box center snapping.
struct TransformGizmo {
    enum Handle: Equatable {
        case translateX, translateY, translateZ
        case rotateX, rotateY, rotateZ

        var axis: SIMD3<Float> {
            switch self {
            case .translateX, .rotateX: SIMD3(1, 0, 0)
            case .translateY, .rotateY: SIMD3(0, 1, 0)
            case .translateZ, .rotateZ: SIMD3(0, 0, 1)
            }
        }

        var isRotation: Bool {
            switch self {
            case .rotateX, .rotateY, .rotateZ: true
            default: false
            }
        }
    }

    var origin: SIMD3<Float> = .zero
    var scale: Float = 20
    var activeHandle: Handle?
    var copyMode: Bool = false
    var snapEnabled: Bool = true
    var snapStep: Float = 1.0 // mm

    /// Projects a world point into view-space points (top-left origin? No, pass viewBounds directly).
    static func project(_ world: SIMD3<Float>, viewProj: simd_float4x4, viewSize: CGSize) -> CGPoint? {
        let clip = viewProj * SIMD4<Float>(world, 1)
        guard clip.w > 1e-4 else { return nil }
        let ndc = SIMD3<Float>(clip.x, clip.y, clip.z) / clip.w
        return CGPoint(
            x: CGFloat((ndc.x * 0.5 + 0.5)) * viewSize.width,
            y: CGFloat((ndc.y * 0.5 + 0.5)) * viewSize.height
        )
    }

    /// Distance from point `p` to line segment `a–b`.
    private static func distToSegment(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let vx = b.x - a.x, vy = b.y - a.y
        let len2 = vx * vx + vy * vy
        guard len2 > 1e-5 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * vx + (p.y - a.y) * vy) / len2))
        let px = a.x + t * vx, py = a.y + t * vy
        return hypot(p.x - px, p.y - py)
    }

    /// Hit-tests the 3 translate arrows around `origin` in screen space.
    func hitTest(point: CGPoint, viewProj: simd_float4x4, viewSize: CGSize, threshold: CGFloat = 12) -> Handle? {
        guard let p0 = Self.project(origin, viewProj: viewProj, viewSize: viewSize) else { return nil }
        let handles: [Handle] = [.translateX, .translateY, .translateZ]
        var best: (Handle, CGFloat)?
        for h in handles {
            let tip = origin + h.axis * scale
            guard let p1 = Self.project(tip, viewProj: viewProj, viewSize: viewSize) else { continue }
            let d = Self.distToSegment(point, p0, p1)
            if d <= threshold && (best == nil || d < best!.1) {
                best = (h, d)
            }
        }
        return best?.0
    }

    /// Converts a 2D screen drag delta into a snapped world-space translation along `handle.axis`.
    func worldDelta(for handle: Handle, screenDelta: CGPoint, viewProj: simd_float4x4,
                    viewSize: CGSize, worldPerPoint: Float) -> SIMD3<Float> {
        if handle.isRotation { return .zero }
        guard let p0 = Self.project(origin, viewProj: viewProj, viewSize: viewSize),
              let p1 = Self.project(origin + handle.axis * scale, viewProj: viewProj, viewSize: viewSize) else {
            return .zero
        }
        let dir2D = SIMD2<Float>(Float(p1.x - p0.x), Float(p1.y - p0.y))
        let len = simd_length(dir2D)
        guard len > 1e-3 else { return .zero }
        let unit2D = dir2D / len
        let projPx = simd_dot(SIMD2<Float>(Float(screenDelta.x), Float(screenDelta.y)), unit2D)
        var raw = projPx * worldPerPoint
        if snapEnabled && snapStep > 0 {
            raw = (raw / snapStep).rounded() * snapStep
        }
        return handle.axis * raw
    }

    /// Snaps a candidate world position against grid step, origin, and optional target points.
    func snap(_ point: SIMD3<Float>, targets: [SIMD3<Float>] = [], tolerance: Float = 2.0) -> (SIMD3<Float>, String?) {
        guard snapEnabled else { return (point, nil) }
        if simd_length(point) <= tolerance {
            return (.zero, "Origin")
        }
        for t in targets where simd_length(point - t) <= tolerance {
            return (t, "Center")
        }
        guard snapStep > 0 else { return (point, nil) }
        let s = SIMD3<Float>(
            (point.x / snapStep).rounded() * snapStep,
            (point.y / snapStep).rounded() * snapStep,
            (point.z / snapStep).rounded() * snapStep
        )
        return (s, String(format: "Grid %.0fmm", snapStep))
    }
}
