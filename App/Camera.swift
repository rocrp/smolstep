import simd

/// Turntable camera around a target, Z up (CAD convention).
struct Camera {
    var target = SIMD3<Float>(0, 0, 0)
    var distance: Float = 100
    var yaw: Float = -.pi / 4       // around Z
    var pitch: Float = .pi / 6      // above the XY plane
    var fieldOfView: Float = .pi / 5
    var sceneRadius: Float = 50

    mutating func fit(center: SIMD3<Float>, radius: Float) {
        target = center
        sceneRadius = radius
        distance = radius / sin(fieldOfView / 2) * 1.1
    }

    mutating func orbit(dx: Float, dy: Float) {
        yaw -= dx * 0.01
        pitch = min(max(pitch + dy * 0.01, -.pi / 2 + 0.001), .pi / 2 - 0.001)
    }

    mutating func pan(dx: Float, dy: Float, viewHeight: Float) {
        let worldPerPoint = 2 * distance * tan(fieldOfView / 2) / max(viewHeight, 1)
        let (right, up) = (rightVector, upVector)
        target += (-right * dx + up * dy) * worldPerPoint
    }

    mutating func zoom(factor: Float) {
        distance = min(max(distance * factor, sceneRadius * 0.01), sceneRadius * 50)
    }

    var forward: SIMD3<Float> {  // from eye towards target
        -SIMD3(cos(pitch) * cos(yaw), cos(pitch) * sin(yaw), sin(pitch))
    }
    var eye: SIMD3<Float> { target - forward * distance }
    var rightVector: SIMD3<Float> { simd_normalize(simd_cross(forward, SIMD3(0, 0, 1))) }
    var upVector: SIMD3<Float> { simd_cross(rightVector, forward) }

    func viewMatrix() -> simd_float4x4 {
        let f = forward, r = rightVector, u = upVector, e = eye
        return simd_float4x4(rows: [
            SIMD4(r.x, r.y, r.z, -simd_dot(r, e)),
            SIMD4(u.x, u.y, u.z, -simd_dot(u, e)),
            SIMD4(-f.x, -f.y, -f.z, simd_dot(f, e)),
            SIMD4(0, 0, 0, 1),
        ])
    }

    enum ViewPreset {
        case top, front, right, isometric
    }

    mutating func setPreset(_ preset: ViewPreset) {
        switch preset {
        case .top:
            yaw = -.pi / 2
            pitch = .pi / 2 - 0.002
        case .front:
            yaw = -.pi / 2
            pitch = 0
        case .right:
            yaw = 0
            pitch = 0
        case .isometric:
            yaw = -.pi / 4
            pitch = .pi / 6
        }
    }

    func projectionMatrix(aspect: Float) -> simd_float4x4 {
        let near = max(distance - sceneRadius * 3, distance * 0.01)
        let far = distance + sceneRadius * 3
        let y = 1 / tan(fieldOfView / 2), x = y / max(aspect, 0.01)
        let z = far / (near - far)
        return simd_float4x4(rows: [
            SIMD4(x, 0, 0, 0),
            SIMD4(0, y, 0, 0),
            SIMD4(0, 0, z, z * near),
            SIMD4(0, 0, -1, 0),
        ])
    }
}
