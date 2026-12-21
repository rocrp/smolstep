import AppKit
import MetalKit

/// MTKView that turns mouse and trackpad input into camera moves and picks.
/// Drag: orbit. Right-drag, middle-drag or Option-drag: pan. Scroll wheel or pinch: zoom.
/// Trackpad two-finger scroll: orbit (Shift: pan). Click: select (Command: add). Double-click: fit.
final class ViewerMTKView: MTKView {
    var renderer: Renderer?
    var onPick: ((Int?, _ extend: Bool) -> Void)?
    var onFit: (() -> Void)?
    var onCameraChanged: (() -> Void)?
    private var dragged = false

    override var acceptsFirstResponder: Bool { true }

    private func changed() {
        needsDisplay = true
        onCameraChanged?()
    }

    override func mouseDown(with event: NSEvent) {
        dragged = false
        if event.clickCount == 2 { onFit?() }
    }

    override func mouseUp(with event: NSEvent) {
        guard !dragged, event.clickCount == 1, let renderer else { return }
        let point = convert(event.locationInWindow, from: nil)
        onPick?(renderer.pick(at: point, in: bounds.size), event.modifierFlags.contains(.command))
    }

    override func mouseDragged(with event: NSEvent) {
        dragged = true
        var optionPans = event.modifierFlags.contains(.option)
        #if !QUICKLOOK
        if NavigationPreset.current == .solidworks { optionPans = false }
        #endif
        if optionPans {
            renderer?.camera.pan(dx: Float(event.deltaX), dy: Float(event.deltaY), viewHeight: Float(bounds.height))
        } else {
            renderer?.camera.orbit(dx: Float(event.deltaX), dy: Float(event.deltaY))
        }
        changed()
    }

    override func rightMouseDragged(with event: NSEvent) {
        #if !QUICKLOOK
        if NavigationPreset.current == .shapr3d && !event.modifierFlags.contains(.shift) {
            renderer?.camera.orbit(dx: Float(event.deltaX), dy: Float(event.deltaY))
            changed()
            return
        }
        #endif
        renderer?.camera.pan(dx: Float(event.deltaX), dy: Float(event.deltaY), viewHeight: Float(bounds.height))
        changed()
    }

    override func otherMouseDragged(with event: NSEvent) {
        #if !QUICKLOOK
        let preset = NavigationPreset.current
        let wantsOrbit = (preset == .fusion360 && event.modifierFlags.contains(.shift))
            || (preset == .solidworks && !event.modifierFlags.contains(.control))
        if wantsOrbit {
            renderer?.camera.orbit(dx: Float(event.deltaX), dy: Float(event.deltaY))
            changed()
            return
        }
        #endif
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
