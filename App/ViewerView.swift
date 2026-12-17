import MetalKit
import SwiftUI

/// MTKView that turns mouse and trackpad input into camera moves.
/// Drag: orbit. Right-drag or Option-drag: pan. Scroll wheel or pinch: zoom.
/// Trackpad two-finger scroll: orbit (Shift: pan). Double-click: fit.
final class ViewerMTKView: MTKView {
    var renderer: Renderer?

    override var acceptsFirstResponder: Bool { true }

    private func changed() { needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { renderer?.fitCamera(); changed() }
    }

    override func mouseDragged(with event: NSEvent) {
        if event.modifierFlags.contains(.option) {
            renderer?.camera.pan(dx: Float(event.deltaX), dy: Float(event.deltaY), viewHeight: Float(bounds.height))
        } else {
            renderer?.camera.orbit(dx: Float(event.deltaX), dy: Float(event.deltaY))
        }
        changed()
    }

    override func rightMouseDragged(with event: NSEvent) {
        renderer?.camera.pan(dx: Float(event.deltaX), dy: Float(event.deltaY), viewHeight: Float(bounds.height))
        changed()
    }

    override func scrollWheel(with event: NSEvent) {
        if event.hasPreciseScrollingDeltas {
            let (dx, dy) = (Float(event.scrollingDeltaX), Float(event.scrollingDeltaY))
            if event.modifierFlags.contains(.shift) {
                renderer?.camera.pan(dx: -dx, dy: -dy, viewHeight: Float(bounds.height))
            } else {
                renderer?.camera.orbit(dx: -dx, dy: -dy)
            }
        } else {
            renderer?.camera.zoom(factor: pow(1.1, Float(-event.scrollingDeltaY)))
        }
        changed()
    }

    override func magnify(with event: NSEvent) {
        renderer?.camera.zoom(factor: Float(1 / (1 + event.magnification)))
        changed()
    }
}

struct ViewerView: NSViewRepresentable {
    let document: DocumentState
    let fitRequest: Int

    final class Coordinator {
        var renderer: Renderer?
        var fitRequest = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ViewerMTKView {
        let view = ViewerMTKView(frame: .zero, device: nil)
        let renderer = Renderer(view: view)
        view.renderer = renderer
        view.delegate = renderer
        context.coordinator.renderer = renderer
        return view
    }

    func updateNSView(_ view: ViewerMTKView, context: Context) {
        guard let renderer = context.coordinator.renderer else { return }
        // Reading these observable properties here makes SwiftUI call updateNSView when they change.
        renderer.load(document.model)
        let selected = document.selectedNodes
        if renderer.selection != selected { renderer.selection = selected }
        renderer.showEdges = document.showEdges
        renderer.offsets = document.offsets
        renderer.camera.sceneRadius = document.model.radius * (1 + 2 * ExplodeLayout.spread * document.explode)
        if context.coordinator.fitRequest != fitRequest {
            context.coordinator.fitRequest = fitRequest
            renderer.fitCamera()
        }
        view.needsDisplay = true
    }
}
