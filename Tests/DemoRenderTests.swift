import XCTest
import simd
@testable import SmolStep

/// Renders offscreen Metal screenshots and demo animation frames of every CAD editing feature
/// when SMOLSTEP_DEMO_DIR is set in the environment.
@MainActor
final class DemoRenderTests: XCTestCase {
    func testRenderScreenshotsAndDemoFrames() throws {
        guard let dirPath = ProcessInfo.processInfo.environment["SMOLSTEP_DEMO_DIR"], !dirPath.isEmpty else {
            throw XCTSkip("Set SMOLSTEP_DEMO_DIR to render screenshots and demo frames.")
        }
        let dir = URL(fileURLWithPath: dirPath, isDirectory: true)
        let framesDir = dir.appending(path: "frames", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: framesDir, withIntermediateDirectories: true)

        guard let renderer = Renderer(pixelFormat: .bgra8Unorm) else {
            throw XCTSkip("No Metal GPU available on this runner.")
        }

        func loadModel(_ name: String) throws -> MeshModel {
            try MeshModel(contentsOf: dir.appending(path: "\(name).smolblob"))
        }

        func shot(_ blob: String, out: String, yaw: Float = -.pi / 4, pitch: Float = .pi / 5.5,
                  selectFirst: Bool = false, showGrid: Bool = true, xray: Bool = false,
                  section: SectionSettings = SectionSettings(), explode: Float = 0,
                  preset: Camera.ViewPreset? = nil, distanceScale: Float = 1.0,
                  displayMode: DisplayMode = .shadedWithEdges, orthographic: Bool = false) throws {
            let model = try loadModel(blob)
            let state = DocumentState(model: model)
            state.showGrid = showGrid
            state.xray = xray
            state.section = section
            state.explode = explode
            state.displayMode = displayMode
            if selectFirst && !model.nodes.isEmpty {
                state.selection = [.node(0)]
            }
            renderer.load(model, preserveCamera: false)
            renderer.camera.isOrthographic = orthographic
            if let preset {
                renderer.camera.setPreset(preset)
            } else {
                renderer.camera.yaw = yaw
                renderer.camera.pitch = pitch
            }
            if model.nodes.isEmpty {
                renderer.camera.fit(center: .zero, radius: 55)
            } else {
                let offsets = state.offsets
                let (lo, hi) = state.displayedBounds(offsets: offsets)
                let radius = max(simd_length(hi - lo) * 0.5, 10)
                renderer.camera.fit(center: (lo + hi) * 0.5, radius: radius * distanceScale)
            }
            renderer.scene = state.sceneState(offsets: state.offsets)
            try renderer.renderToPNG(width: 1280, height: 800, to: dir.appending(path: "\(out).png"))
        }

        // Core feature screenshots
        try shot("01_empty", out: "01_empty_canvas", distanceScale: 1.0)
        try shot("02_primitives", out: "02_primitives", yaw: -.pi / 3.4, pitch: .pi / 5.2, distanceScale: 1.05)
        try shot("03_boolean", out: "03_boolean_subtract", yaw: -.pi / 4.2, pitch: .pi / 4.6, selectFirst: true, distanceScale: 1.1)
        try shot("04_fillet", out: "04_fillet_housing", yaw: -.pi / 3.8, pitch: .pi / 4.8, distanceScale: 1.05)
        try shot("04_fillet_chamfer", out: "05_fillet_vs_chamfer", yaw: -.pi / 4.0, pitch: .pi / 5.0, distanceScale: 1.05)
        try shot("05_split", out: "06_split_plane", yaw: -.pi / 3.6, pitch: .pi / 5.8, selectFirst: true, distanceScale: 1.1)
        try shot("06_patterns", out: "07_patterns_and_mirror", yaw: -.pi / 3.5, pitch: .pi / 4.4, distanceScale: 1.05)
        try shot("07_extrude", out: "08_extrude_face", yaw: -.pi / 4.0, pitch: .pi / 5.2, selectFirst: true, distanceScale: 1.15)
        try shot("04_fillet", out: "09_section_and_xray", yaw: -.pi / 4.2, pitch: .pi / 4.8,
                 xray: false, section: SectionSettings(enabled: true, axis: 1, position: 0.52, flipped: false),
                 distanceScale: 1.08)
        if FileManager.default.fileExists(atPath: dir.appending(path: "09_sketch_extrude.smolblob").path) {
            try shot("09_sketch_extrude", out: "12_sketch_extrude", yaw: -.pi / 3.8, pitch: .pi / 4.8, distanceScale: 1.08)
        }
        if FileManager.default.fileExists(atPath: dir.appending(path: "10_revolve.smolblob").path) {
            try shot("10_revolve", out: "13_revolve_profile", yaw: -.pi / 3.2, pitch: .pi / 5.0, distanceScale: 1.1)
        }
        if FileManager.default.fileExists(atPath: dir.appending(path: "11_loft.smolblob").path) {
            try shot("11_loft", out: "14_loft_transition", yaw: -.pi / 3.6, pitch: .pi / 5.4, distanceScale: 1.1)
            try shot("11_loft", out: "17_draft_analysis", yaw: -.pi / 3.6, pitch: .pi / 5.4, distanceScale: 1.1,
                     displayMode: .draftAnalysis)
        }
        if FileManager.default.fileExists(atPath: dir.appending(path: "12_sweep_pipe.smolblob").path) {
            try shot("12_sweep_pipe", out: "15_sweep_pipe", yaw: -.pi / 3.8, pitch: .pi / 5.2, distanceScale: 1.1)
            try shot("12_sweep_pipe", out: "16_overhang_analysis", yaw: -.pi / 3.8, pitch: .pi / 5.2, distanceScale: 1.1,
                     displayMode: .overhangAnalysis)
        }
        try shot("04_fillet", out: "18_wireframe_mode", yaw: -.pi / 3.8, pitch: .pi / 4.8, distanceScale: 1.05,
                 displayMode: .wireframe)
        try shot("04_fillet", out: "19_orthographic_view", yaw: -.pi / 3.8, pitch: .pi / 4.8, distanceScale: 1.05,
                 orthographic: true)
        if FileManager.default.fileExists(atPath: dir.appending(path: "08_fixture.smolblob").path) {
            try shot("08_fixture", out: "10_step_assembly_exploded", yaw: -.pi / 3.6, pitch: .pi / 5.2,
                     showGrid: false, explode: 0.65, distanceScale: 1.08)
            try shot("08_fixture", out: "11_step_assembly_top", showGrid: false, preset: .top, distanceScale: 1.05)
        }

        // Smooth video demo: primitives -> boolean -> fillet -> split -> patterns -> sketch/revolve/loft/sweep -> explode
        var frameIndex = 0
        func renderOrbit(blob: String, frames: Int, yawStart: Float, yawSpan: Float, pitch: Float,
                         explodeFrom: Float = 0, explodeTo: Float = 0, showGrid: Bool = true,
                         selectFirst: Bool = false, displayMode: DisplayMode = .shadedWithEdges) throws {
            let model = try loadModel(blob)
            let state = DocumentState(model: model)
            state.showGrid = showGrid
            state.displayMode = displayMode
            if selectFirst && !model.nodes.isEmpty { state.selection = [.node(0)] }
            renderer.load(model, preserveCamera: false)
            for i in 0..<frames {
                let p = Float(i) / Float(max(frames - 1, 1))
                let eased = p < 0.5 ? 2 * p * p : 1 - pow(-2 * p + 2, 2) / 2
                state.explode = explodeFrom + (explodeTo - explodeFrom) * eased
                let offsets = state.offsets
                let (lo, hi) = state.displayedBounds(offsets: offsets)
                let radius = max(simd_length(hi - lo) * 0.5, 10)
                renderer.camera.yaw = yawStart + yawSpan * p
                renderer.camera.pitch = pitch
                renderer.camera.fit(center: (lo + hi) * 0.5, radius: radius * 1.1)
                renderer.scene = state.sceneState(offsets: offsets)
                let url = framesDir.appending(path: String(format: "frame_%04d.png", frameIndex))
                try renderer.renderToPNG(width: 960, height: 600, to: url)
                frameIndex += 1
            }
        }

        try renderOrbit(blob: "02_primitives", frames: 16, yawStart: -1.1, yawSpan: 0.9, pitch: 0.56)
        try renderOrbit(blob: "03_boolean", frames: 14, yawStart: -0.9, yawSpan: 0.7, pitch: 0.62, selectFirst: true)
        try renderOrbit(blob: "04_fillet", frames: 14, yawStart: -0.8, yawSpan: 0.8, pitch: 0.58)
        try renderOrbit(blob: "05_split", frames: 14, yawStart: -1.0, yawSpan: 0.75, pitch: 0.52, selectFirst: true)
        try renderOrbit(blob: "06_patterns", frames: 14, yawStart: -0.9, yawSpan: 0.9, pitch: 0.68)
        if FileManager.default.fileExists(atPath: dir.appending(path: "09_sketch_extrude.smolblob").path) {
            try renderOrbit(blob: "09_sketch_extrude", frames: 14, yawStart: -0.9, yawSpan: 0.8, pitch: 0.60)
        }
        if FileManager.default.fileExists(atPath: dir.appending(path: "10_revolve.smolblob").path) {
            try renderOrbit(blob: "10_revolve", frames: 14, yawStart: -1.2, yawSpan: 1.0, pitch: 0.60)
        }
        if FileManager.default.fileExists(atPath: dir.appending(path: "11_loft.smolblob").path) {
            try renderOrbit(blob: "11_loft", frames: 14, yawStart: -0.9, yawSpan: 1.0, pitch: 0.55)
            try renderOrbit(blob: "11_loft", frames: 14, yawStart: -0.9, yawSpan: 1.0, pitch: 0.55, displayMode: .draftAnalysis)
        }
        if FileManager.default.fileExists(atPath: dir.appending(path: "12_sweep_pipe.smolblob").path) {
            try renderOrbit(blob: "12_sweep_pipe", frames: 14, yawStart: -1.0, yawSpan: 1.0, pitch: 0.55)
            try renderOrbit(blob: "12_sweep_pipe", frames: 14, yawStart: -1.0, yawSpan: 1.0, pitch: 0.55, displayMode: .overhangAnalysis)
        }
        try renderOrbit(blob: "04_fillet", frames: 12, yawStart: -0.8, yawSpan: 0.7, pitch: 0.56, displayMode: .wireframe)
        if FileManager.default.fileExists(atPath: dir.appending(path: "08_fixture.smolblob").path) {
            try renderOrbit(blob: "08_fixture", frames: 20, yawStart: -1.0, yawSpan: 1.1, pitch: 0.58,
                            explodeFrom: 0.0, explodeTo: 0.75, showGrid: false)
        }
    }
}
