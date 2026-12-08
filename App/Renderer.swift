import Metal
import MetalKit
import simd

/// The app's MTKView renderer. All pipeline state, scene state (cull /
/// front-facing / depth), camera math and shaders live in the shared
/// render core (Sources/VoxelRender/RenderCore.swift) — the same code
/// the CI render tests drive offscreen — after v1.0/v1.1 both shipped
/// an inside-out world that host-side math tests could not catch.
/// This class only owns mesh-buffer management and frame stats.
final class Renderer: NSObject, MTKViewDelegate {
    let core: VoxelRenderer
    var device: MTLDevice { core.device }

    var controller: GameController?
    var camera = Camera()
    private var lastWorldGeneration = -1

    private var chunkMeshes: [IV3: (opaque: MTLBuffer?, transparent: MTLBuffer?, opaqueCount: Int, transparentCount: Int)] = [:]
    private var bodyMeshes: [Int: (opaque: MTLBuffer?, transparent: MTLBuffer?, opaqueCount: Int, transparentCount: Int)] = [:]

    // Frame stats for the diagnostics overlay.
    var fps: Double = 0
    var frameMs: Double = 0
    private var lastFrameTime = CACurrentMediaTime()
    private var fpsAccum = 0.0
    private var fpsFrames = 0

    init(mtkView: MTKView) {
        let dev = mtkView.device ?? MTLCreateSystemDefaultDevice()!
        core = try! VoxelRenderer(device: dev,
                                  colorPixelFormat: mtkView.colorPixelFormat,
                                  depthPixelFormat: mtkView.depthStencilPixelFormat)
        super.init()
    }

    private func makeBuffer(_ verts: [Vertex]) -> (MTLBuffer?, Int) {
        if verts.isEmpty { return (nil, 0) }
        return (device.makeBuffer(bytes: verts, length: verts.count * MemoryLayout<Vertex>.stride,
                                  options: .storageModeShared), verts.count)
    }

    private func rebuildDirtyChunks(sim: Simulation) {
        let dirty = sim.world.dirtyChunks
        if dirty.isEmpty { return }
        sim.world.dirtyChunks.removeAll()
        for coord in dirty {
            guard let chunk = sim.world.chunks[coord] else {
                chunkMeshes.removeValue(forKey: coord)
                continue
            }
            var voxels: [IV3: UInt16] = [:]
            voxels.reserveCapacity(1024)
            for i in 0..<Chunk.volume where chunk.data[i] != 0 {
                let local = IV3(i % 16, (i / 256) % 16, (i / 16) % 16)
                voxels[IV3(coord.x * 16 + local.x, coord.y * 16 + local.y, coord.z * 16 + local.z)] = chunk.data[i]
            }
            let world = sim.world
            let opaque = Mesher.build(voxels: voxels, neighbour: { world.get($0) }, states: world.states, transparentPass: false)
            let trans = Mesher.build(voxels: voxels, neighbour: { world.get($0) }, states: world.states, transparentPass: true)
            let (ob, oc) = makeBuffer(opaque)
            let (tb, tc) = makeBuffer(trans)
            chunkMeshes[coord] = (ob, tb, oc, tc)
        }
    }

    private func rebuildBodyMeshes(sim: Simulation) {
        let alive = Set(sim.bodies.map { $0.id })
        for key in bodyMeshes.keys where !alive.contains(key) { bodyMeshes.removeValue(forKey: key) }
        for b in sim.bodies where b.meshDirty {
            b.meshDirty = false
            let voxels = b.voxels
            let opaque = Mesher.build(voxels: voxels, neighbour: { voxels[$0] ?? 0 }, states: b.states, transparentPass: false)
            let trans = Mesher.build(voxels: voxels, neighbour: { voxels[$0] ?? 0 }, states: b.states, transparentPass: true)
            let (ob, oc) = makeBuffer(opaque)
            let (tb, tc) = makeBuffer(trans)
            bodyMeshes[b.id] = (ob, tb, oc, tc)
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        // MTKView invokes its delegate on the main thread; the game
        // controller is main-actor isolated, so assert that here and run
        // the real draw in an isolated method.
        MainActor.assumeIsolated { drawMain(in: view) }
    }

    @MainActor
    private func drawMain(in view: MTKView) {
        guard let controller, let drawable = view.currentDrawable,
              let passDesc = view.currentRenderPassDescriptor else { return }
        let frameStart = CACurrentMediaTime()
        controller.tickFrame()
        let sim = controller.sim
        if lastWorldGeneration != controller.worldGeneration {
            lastWorldGeneration = controller.worldGeneration
            chunkMeshes.removeAll()
            bodyMeshes.removeAll()
            sim.world.markAllDirty()
        }

        rebuildDirtyChunks(sim: sim)
        rebuildBodyMeshes(sim: sim)

        let aspect = Float(view.drawableSize.width / max(1, view.drawableSize.height))
        var uniforms = Uniforms()
        if controller.usesPlayerView {
            let (vp, eye) = PlayerCamera.viewProj(player: controller.player, aspect: aspect)
            uniforms.viewProj = vp
            uniforms.cameraPos = eye
        } else {
            uniforms.viewProj = camera.viewProj(aspect: aspect)
            uniforms.cameraPos = camera.position
        }
        uniforms.time = Float(sim.time)
        uniforms.voxelSize = World.voxelSize

        passDesc.colorAttachments[0].clearColor = MTLClearColor(red: 0.62, green: 0.74, blue: 0.86, alpha: 1)
        guard let cmd = core.commandQueue.makeCommandBuffer(),
              let enc = cmd.makeRenderCommandEncoder(descriptor: passDesc) else { return }
        core.setSceneState(enc)

        // Opaque chunks, then bodies (each with its model matrix).
        for (_, mesh) in chunkMeshes {
            if let buf = mesh.opaque {
                core.drawVoxels(enc, buffer: buf, vertexCount: mesh.opaqueCount,
                                uniforms: uniforms, transparent: false)
            }
        }
        for b in sim.bodies {
            guard let mesh = bodyMeshes[b.id], let buf = mesh.opaque else { continue }
            var bu = uniforms
            bu.model = bodyModelMatrix(b)
            core.drawVoxels(enc, buffer: buf, vertexCount: mesh.opaqueCount,
                            uniforms: bu, transparent: false)
        }
        // Transparent chunks + bodies.
        for (_, mesh) in chunkMeshes {
            if let buf = mesh.transparent {
                core.drawVoxels(enc, buffer: buf, vertexCount: mesh.transparentCount,
                                uniforms: uniforms, transparent: true)
            }
        }
        for b in sim.bodies {
            guard let mesh = bodyMeshes[b.id], let buf = mesh.transparent else { continue }
            var bu = uniforms
            bu.model = bodyModelMatrix(b)
            core.drawVoxels(enc, buffer: buf, vertexCount: mesh.transparentCount,
                            uniforms: bu, transparent: true)
        }
        drawGhost(enc: enc, controller: controller, uniforms: uniforms)
        drawParticles(enc: enc, sim: sim, uniforms: uniforms)
        drawHighlight(enc: enc, controller: controller, uniforms: uniforms)
        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()

        // Stats.
        let now = CACurrentMediaTime()
        frameMs = (now - frameStart) * 1000
        fpsAccum += now - lastFrameTime
        fpsFrames += 1
        if fpsAccum >= 0.5 {
            fps = Double(fpsFrames) / fpsAccum
            fpsAccum = 0; fpsFrames = 0
            controller.statsUpdated(fps: fps, frameMs: frameMs, renderer: self)
        }
        lastFrameTime = now
    }

    // MARK: - First-person (player) camera (delegates to the shared core)

    func playerViewProj(player: Player, aspect: Float)
        -> (viewProj: simd_float4x4, eye: SIMD3<Float>) {
        PlayerCamera.viewProj(player: player, aspect: aspect)
    }

    func playerRay(player: Player, ndc: SIMD2<Float>, aspect: Float)
        -> (origin: SIMD3<Float>, dir: SIMD3<Float>) {
        PlayerCamera.ray(player: player, ndc: ndc, aspect: aspect)
    }

    // MARK: - Paste ghost preview

    private var ghostCache: (key: String, buffer: MTLBuffer?, count: Int)?

    @MainActor
    private func drawGhost(enc: MTLRenderCommandEncoder, controller: GameController, uniforms: Uniforms) {
        guard let voxels = controller.ghostVoxels() else {
            ghostCache = nil
            return
        }
        let key = controller.ghostKey
        if ghostCache?.key != key {
            var verts = Mesher.build(voxels: voxels, neighbour: { voxels[$0] ?? 0 },
                                     states: [:], transparentPass: false)
            verts += Mesher.build(voxels: voxels, neighbour: { voxels[$0] ?? 0 },
                                  states: [:], transparentPass: true)
            for i in verts.indices { verts[i].a = min(verts[i].a, 0.45) }
            let (buf, count) = makeBuffer(verts)
            ghostCache = (key, buf, count)
        }
        guard let cache = ghostCache, let buf = cache.buffer, cache.count > 0 else { return }
        core.drawVoxels(enc, buffer: buf, vertexCount: cache.count,
                        uniforms: uniforms, transparent: true)
    }

    private func bodyModelMatrix(_ b: Body) -> simd_float4x4 {
        // Local voxel coords are centred on the body's centre-of-mass frame:
        // world = position + R * (localPoint - comLocal), where localPoint is
        // in metres. Mesher emits local voxel corners in metres already, so
        // model = T(position) * R * T(-comLocalMetres).
        let q = b.orientation
        let rot = simd_float4x4(q)
        let com = b.centreOfMassLocal
        let tNeg = simd_float4x4(translation: SIMD3<Float>(-com.x, -com.y, -com.z))
        let tPos = simd_float4x4(translation: SIMD3<Float>(b.position.x, b.position.y, b.position.z))
        return tPos * rot * tNeg
    }

    @MainActor
    private func drawParticles(enc: MTLRenderCommandEncoder, sim: Simulation, uniforms: Uniforms) {
        var instances: [Float] = []
        if controller?.settings.particlesEnabled ?? true {
            for p in sim.particles.particles {
                instances += [p.position.x, p.position.y, p.position.z, p.r, p.g, p.b, p.a, p.size]
            }
        }
        for pr in sim.projectiles {
            let col: (Float, Float, Float) = pr.kind == .bolt ? (0.5, 0.85, 1.0) : (1.0, 0.6, 0.25)
            instances += [pr.position.x, pr.position.y, pr.position.z, col.0, col.1, col.2, 1.0, 0.22]
        }
        core.drawParticles(enc, instances: instances, uniforms: uniforms)
    }

    @MainActor
    private func drawHighlight(enc: MTLRenderCommandEncoder, controller: GameController, uniforms: Uniforms) {
        guard let cell = controller.highlightCell else { return }
        let s = World.voxelSize
        let o = SIMD3<Float>(Float(cell.x) * s, Float(cell.y) * s, Float(cell.z) * s)
        var corners: [SIMD3<Float>] = []
        for i in 0..<8 {
            let cx = Float((i >> 0) & 1) * s
            let cy = Float((i >> 1) & 1) * s
            let cz = Float((i >> 2) & 1) * s
            corners.append(o + SIMD3<Float>(cx, cy, cz))
        }
        let edges = [(0, 1), (1, 3), (3, 2), (2, 0), (4, 5), (5, 7), (7, 6), (6, 4), (0, 4), (1, 5), (2, 6), (3, 7)]
        var verts: [Float] = []
        for (a, b) in edges {
            for c in [corners[a], corners[b]] {
                verts += [c.x, c.y, c.z, 1, 1, 1, 1]
            }
        }
        core.drawLines(enc, vertices: verts, uniforms: uniforms)
    }
}
