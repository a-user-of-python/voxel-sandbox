import Metal
import MetalKit
import simd

/// Camera: orbit around a focus point (build-friendly) — yaw/pitch/distance.
struct Camera {
    var target = SIMD3<Float>(0, 3, 0)
    var yaw: Float = 0.7
    var pitch: Float = 0.5
    var distance: Float = 26
    var fov: Float = 60 * .pi / 180

    var position: SIMD3<Float> {
        let cp = cos(pitch), sp = sin(pitch)
        let off = SIMD3<Float>(sin(yaw) * cp, sp, cos(yaw) * cp) * distance
        return target + off
    }
    var forward: SIMD3<Float> { simd_normalize(target - position) }

    func viewProj(aspect: Float) -> simd_float4x4 {
        let view = simd_float4x4(lookAt: position, target: target, up: SIMD3<Float>(0, 1, 0))
        let proj = simd_float4x4(perspectiveFov: fov, aspect: aspect, near: 0.1, far: 700)
        return proj * view
    }

    /// World-space ray through a normalised device point (-1..1).
    func ray(ndc: SIMD2<Float>, aspect: Float) -> (origin: SIMD3<Float>, dir: SIMD3<Float>) {
        let vp = viewProj(aspect: aspect)
        let inv = simd_inverse(vp)
        let near4 = inv * SIMD4<Float>(ndc.x, ndc.y, 0, 1)
        let far4 = inv * SIMD4<Float>(ndc.x, ndc.y, 1, 1)
        let near = SIMD3<Float>(near4.x / near4.w, near4.y / near4.w, near4.z / near4.w)
        let far = SIMD3<Float>(far4.x / far4.w, far4.y / far4.w, far4.z / far4.w)
        return (position, simd_normalize(far - near))
    }
}

extension simd_float4x4 {
    init(lookAt eye: SIMD3<Float>, target: SIMD3<Float>, up: SIMD3<Float>) {
        let z = simd_normalize(eye - target)
        let x = simd_normalize(simd_cross(up, z))
        let y = simd_cross(z, x)
        self.init(columns: (
            SIMD4<Float>(x.x, y.x, z.x, 0),
            SIMD4<Float>(x.y, y.y, z.y, 0),
            SIMD4<Float>(x.z, y.z, z.z, 0),
            SIMD4<Float>(-simd_dot(x, eye), -simd_dot(y, eye), -simd_dot(z, eye), 1)
        ))
    }
    init(perspectiveFov fov: Float, aspect: Float, near: Float, far: Float) {
        let y = 1 / tan(fov * 0.5)
        let x = y / aspect
        let z = far / (near - far)
        self.init(columns: (
            SIMD4<Float>(x, 0, 0, 0),
            SIMD4<Float>(0, y, 0, 0),
            SIMD4<Float>(0, 0, z, -1),
            SIMD4<Float>(0, 0, z * near, 0)
        ))
    }
    init(translation t: SIMD3<Float>) {
        self.init(columns: (SIMD4<Float>(1, 0, 0, 0), SIMD4<Float>(0, 1, 0, 0),
                            SIMD4<Float>(0, 0, 1, 0), SIMD4<Float>(t.x, t.y, t.z, 1)))
    }
}

struct Vertex {
    var px: Float, py: Float, pz: Float
    var nx: Float, ny: Float, nz: Float
    var r: Float, g: Float, b: Float, a: Float
}

struct Uniforms {
    var viewProj = matrix_identity_float4x4
    var model = matrix_identity_float4x4
    var sunDir = SIMD3<Float>(0.45, 0.8, 0.35)
    var cameraPos = SIMD3<Float>()
    var fogDensity: Float = 0.0038
    var time: Float = 0
}

/// Builds face-culled meshes for chunks and bodies. Face shading is baked
/// per direction; hot voxels are tinted toward orange so heat is visible.
enum Mesher {
    static let faceShade: [Float] = [0.78, 0.78, 1.0, 0.5, 0.68, 0.68] // +x -x +y -y +z -z
    // Corner offsets per face (two triangles, CCW outward).
    static let faceCorners: [[(Float, Float, Float)]] = [
        [(1,0,0),(1,1,0),(1,1,1),(1,0,0),(1,1,1),(1,0,1)],   // +x
        [(0,0,1),(0,1,1),(0,1,0),(0,0,1),(0,1,0),(0,0,0)],   // -x
        [(0,1,1),(1,1,1),(1,1,0),(0,1,1),(1,1,0),(0,1,0)],   // +y
        [(0,0,0),(1,0,0),(1,0,1),(0,0,0),(1,0,1),(0,0,1)],   // -y
        [(0,0,1),(1,0,1),(1,1,1),(0,0,1),(1,1,1),(0,1,1)],   // +z
        [(1,0,0),(0,0,0),(0,1,0),(1,0,0),(0,1,0),(1,1,0)],   // -z
    ]
    static let faceNormals: [(Float, Float, Float)] = [
        (1,0,0), (-1,0,0), (0,1,0), (0,-1,0), (0,0,1), (0,0,-1),
    ]

    static func colour(of mat: UInt16, world: World?, cell: IV3) -> (Float, Float, Float, Float) {
        let def = MaterialDB.def(mat)
        var r = def.colorR, g = def.colorG, b = def.colorB
        var a: Float = 1
        if def.transparent { a = 0.55 }
        if def.phase == .liquid { a = min(a, 0.75) }
        if def.phase == .gas { a = min(a, 0.35) }
        if let world, let st = world.states[cell] {
            let heat = max(0, min(1, (st.temperature - 500) / 900))
            r = r + (1.0 - r) * heat; g = g * (1 - heat * 0.55); b = b * (1 - heat * 0.85)
            if st.health < 0.999 {
                let crack = 0.45 + 0.55 * st.health
                r *= crack; g *= crack; b *= crack
            }
        }
        return (r, g, b, a)
    }

    static func isTransparent(_ mat: UInt16) -> Bool {
        let def = MaterialDB.def(mat)
        return def.transparent || def.phase == .liquid || def.phase == .gas
    }

    /// Mesh a set of voxels. `neighbour` resolves material ids in the same
    /// space (world cells or body-local cells).
    static func build(voxels: [IV3: UInt16], neighbour: (IV3) -> UInt16,
                      world: World?, transparentPass: Bool) -> [Vertex] {
        var out: [Vertex] = []
        let s = World.voxelSize
        for (cell, mat) in voxels {
            if isTransparent(mat) != transparentPass { continue }
            let (r, g, b, a) = colour(of: mat, world: world, cell: cell)
            for d in 0..<6 {
                let n = cell + IV3.dirs6[d]
                let nm = neighbour(n)
                if nm != 0 {
                    if transparentPass {
                        // Transparent faces draw against air or a *different*
                        // transparent material (handled above: nm != 0 here).
                        if !isTransparent(nm) || nm == mat { continue }
                    } else {
                        // Opaque faces draw against air or anything transparent.
                        if !isTransparent(nm) { continue }
                    }
                }
                let shade = faceShade[d]
                let nrm = faceNormals[d]
                for c in faceCorners[d] {
                    out.append(Vertex(px: (Float(cell.x) + c.0) * s,
                                      py: (Float(cell.y) + c.1) * s,
                                      pz: (Float(cell.z) + c.2) * s,
                                      nx: nrm.0, ny: nrm.1, nz: nrm.2,
                                      r: r * shade, g: g * shade, b: b * shade, a: a))
                }
            }
        }
        return out
    }
}

final class Renderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let opaquePipeline: MTLRenderPipelineState
    private let transparentPipeline: MTLRenderPipelineState
    private let particlePipeline: MTLRenderPipelineState
    private let linePipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState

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
        // Work through a local device handle: touching self.device inside
        // the nested pipeline builder would count as using self before
        // super.init(), which Swift forbids.
        let dev = mtkView.device ?? MTLCreateSystemDefaultDevice()!
        device = dev
        queue = dev.makeCommandQueue()!
        let lib = dev.makeDefaultLibrary()!

        func makePipeline(vertex: String, blending: Bool) -> MTLRenderPipelineState {
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = lib.makeFunction(name: vertex)
            desc.fragmentFunction = lib.makeFunction(name: "voxel_fragment")
            desc.colorAttachments[0].pixelFormat = mtkView.colorPixelFormat
            desc.depthAttachmentPixelFormat = mtkView.depthStencilPixelFormat
            if blending {
                desc.colorAttachments[0].isBlendingEnabled = true
                desc.colorAttachments[0].rgbBlendOperation = .add
                desc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
                desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            }
            let vd = MTLVertexDescriptor()
            vd.attributes[0].format = .float3; vd.attributes[0].offset = 0; vd.attributes[0].bufferIndex = 0
            vd.attributes[1].format = .float3; vd.attributes[1].offset = 12; vd.attributes[1].bufferIndex = 0
            vd.attributes[2].format = .float4; vd.attributes[2].offset = 24; vd.attributes[2].bufferIndex = 0
            vd.layouts[0].stride = MemoryLayout<Vertex>.stride
            desc.vertexDescriptor = vd
            return try! device.makeRenderPipelineState(descriptor: desc)
        }
        opaquePipeline = makePipeline(vertex: "voxel_vertex", blending: false)
        transparentPipeline = makePipeline(vertex: "voxel_vertex", blending: true)

        // Particle pipeline (instanced cubes).
        let pdesc = MTLRenderPipelineDescriptor()
        pdesc.vertexFunction = lib.makeFunction(name: "particle_vertex")
        pdesc.fragmentFunction = lib.makeFunction(name: "voxel_fragment")
        pdesc.colorAttachments[0].pixelFormat = mtkView.colorPixelFormat
        pdesc.depthAttachmentPixelFormat = mtkView.depthStencilPixelFormat
        pdesc.colorAttachments[0].isBlendingEnabled = true
        pdesc.colorAttachments[0].rgbBlendOperation = .add
        pdesc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        pdesc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        let pvd = MTLVertexDescriptor()
        pvd.attributes[0].format = .float3; pvd.attributes[0].offset = 0; pvd.attributes[0].bufferIndex = 0
        pvd.attributes[1].format = .float3; pvd.attributes[1].offset = 12; pvd.attributes[1].bufferIndex = 0
        pvd.layouts[0].stride = 24; pvd.layouts[0].stepFunction = .perVertex
        pvd.attributes[2].format = .float3; pvd.attributes[2].offset = 0; pvd.attributes[2].bufferIndex = 2
        pvd.attributes[3].format = .float4; pvd.attributes[3].offset = 12; pvd.attributes[3].bufferIndex = 2
        pvd.attributes[4].format = .float; pvd.attributes[4].offset = 28; pvd.attributes[4].bufferIndex = 2
        pvd.layouts[2].stride = 32; pvd.layouts[2].stepFunction = .perInstance
        pdesc.vertexDescriptor = pvd
        particlePipeline = try! device.makeRenderPipelineState(descriptor: pdesc)

        // Line pipeline.
        let ldesc = MTLRenderPipelineDescriptor()
        ldesc.vertexFunction = lib.makeFunction(name: "line_vertex")
        ldesc.fragmentFunction = lib.makeFunction(name: "line_fragment")
        ldesc.colorAttachments[0].pixelFormat = mtkView.colorPixelFormat
        ldesc.depthAttachmentPixelFormat = mtkView.depthStencilPixelFormat
        let lvd = MTLVertexDescriptor()
        lvd.attributes[0].format = .float3; lvd.attributes[0].offset = 0; lvd.attributes[0].bufferIndex = 0
        lvd.attributes[1].format = .float4; lvd.attributes[1].offset = 12; lvd.attributes[1].bufferIndex = 0
        lvd.layouts[0].stride = 28
        ldesc.vertexDescriptor = lvd
        linePipeline = try! device.makeRenderPipelineState(descriptor: ldesc)

        let ddesc = MTLDepthStencilDescriptor()
        ddesc.depthCompareFunction = .less
        ddesc.isDepthWriteEnabled = true
        depthState = device.makeDepthStencilState(descriptor: ddesc)!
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
            let opaque = Mesher.build(voxels: voxels, neighbour: { world.get($0) }, world: world, transparentPass: false)
            let trans = Mesher.build(voxels: voxels, neighbour: { world.get($0) }, world: world, transparentPass: true)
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
            let opaque = Mesher.build(voxels: voxels, neighbour: { voxels[$0] ?? 0 }, world: nil, transparentPass: false)
            let trans = Mesher.build(voxels: voxels, neighbour: { voxels[$0] ?? 0 }, world: nil, transparentPass: true)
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
        uniforms.viewProj = camera.viewProj(aspect: aspect)
        uniforms.cameraPos = camera.position
        uniforms.time = Float(sim.time)

        passDesc.colorAttachments[0].clearColor = MTLClearColor(red: 0.62, green: 0.74, blue: 0.86, alpha: 1)
        guard let cmd = queue.makeCommandBuffer(),
              let enc = cmd.makeRenderCommandEncoder(descriptor: passDesc) else { return }
        enc.setDepthStencilState(depthState)
        enc.setCullMode(.back)

        // Opaque chunks + bodies.
        enc.setRenderPipelineState(opaquePipeline)
        var u = uniforms
        enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        for (_, mesh) in chunkMeshes {
            if let buf = mesh.opaque, mesh.opaqueCount > 0 {
                enc.setVertexBuffer(buf, offset: 0, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: mesh.opaqueCount)
            }
        }
        for b in sim.bodies {
            guard let mesh = bodyMeshes[b.id], let buf = mesh.opaque, mesh.opaqueCount > 0 else { continue }
            var bu = uniforms
            bu.model = bodyModelMatrix(b)
            enc.setVertexBytes(&bu, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.setFragmentBytes(&bu, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: mesh.opaqueCount)
        }
        // Transparent chunks + bodies.
        enc.setRenderPipelineState(transparentPipeline)
        enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        for (_, mesh) in chunkMeshes {
            if let buf = mesh.transparent, mesh.transparentCount > 0 {
                enc.setVertexBuffer(buf, offset: 0, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: mesh.transparentCount)
            }
        }
        for b in sim.bodies {
            guard let mesh = bodyMeshes[b.id], let buf = mesh.transparent, mesh.transparentCount > 0 else { continue }
            var bu = uniforms
            bu.model = bodyModelMatrix(b)
            enc.setVertexBytes(&bu, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.setFragmentBytes(&bu, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: mesh.transparentCount)
        }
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

    private var cubeBuffer: MTLBuffer?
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
        if instances.isEmpty { return }
        if cubeBuffer == nil {
            var cube: [Float] = []
            // 12 triangles for a unit cube with normals (positions+normals interleaved).
            let faces: [(SIMD3<Float>, [SIMD3<Float>])] = [
                (SIMD3(1, 0, 0), [SIMD3(0.5, -0.5, -0.5), SIMD3(0.5, 0.5, -0.5), SIMD3(0.5, 0.5, 0.5), SIMD3(0.5, -0.5, 0.5)]),
                (SIMD3(-1, 0, 0), [SIMD3(-0.5, -0.5, 0.5), SIMD3(-0.5, 0.5, 0.5), SIMD3(-0.5, 0.5, -0.5), SIMD3(-0.5, -0.5, -0.5)]),
                (SIMD3(0, 1, 0), [SIMD3(-0.5, 0.5, 0.5), SIMD3(0.5, 0.5, 0.5), SIMD3(0.5, 0.5, -0.5), SIMD3(-0.5, 0.5, -0.5)]),
                (SIMD3(0, -1, 0), [SIMD3(-0.5, -0.5, -0.5), SIMD3(0.5, -0.5, -0.5), SIMD3(0.5, -0.5, 0.5), SIMD3(-0.5, -0.5, 0.5)]),
                (SIMD3(0, 0, 1), [SIMD3(-0.5, -0.5, 0.5), SIMD3(0.5, -0.5, 0.5), SIMD3(0.5, 0.5, 0.5), SIMD3(-0.5, 0.5, 0.5)]),
                (SIMD3(0, 0, -1), [SIMD3(0.5, -0.5, -0.5), SIMD3(-0.5, -0.5, -0.5), SIMD3(-0.5, 0.5, -0.5), SIMD3(0.5, 0.5, -0.5)]),
            ]
            for (n, corners) in faces {
                let idx = [0, 1, 2, 0, 2, 3]
                for i in idx {
                    let c = corners[i]
                    cube += [c.x, c.y, c.z, n.x, n.y, n.z]
                }
            }
            cubeBuffer = device.makeBuffer(bytes: cube, length: cube.count * 4, options: .storageModeShared)
        }
        guard let instBuf = device.makeBuffer(bytes: instances, length: instances.count * 4,
                                              options: .storageModeShared) else { return }
        enc.setRenderPipelineState(particlePipeline)
        var u = uniforms
        u.model = matrix_identity_float4x4
        enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.setVertexBuffer(cubeBuffer, offset: 0, index: 0)
        enc.setVertexBuffer(instBuf, offset: 0, index: 2)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 36,
                           instanceCount: instances.count / 8)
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
        guard let buf = device.makeBuffer(bytes: verts, length: verts.count * 4, options: .storageModeShared) else { return }
        enc.setRenderPipelineState(linePipeline)
        var u = uniforms
        u.model = matrix_identity_float4x4
        enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.setVertexBuffer(buf, offset: 0, index: 0)
        enc.drawPrimitives(type: .line, vertexStart: 0, vertexCount: verts.count / 7)
    }
}

extension simd_float4x4 {
    init(_ q: Quat) {
        let x = q.x, y = q.y, z = q.z, w = q.w
        self.init(columns: (
            SIMD4<Float>(1 - 2 * (y * y + z * z), 2 * (x * y + z * w), 2 * (x * z - y * w), 0),
            SIMD4<Float>(2 * (x * y - z * w), 1 - 2 * (x * x + z * z), 2 * (y * z + x * w), 0),
            SIMD4<Float>(2 * (x * z + y * w), 2 * (y * z - x * w), 1 - 2 * (x * x + y * y), 0),
            SIMD4<Float>(0, 0, 0, 1)
        ))
    }
}
