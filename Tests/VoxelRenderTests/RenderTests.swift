// RenderTests.swift — OFFSCREEN METAL RENDER TESTS (v1.2).
//
// Why this file exists: v1.0 shipped an inside-out world; v1.1 "fixed"
// it with a frontFacing call reasoned from convention, verified only by
// host-side math tests, and the user's iPad STILL showed an inside-out
// world. Math tests prove what the data is; they cannot prove what the
// GPU does with it. These tests render real scenes through the app's
// real render core (VoxelRender: same pipelines, same scene state,
// same camera math, same shaders) into an offscreen texture on the CI
// runner's GPU and assert on the actual pixels:
//
//   * a lone cube shows its OUTWARD faces (the ones facing the camera),
//     never the far inner faces — checked two ways: against the known
//     face colours, and against an unculled reference render of the
//     same scene (a convention-free comparison);
//   * a mesher-built ground + voxel scene reads correctly: sky is the
//     clear colour, the ground is lit dirt, a stone voxel's sun-lit top
//     face is brighter than its side face;
//   * the first-person player camera sees the same world right-side
//     out.
//
// Every test also prints an ASCII classification map of its render so
// the CI log carries a picture of what the GPU actually produced —
// the evidence v1.1 never had.

import XCTest
import Metal
import simd
import VoxelCore
import VoxelRender

private let skyColor = (r: 0.62, g: 0.74, b: 0.86)

private struct RGB { var r: Float, g: Float, b: Float }

private func litColor(base: RGB, normal: SIMD3<Float>) -> RGB {
    let sun = simd_normalize(SIMD3<Float>(0.45, 0.8, 0.35))
    let d = max(simd_dot(normal, sun), 0)
    let l = 0.42 + 0.58 * d
    return RGB(r: base.r * l, g: base.g * l, b: base.b * l)
}

final class RenderTests: XCTestCase {
    private let W = 320
    private let H = 240

    private func makeDevice() -> MTLDevice {
        guard let device = MTLCreateSystemDefaultDevice() else {
            XCTFail("No Metal device on this runner — the v1.2 render gate cannot run headlessly here.")
            fatalError("no Metal device")
        }
        return device
    }

    /// Render one offscreen frame through the production render core.
    /// Returns BGRA bytes, row 0 = TOP of the image.
    private func render(device: MTLDevice, frontFacing: MTLWinding?,
                        cullMode: MTLCullMode = .back,
                        draw: (VoxelRenderer, MTLRenderCommandEncoder) -> Void) -> [UInt8] {
        let renderer: VoxelRenderer
        do {
            if let ff = frontFacing {
                renderer = try VoxelRenderer(device: device, colorPixelFormat: .bgra8Unorm,
                                             depthPixelFormat: .depth32Float, frontFacing: ff)
            } else {
                renderer = try VoxelRenderer(device: device, colorPixelFormat: .bgra8Unorm,
                                             depthPixelFormat: .depth32Float)
            }
        } catch {
            XCTFail("VoxelRenderer init failed: \(error)")
            return []
        }
        renderer.cullMode = cullMode
        let cdesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                             width: W, height: H, mipmapped: false)
        cdesc.usage = [.renderTarget, .shaderRead]
        cdesc.storageMode = .shared
        let colorTex = device.makeTexture(descriptor: cdesc)!
        let ddesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float,
                                                             width: W, height: H, mipmapped: false)
        ddesc.usage = [.renderTarget]
        ddesc.storageMode = .private
        let depthTex = device.makeTexture(descriptor: ddesc)!
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = colorTex
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.62, green: 0.74, blue: 0.86, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = depthTex
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1.0
        pass.depthAttachment.storeAction = .dontCare
        let cmd = renderer.commandQueue.makeCommandBuffer()!
        let enc = cmd.makeRenderCommandEncoder(descriptor: pass)!
        renderer.setSceneState(enc)
        draw(renderer, enc)
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        XCTAssertNil(cmd.error, "GPU command buffer failed: \(String(describing: cmd.error))")
        var bytes = [UInt8](repeating: 0, count: W * H * 4)
        colorTex.getBytes(&bytes, bytesPerRow: W * 4,
                          from: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0)
        return bytes
    }

    private func pixel(_ bytes: [UInt8], col: Int, row: Int) -> RGB {
        let c = min(max(col, 0), W - 1), r = min(max(row, 0), H - 1)
        let i = (r * W + c) * 4
        return RGB(r: Float(bytes[i + 2]) / 255, g: Float(bytes[i + 1]) / 255, b: Float(bytes[i]) / 255)
    }

    /// Project a world point through a view-projection matrix to a pixel.
    private func pixelAt(_ bytes: [UInt8], viewProj: simd_float4x4, point: SIMD3<Float>) -> RGB {
        let clip = viewProj * SIMD4<Float>(point.x, point.y, point.z, 1)
        let ndc = SIMD3<Float>(clip.x / clip.w, clip.y / clip.w, clip.z / clip.w)
        let col = Int((ndc.x + 1) / 2 * Float(W))
        let row = Int((1 - ndc.y) / 2 * Float(H))
        return pixel(bytes, col: col, row: row)
    }

    private func pixelAtNDC(_ bytes: [UInt8], x: Float, y: Float) -> RGB {
        pixel(bytes, col: Int((x + 1) / 2 * Float(W)), row: Int((1 - y) / 2 * Float(H)))
    }

    private func assertRGB(_ actual: RGB, _ expected: RGB, tol: Float, _ label: String,
                           file: StaticString = #filePath, line: UInt = #line) {
        let d = max(abs(actual.r - expected.r), abs(actual.g - expected.g), abs(actual.b - expected.b))
        XCTAssertLessThanOrEqual(d, tol,
            "\(label): got (\(actual.r), \(actual.g), \(actual.b)), expected (\(expected.r), \(expected.g), \(expected.b)) ±\(tol)",
            file: file, line: line)
    }

    // MARK: - Scene A: the diagnostic cube

    /// Face base colours for the diagnostic cube: outward faces are
    /// red/green/blue; the far faces are magenta/dark-green/cyan, so an
    /// inside-out render is unmistakable in both assertions and maps.
    private static let faceBase: [(normal: SIMD3<Float>, base: RGB, name: String)] = [
        (SIMD3(1, 0, 0), RGB(r: 1, g: 0.15, b: 0.15), "+x red"),
        (SIMD3(-1, 0, 0), RGB(r: 1, g: 0.15, b: 1), "-x magenta"),
        (SIMD3(0, 1, 0), RGB(r: 0.15, g: 1, b: 0.15), "+y green"),
        (SIMD3(0, -1, 0), RGB(r: 0.1, g: 0.35, b: 0.1), "-y darkgreen"),
        (SIMD3(0, 0, 1), RGB(r: 0.15, g: 0.15, b: 1), "+z blue"),
        (SIMD3(0, 0, -1), RGB(r: 0.15, g: 1, b: 1), "-z cyan"),
    ]

    private func cubeVertices() -> [Vertex] {
        var verts: [Vertex] = []
        for d in 0..<6 {
            let f = Self.faceBase[d]
            for c in Mesher.faceCorners[d] {
                verts.append(Vertex(px: c.0, py: c.1, pz: c.2,
                                    nx: f.normal.x, ny: f.normal.y, nz: f.normal.z,
                                    r: f.base.r, g: f.base.g, b: f.base.b, a: 1,
                                    sparkle: 0.5, sheen: 0, crack: 0))
            }
        }
        return verts
    }

    private func cubeCamera() -> Camera {
        var cam = Camera()
        cam.target = SIMD3<Float>(0.5, 0.5, 0.5)
        cam.yaw = 0.7
        cam.pitch = 0.55
        cam.distance = 3.2
        return cam
    }

    private func classify(_ rgb: RGB) -> Int? {
        // Nearest of {sky, 6 lit face colours} in rgb space.
        var best: (idx: Int, dist: Float) = (-1, .greatestFiniteMagnitude)
        let sky = RGB(r: Float(skyColor.r), g: Float(skyColor.g), b: Float(skyColor.b))
        let candidates: [(Int, RGB)] = [(-2, sky)] + Self.faceBase.enumerated().map {
            ($0.offset, litColor(base: $0.element.base, normal: $0.element.normal))
        }
        for (idx, c) in candidates {
            let d = abs(rgb.r - c.r) + abs(rgb.g - c.g) + abs(rgb.b - c.b)
            if d < best.dist { best = (idx, d) }
        }
        return best.idx == -2 ? nil : best.idx
    }

    private func asciiMap(_ bytes: [UInt8]) -> String {
        let chars: [Int: Character] = [-2: ".", 0: "R", 1: "M", 2: "G", 3: "g", 4: "B", 5: "C"]
        var out = ""
        let cols = 64, rows = 36
        for r in 0..<rows {
            var line = ""
            for c in 0..<cols {
                let px = pixel(bytes, col: c * W / cols + W / cols / 2,
                               row: r * H / rows + H / rows / 2)
                let idx = classify(px)
                line.append(chars[idx ?? -2] ?? "?")
            }
            out += line + "\n"
        }
        return out
    }

    /// DIAGNOSTIC (always prints): the same cube rendered three ways —
    /// production state, the opposite winding, and culling off (the
    /// depth test alone decides visibility there, so it is the
    /// convention-free reference for which faces SHOULD show).
    func testDiagnosticWindingMaps() {
        let device = makeDevice()
        let verts = cubeVertices()
        let buf = device.makeBuffer(bytes: verts, length: verts.count * MemoryLayout<Vertex>.stride,
                                    options: .storageModeShared)!
        let cam = cubeCamera()
        var u = Uniforms()
        u.viewProj = cam.viewProj(aspect: Float(W) / Float(H))
        u.cameraPos = cam.position
        u.fogDensity = 0
        u.voxelSize = 1

        func shot(_ ff: MTLWinding?, _ cull: MTLCullMode) -> [UInt8] {
            render(device: device, frontFacing: ff, cullMode: cull) { renderer, enc in
                renderer.drawVoxels(enc, buffer: buf, vertexCount: verts.count,
                                    uniforms: u, transparent: false)
            }
        }
        let production = shot(nil, .back)
        let opposite = shot(VoxelRenderer.productionFrontFacing == .clockwise
                            ? .counterClockwise : .clockwise, .back)
        let unculled = shot(nil, .none)
        print("=== CUBE, production state (frontFacing=\(VoxelRenderer.productionFrontFacing == .clockwise ? "clockwise" : "counterClockwise"), cull back) ===")
        print(asciiMap(production))
        print("=== CUBE, opposite winding ===")
        print(asciiMap(opposite))
        print("=== CUBE, cull off (reference: depth test only) ===")
        print(asciiMap(unculled))
        // The harness itself must be sane: the unculled render shows the
        // three outward faces at their centres.
        for d in [0, 2, 4] {
            let f = Self.faceBase[d]
            let centre = SIMD3<Float>(0.5, 0.5, 0.5) + f.normal * 0.5
            let got = classify(pixelAt(unculled, viewProj: u.viewProj, point: centre))
            XCTAssertEqual(got, d, "unculled reference must show \(f.name) at its centre")
        }
    }

    /// THE GATE: through the production scene state, the cube shows its
    /// outward faces — the same faces the unculled reference shows —
    /// and none of the far faces appear anywhere.
    func testCubeShowsOutwardFaces() {
        let device = makeDevice()
        let verts = cubeVertices()
        let buf = device.makeBuffer(bytes: verts, length: verts.count * MemoryLayout<Vertex>.stride,
                                    options: .storageModeShared)!
        let cam = cubeCamera()
        var u = Uniforms()
        u.viewProj = cam.viewProj(aspect: Float(W) / Float(H))
        u.cameraPos = cam.position
        u.fogDensity = 0
        u.voxelSize = 1
        let bytes = render(device: device, frontFacing: nil) { renderer, enc in
            renderer.drawVoxels(enc, buffer: buf, vertexCount: verts.count,
                                uniforms: u, transparent: false)
        }
        print("=== CUBE, production (asserted) ===")
        print(asciiMap(bytes))
        // Each outward face centre shows its own colour.
        for d in [0, 2, 4] {
            let f = Self.faceBase[d]
            let centre = SIMD3<Float>(0.5, 0.5, 0.5) + f.normal * 0.5
            let got = classify(pixelAt(bytes, viewProj: u.viewProj, point: centre))
            XCTAssertEqual(got, d, "face centre must be \(f.name)")
        }
        // No far face anywhere in the frame.
        var farCount = 0
        for row in stride(from: 0, to: H, by: 4) {
            for col in stride(from: 0, to: W, by: 4) {
                if let idx = classify(pixel(bytes, col: col, row: row)), [1, 3, 5].contains(idx) {
                    farCount += 1
                }
            }
        }
        XCTAssertEqual(farCount, 0, "far (inner) faces must never be visible")
    }

    // MARK: - Scene B: real mesher output — ground + a stone voxel

    private func groundScene() -> (voxels: [IV3: UInt16], dirt: UInt16, stone: UInt16) {
        let dirt = MaterialDB.id(forKey: "dirt")!
        let stone = MaterialDB.id(forKey: "stone")!
        var voxels: [IV3: UInt16] = [:]
        for x in -4...3 { for z in -4...3 { voxels[IV3(x, 7, z)] = dirt } }
        voxels[IV3(0, 8, 0)] = stone
        return (voxels, dirt, stone)
    }

    func testGroundVoxelSkyAndLighting() {
        let device = makeDevice()
        let (voxels, _, _) = groundScene()
        let verts = Mesher.build(voxels: voxels, neighbour: { voxels[$0] ?? 0 },
                                 states: [:], transparentPass: false)
        let buf = device.makeBuffer(bytes: verts, length: verts.count * MemoryLayout<Vertex>.stride,
                                    options: .storageModeShared)!
        var cam = Camera()
        cam.target = SIMD3<Float>(0.125, 2.125, 0.125)
        cam.yaw = 0
        cam.pitch = 0.45
        cam.distance = 3.0
        var u = Uniforms()
        u.viewProj = cam.viewProj(aspect: Float(W) / Float(H))
        u.cameraPos = cam.position
        u.fogDensity = 0
        u.voxelSize = World.voxelSize
        let bytes = render(device: device, frontFacing: nil) { renderer, enc in
            renderer.drawVoxels(enc, buffer: buf, vertexCount: verts.count,
                                uniforms: u, transparent: false)
        }
        // Sky in the corner is the clear colour.
        assertRGB(pixelAtNDC(bytes, x: -0.92, y: 0.92),
                  RGB(r: Float(skyColor.r), g: Float(skyColor.g), b: Float(skyColor.b)),
                  tol: 0.03, "sky")
        // Stone +z face centre: base colour × face shade 0.68 × lighting.
        let stone = MaterialDB.def(MaterialDB.id(forKey: "stone")!)
        var front = litColor(base: RGB(r: stone.colorR, g: stone.colorG, b: stone.colorB),
                             normal: SIMD3(0, 0, 1))
        front = RGB(r: front.r * 0.68, g: front.g * 0.68, b: front.b * 0.68)
        let frontPx = pixelAt(bytes, viewProj: u.viewProj, point: SIMD3(0.125, 2.125, 0.25))
        assertRGB(frontPx, front, tol: 0.06, "stone front face")
        // Stone top face centre: shade 1.0, sun-facing — must be the
        // same material yet clearly BRIGHTER than the side face.
        var top = litColor(base: RGB(r: stone.colorR, g: stone.colorG, b: stone.colorB),
                           normal: SIMD3(0, 1, 0))
        top = RGB(r: top.r, g: top.g, b: top.b)
        let topPx = pixelAt(bytes, viewProj: u.viewProj, point: SIMD3(0.125, 2.25, 0.125))
        assertRGB(topPx, top, tol: 0.06, "stone top face")
        let lum: (RGB) -> Float = { $0.r * 0.3 + $0.g * 0.5 + $0.b * 0.2 }
        XCTAssertGreaterThan(lum(topPx), lum(frontPx) + 0.1,
                             "sun-lit top face must be brighter than the side face")
        // Dirt top: ground colour, lit — not the near-black underside.
        let dirt = MaterialDB.def(MaterialDB.id(forKey: "dirt")!)
        let dirtTop = litColor(base: RGB(r: dirt.colorR, g: dirt.colorG, b: dirt.colorB),
                               normal: SIMD3(0, 1, 0))
        let dirtPx = pixelAt(bytes, viewProj: u.viewProj, point: SIMD3(0.625, 2.0, 0.625))
        assertRGB(dirtPx, dirtTop, tol: 0.06, "dirt ground top")
    }

    // MARK: - Scene C: the first-person player camera

    func testPlayerViewSeesWorldRightSideOut() {
        let device = makeDevice()
        var (voxels, _, _) = groundScene()
        let stone = MaterialDB.id(forKey: "stone")!
        for y in 9...14 { voxels[IV3(0, y, 0)] = stone } // wall up to eye level
        let verts = Mesher.build(voxels: voxels, neighbour: { voxels[$0] ?? 0 },
                                 states: [:], transparentPass: false)
        let buf = device.makeBuffer(bytes: verts, length: verts.count * MemoryLayout<Vertex>.stride,
                                    options: .storageModeShared)!
        var player = Player(feet: V3(0.125, 2.0, 3.375))
        player.yaw = 0
        player.pitch = 0
        let (vp, eye) = PlayerCamera.viewProj(player: player, aspect: Float(W) / Float(H))
        var u = Uniforms()
        u.viewProj = vp
        u.cameraPos = eye
        u.fogDensity = 0
        u.voxelSize = World.voxelSize
        let bytes = render(device: device, frontFacing: nil) { renderer, enc in
            renderer.drawVoxels(enc, buffer: buf, vertexCount: verts.count,
                                uniforms: u, transparent: false)
        }
        // The wall's front (+z) face at eye height, dead ahead.
        let stoneDef = MaterialDB.def(stone)
        var front = litColor(base: RGB(r: stoneDef.colorR, g: stoneDef.colorG, b: stoneDef.colorB),
                             normal: SIMD3(0, 0, 1))
        front = RGB(r: front.r * 0.68, g: front.g * 0.68, b: front.b * 0.68)
        assertRGB(pixelAt(bytes, viewProj: vp, point: SIMD3(0.125, 3.7, 0.25)),
                  front, tol: 0.06, "player view: wall front face")
        // Ground ahead is lit dirt, sky above is the clear colour.
        let dirt = MaterialDB.def(MaterialDB.id(forKey: "dirt")!)
        let dirtTop = litColor(base: RGB(r: dirt.colorR, g: dirt.colorG, b: dirt.colorB),
                               normal: SIMD3(0, 1, 0))
        assertRGB(pixelAt(bytes, viewProj: vp, point: SIMD3(0.125, 2.0, 1.625)),
                  dirtTop, tol: 0.06, "player view: ground")
        assertRGB(pixelAtNDC(bytes, x: 0.9, y: 0.92),
                  RGB(r: Float(skyColor.r), g: Float(skyColor.g), b: Float(skyColor.b)),
                  tol: 0.03, "player view: sky")
    }

    // MARK: - Layout contract

    /// The vertex descriptor in VoxelRenderer is written against these
    /// exact offsets; pin them so a Vertex layout change breaks loudly
    /// here instead of silently scrambling normals/colours on device.
    func testVertexLayoutMatchesRenderCore() {
        XCTAssertEqual(MemoryLayout<Vertex>.stride, 52)
        XCTAssertEqual(MemoryLayout<Vertex>.offset(of: \.nx), 12)
        XCTAssertEqual(MemoryLayout<Vertex>.offset(of: \.r), 24)
        XCTAssertEqual(MemoryLayout<Vertex>.offset(of: \.sparkle), 40)
        XCTAssertEqual(MemoryLayout<Vertex>.offset(of: \.sheen), 44)
        XCTAssertEqual(MemoryLayout<Vertex>.offset(of: \.crack), 48)
    }
}
