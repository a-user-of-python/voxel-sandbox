import SwiftUI
import MetalKit

/// MTKView wrapper with touch controls (spec §13, adapted):
/// - Fly mode: one-finger drag orbits, two-finger drag pans, pinch zooms
/// - Player mode: one-finger drag on the right side looks around (the
///   left side carries the SwiftUI joystick); pinch/pan are inert
/// - tap: apply the current tool at that point
/// - long press: inspect the voxel at that point
struct MetalView: UIViewRepresentable {
    @ObservedObject var controller: GameController

    func makeCoordinator() -> Coordinator { Coordinator(controller: controller) }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.device = MTLCreateSystemDefaultDevice()
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .depth32Float
        view.preferredFramesPerSecond = 60
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        let renderer = Renderer(mtkView: view)
        renderer.controller = controller
        view.delegate = renderer
        context.coordinator.renderer = renderer
        controller.renderer = renderer

        let coord = context.coordinator
        let orbit = UIPanGestureRecognizer(target: coord, action: #selector(Coordinator.orbit(_:)))
        orbit.minimumNumberOfTouches = 1
        orbit.maximumNumberOfTouches = 1
        view.addGestureRecognizer(orbit)

        let pan = UIPanGestureRecognizer(target: coord, action: #selector(Coordinator.pan(_:)))
        pan.minimumNumberOfTouches = 2
        pan.maximumNumberOfTouches = 2
        view.addGestureRecognizer(pan)

        let pinch = UIPinchGestureRecognizer(target: coord, action: #selector(Coordinator.pinch(_:)))
        view.addGestureRecognizer(pinch)

        let tap = UITapGestureRecognizer(target: coord, action: #selector(Coordinator.tap(_:)))
        view.addGestureRecognizer(tap)

        let longPress = UILongPressGestureRecognizer(target: coord, action: #selector(Coordinator.longPress(_:)))
        longPress.minimumPressDuration = 0.45
        view.addGestureRecognizer(longPress)
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {}

    final class Coordinator: NSObject {
        let controller: GameController
        var renderer: Renderer?
        init(controller: GameController) { self.controller = controller }

        private func ndc(for point: CGPoint, in view: UIView) -> (SIMD2<Float>, Float) {
            let size = view.bounds.size
            let x = Float(point.x / max(size.width, 1)) * 2 - 1
            let y = 1 - Float(point.y / max(size.height, 1)) * 2
            return (SIMD2<Float>(x, y), Float(size.width / max(size.height, 1)))
        }

        @objc func orbit(_ g: UIPanGestureRecognizer) {
            guard let renderer else { return }
            let t = g.translation(in: g.view)
            g.setTranslation(.zero, in: g.view)
            MainActor.assumeIsolated {
                if controller.usesPlayerView {
                    controller.applyLook(dx: Float(t.x), dy: Float(t.y))
                } else {
                    let sens = 0.005 * controller.settings.lookSensitivity
                        * (controller.settings.precisionMode ? 0.35 : 1)
                    renderer.camera.yaw -= Float(t.x) * sens
                    renderer.camera.pitch = max(-1.2, min(1.45, renderer.camera.pitch + Float(t.y) * sens))
                }
            }
        }

        @objc func pan(_ g: UIPanGestureRecognizer) {
            guard let renderer else { return }
            let t = g.translation(in: g.view)
            g.setTranslation(.zero, in: g.view)
            MainActor.assumeIsolated {
                if controller.usesPlayerView { return }
                let cam = renderer.camera
                let fwd = cam.forward
                var right = simd_cross(fwd, SIMD3<Float>(0, 1, 0))
                if simd_length(right) < 0.001 { right = SIMD3<Float>(1, 0, 0) }
                right = simd_normalize(right)
                let upv = simd_cross(right, fwd)
                let scale = cam.distance * 0.0016
                renderer.camera.target -= right * Float(t.x) * scale
                renderer.camera.target += upv * Float(t.y) * scale
            }
        }

        @objc func pinch(_ g: UIPinchGestureRecognizer) {
            guard let renderer else { return }
            MainActor.assumeIsolated {
                if controller.usesPlayerView { return }
                renderer.camera.distance = max(4, min(160, renderer.camera.distance / Float(g.scale)))
                g.scale = 1
            }
        }

        @objc func tap(_ g: UITapGestureRecognizer) {
            guard let view = g.view else { return }
            let (ndc, aspect) = self.ndc(for: g.location(in: view), in: view)
            MainActor.assumeIsolated { _ = controller.useTool(ndc: ndc, aspect: aspect) }
        }

        @objc func longPress(_ g: UILongPressGestureRecognizer) {
            guard g.state == .began, let view = g.view else { return }
            let (ndc, aspect) = self.ndc(for: g.location(in: view), in: view)
            MainActor.assumeIsolated { _ = controller.useTool(ndc: ndc, aspect: aspect, inspectOnly: true) }
        }
    }
}
