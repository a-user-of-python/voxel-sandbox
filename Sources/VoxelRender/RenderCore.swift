// RenderCore.swift — the Metal render core, shared by the app and the
// CI render tests.
//
// v1.0 and v1.1 both shipped an inside-out world to the user's iPad.
// v1.1's "fix" was reasoned from convention (a frontFacing call) and
// verified only by host-side math tests — nobody ever looked at actual
// GPU output. This file exists so that can never happen again: the
// pipelines, the scene state (cull mode / front-facing winding / depth),
// the camera math and the shaders live here, in a package target, and
// Tests/VoxelRenderTests renders real scenes through THIS code
// offscreen on the CI runner and asserts on the pixels.
//
// The app target compiles this file directly (same module as the rest
// of the app); the package builds it as the VoxelRender library target
// for the tests. The `#if canImport` import covers both worlds.

#if canImport(VoxelCore)
import VoxelCore
#endif
import Metal
import simd

// MARK: - Uniforms (layout must match the MSL `Uniforms` struct exactly)

public struct Uniforms {
    public var viewProj = matrix_identity_float4x4
    public var model = matrix_identity_float4x4
    public var sunDir = SIMD3<Float>(0.45, 0.8, 0.35)
    public var cameraPos = SIMD3<Float>()
    public var fogDensity: Float = 0.0038
    public var time: Float = 0
    public var voxelSize: Float = 0.25
    public init() {}
}

// MARK: - Cameras

/// Orbit camera (build-friendly): yaw/pitch/distance around a target.
public struct Camera {
    public var target = SIMD3<Float>(0, 3, 0)
    public var yaw: Float = 0.7
    public var pitch: Float = 0.5
    public var distance: Float = 26
    public var fov: Float = 60 * .pi / 180
    public init() {}

    public var position: SIMD3<Float> {
        let cp = cos(pitch), sp = sin(pitch)
        let off = SIMD3<Float>(sin(yaw) * cp, sp, cos(yaw) * cp) * distance
        return target + off
    }
    public var forward: SIMD3<Float> { simd_normalize(target - position) }

    public func viewProj(aspect: Float) -> simd_float4x4 {
        let view = simd_float4x4(lookAt: position, target: target, up: SIMD3<Float>(0, 1, 0))
        let proj = simd_float4x4(perspectiveFov: fov, aspect: aspect, near: 0.1, far: 700)
        return proj * view
    }

    /// World-space ray through a normalised device point (-1..1).
    public func ray(ndc: SIMD2<Float>, aspect: Float) -> (origin: SIMD3<Float>, dir: SIMD3<Float>) {
        let vp = viewProj(aspect: aspect)
        let inv = simd_inverse(vp)
        let near4 = inv * SIMD4<Float>(ndc.x, ndc.y, 0, 1)
        let far4 = inv * SIMD4<Float>(ndc.x, ndc.y, 1, 1)
        let near = SIMD3<Float>(near4.x / near4.w, near4.y / near4.w, near4.z / near4.w)
        let far = SIMD3<Float>(far4.x / far4.w, far4.y / far4.w, far4.z / far4.w)
        return (position, simd_normalize(far - near))
    }
}

/// First-person camera math for the player character.
public enum PlayerCamera {
    /// View-projection + eye position for the first-person player camera.
    public static func viewProj(player: Player, aspect: Float)
        -> (viewProj: simd_float4x4, eye: SIMD3<Float>) {
        let eye = SIMD3<Float>(player.eyePosition.x, player.eyePosition.y, player.eyePosition.z)
        let f = player.forward
        let target = eye + SIMD3<Float>(f.x, f.y, f.z)
        let view = simd_float4x4(lookAt: eye, target: target, up: SIMD3<Float>(0, 1, 0))
        let proj = simd_float4x4(perspectiveFov: 60 * .pi / 180, aspect: aspect, near: 0.05, far: 700)
        return (proj * view, eye)
    }

    /// World-space ray through a normalised device point from the player's eye.
    public static func ray(player: Player, ndc: SIMD2<Float>, aspect: Float)
        -> (origin: SIMD3<Float>, dir: SIMD3<Float>) {
        let (vp, eye) = viewProj(player: player, aspect: aspect)
        let inv = simd_inverse(vp)
        let near4 = inv * SIMD4<Float>(ndc.x, ndc.y, 0, 1)
        let far4 = inv * SIMD4<Float>(ndc.x, ndc.y, 1, 1)
        let near = SIMD3<Float>(near4.x / near4.w, near4.y / near4.w, near4.z / near4.w)
        let far = SIMD3<Float>(far4.x / far4.w, far4.y / far4.w, far4.z / far4.w)
        return (eye, simd_normalize(far - near))
    }
}

public extension simd_float4x4 {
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

// MARK: - Shaders
//
// The MSL source is embedded as a string and compiled at runtime
// (makeLibrary(source:)) so the app and the render tests are guaranteed
// to run identical shader code — there is no separate .metal file that
// could drift from what CI verified.

public let ShaderSource = #"""
#include <metal_stdlib>
using namespace metal;

struct Uniforms {
    float4x4 viewProj;
    float4x4 model;
    float3 sunDir;
    float3 cameraPos;
    float fogDensity;
    float time;
    float voxelSize;
};

struct VertexIn {
    float3 position [[attribute(0)]];
    float3 normal   [[attribute(1)]];
    float4 color    [[attribute(2)]];
    float sparkle   [[attribute(3)]];
    float sheen     [[attribute(4)]];
    float crack     [[attribute(5)]];
};

struct VertexOut {
    float4 position [[position]];
    float3 worldPos;
    float3 localPos;
    float3 normal;
    float4 color;
    float sparkle;
    float sheen;
    float crack;
};

vertex VertexOut voxel_vertex(VertexIn in [[stage_in]],
                              constant Uniforms &u [[buffer(1)]]) {
    VertexOut out;
    float4 world = u.model * float4(in.position, 1.0);
    out.worldPos = world.xyz;
    out.localPos = in.position;
    out.position = u.viewProj * world;
    out.normal = normalize((u.model * float4(in.normal, 0.0)).xyz);
    out.color = in.color;
    out.sparkle = in.sparkle;
    out.sheen = in.sheen;
    out.crack = in.crack;
    return out;
}

fragment float4 voxel_fragment(VertexOut in [[stage_in]],
                               constant Uniforms &u [[buffer(1)]]) {
    float3 n = normalize(in.normal);
    float3 sun = normalize(u.sunDir);
    float diffuse = max(dot(n, sun), 0.0);
    float light = 0.42 + 0.58 * diffuse;
    float3 col = in.color.rgb;
    // Per-voxel surface variation: a stable per-face hash jitter so one
    // material never reads as a single flat plastic sheet (spec §14).
    col *= 0.92 + 0.16 * in.sparkle;
    // Face-local coordinates (in voxel units) for seams and cracks.
    float3 lp = fract(in.localPos / u.voxelSize);
    float3 an = abs(n);
    float2 tang = an.x > 0.5 ? lp.zy : (an.y > 0.5 ? lp.xz : lp.xy);
    // Edge seams: slight darkening at voxel borders so individual
    // blocks and structure edges read at gameplay distance.
    float edge = min(min(tang.x, 1.0 - tang.x), min(tang.y, 1.0 - tang.y));
    col *= mix(0.84, 1.0, smoothstep(0.0, 0.09, edge));
    // Crack veins that grow with damage (spec §10/§14: damage must READ).
    if (in.crack > 0.02) {
        float3 sp = fract(in.localPos / u.voxelSize * 3.0);
        float2 st = an.x > 0.5 ? sp.zy : (an.y > 0.5 ? sp.xz : sp.xy);
        float d = min(min(st.x, 1.0 - st.x), min(st.y, 1.0 - st.y));
        float vein = 1.0 - smoothstep(0.0, 0.045, d);
        float gate = step(fract(in.sparkle * 7.31 + 0.17), clamp(in.crack * 1.2, 0.0, 1.0));
        col *= 1.0 - vein * gate * in.crack * 0.6;
    }
    col *= light;
    // Sheen: a view-dependent highlight. Metals and glass glint;
    // matte materials stay flat.
    float3 vdir = normalize(u.cameraPos - in.worldPos);
    float3 hv = normalize(sun + vdir);
    float spec = pow(max(dot(n, hv), 0.0), 28.0) * in.sheen;
    col += spec * (0.25 + 0.75 * diffuse) * float3(1.0, 0.98, 0.94);
    // Distance fog toward the sky colour.
    float dist = length(in.worldPos - u.cameraPos);
    float f = 1.0 - exp(-dist * u.fogDensity);
    float3 fogColor = float3(0.62, 0.74, 0.86);
    col = mix(col, fogColor, clamp(f, 0.0, 1.0));
    return float4(col, in.color.a);
}

// Instanced small cubes (particles, projectiles).
struct InstanceIn {
    float3 position [[attribute(0)]];  // unit cube corner (-0.5..0.5)
    float3 normal   [[attribute(1)]];
    float3 instPos  [[attribute(2)]];
    float4 instColor [[attribute(3)]];
    float instSize  [[attribute(4)]];
};

vertex VertexOut particle_vertex(InstanceIn in [[stage_in]],
                                 constant Uniforms &u [[buffer(1)]]) {
    VertexOut out;
    float3 world = in.instPos + in.position * in.instSize;
    out.worldPos = world;
    out.localPos = world;
    out.position = u.viewProj * float4(world, 1.0);
    out.normal = in.normal;
    out.color = in.instColor;
    out.sparkle = 0.5;
    out.sheen = 0.0;
    out.crack = 0.0;
    return out;
}

// Simple coloured lines (selection highlight).
struct LineIn {
    float3 position [[attribute(0)]];
    float4 color    [[attribute(1)]];
};

vertex VertexOut line_vertex(LineIn in [[stage_in]],
                             constant Uniforms &u [[buffer(1)]]) {
    VertexOut out;
    out.position = u.viewProj * float4(in.position, 1.0);
    out.worldPos = in.position;
    out.localPos = in.position;
    out.normal = float3(0, 1, 0);
    out.color = in.color;
    out.sparkle = 0.5;
    out.sheen = 0.0;
    out.crack = 0.0;
    return out;
}

fragment float4 line_fragment(VertexOut in [[stage_in]]) {
    return in.color;
}
"""#

// MARK: - The renderer

/// Owns the pipelines, the depth state and — critically — the scene
/// state (cull mode + front-facing winding) for every voxel draw. Both
/// the app's MTKView renderer and the CI render tests drive scenes
/// through this class, so what CI verifies is what ships.
public final class VoxelRenderer {
    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue

    /// The winding the production build uses. v1.1 shipped `.clockwise`
    /// on a convention argument and the user's iPad rendered inside
    /// out. v1.2 settles it with GPU evidence (CI run 47966438195):
    /// rendered offscreen through this class, `.clockwise` showed the
    /// diagnostic cube's far INNER faces (magenta/cyan/dark-green —
    /// the device symptom), while `.counterClockwise` matched the
    /// unculled depth-only reference pixel for pixel. Two hand
    /// derivations disagreed with each other across v1.0/v1.1; the
    /// render test is the authority now. This constant and the test
    /// that pins it (Tests/VoxelRenderTests) change together, never
    /// separately.
    public static var productionFrontFacing: MTLWinding = .counterClockwise
    /// Winding used by THIS instance (tests may override for diagnosis).
    public var frontFacing: MTLWinding
    /// Cull mode used by this instance (`.back` in production; tests
    /// may use `.none` as a reference render).
    public var cullMode: MTLCullMode = .back

    private let opaquePipeline: MTLRenderPipelineState
    private let transparentPipeline: MTLRenderPipelineState
    private let particlePipeline: MTLRenderPipelineState
    private let linePipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let particleCubeBuffer: MTLBuffer

    public init(device: MTLDevice, colorPixelFormat: MTLPixelFormat,
                depthPixelFormat: MTLPixelFormat,
                frontFacing: MTLWinding = VoxelRenderer.productionFrontFacing) throws {
        self.device = device
        self.frontFacing = frontFacing
        commandQueue = device.makeCommandQueue()!
        let lib = try device.makeLibrary(source: ShaderSource, options: nil)

        func makePipeline(vertex: String, blending: Bool) throws -> MTLRenderPipelineState {
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = lib.makeFunction(name: vertex)
            desc.fragmentFunction = lib.makeFunction(name: "voxel_fragment")
            desc.colorAttachments[0].pixelFormat = colorPixelFormat
            desc.depthAttachmentPixelFormat = depthPixelFormat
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
            vd.attributes[3].format = .float; vd.attributes[3].offset = 40; vd.attributes[3].bufferIndex = 0
            vd.attributes[4].format = .float; vd.attributes[4].offset = 44; vd.attributes[4].bufferIndex = 0
            vd.attributes[5].format = .float; vd.attributes[5].offset = 48; vd.attributes[5].bufferIndex = 0
            vd.layouts[0].stride = MemoryLayout<Vertex>.stride
            desc.vertexDescriptor = vd
            return try device.makeRenderPipelineState(descriptor: desc)
        }
        opaquePipeline = try makePipeline(vertex: "voxel_vertex", blending: false)
        transparentPipeline = try makePipeline(vertex: "voxel_vertex", blending: true)

        // Particle pipeline (instanced cubes).
        let pdesc = MTLRenderPipelineDescriptor()
        pdesc.vertexFunction = lib.makeFunction(name: "particle_vertex")
        pdesc.fragmentFunction = lib.makeFunction(name: "voxel_fragment")
        pdesc.colorAttachments[0].pixelFormat = colorPixelFormat
        pdesc.depthAttachmentPixelFormat = depthPixelFormat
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
        particlePipeline = try device.makeRenderPipelineState(descriptor: pdesc)

        // Line pipeline.
        let ldesc = MTLRenderPipelineDescriptor()
        ldesc.vertexFunction = lib.makeFunction(name: "line_vertex")
        ldesc.fragmentFunction = lib.makeFunction(name: "line_fragment")
        ldesc.colorAttachments[0].pixelFormat = colorPixelFormat
        ldesc.depthAttachmentPixelFormat = depthPixelFormat
        let lvd = MTLVertexDescriptor()
        lvd.attributes[0].format = .float3; lvd.attributes[0].offset = 0; lvd.attributes[0].bufferIndex = 0
        lvd.attributes[1].format = .float4; lvd.attributes[1].offset = 12; lvd.attributes[1].bufferIndex = 0
        lvd.layouts[0].stride = 28
        ldesc.vertexDescriptor = lvd
        linePipeline = try device.makeRenderPipelineState(descriptor: ldesc)

        let ddesc = MTLDepthStencilDescriptor()
        ddesc.depthCompareFunction = .less
        ddesc.isDepthWriteEnabled = true
        depthState = device.makeDepthStencilState(descriptor: ddesc)!

        // Unit-cube vertex data for instanced particles (positions +
        // normals interleaved, 24-byte stride).
        var cube: [Float] = []
        let faces: [(SIMD3<Float>, [SIMD3<Float>])] = [
            (SIMD3(1, 0, 0), [SIMD3(0.5, -0.5, -0.5), SIMD3(0.5, 0.5, -0.5), SIMD3(0.5, 0.5, 0.5), SIMD3(0.5, -0.5, 0.5)]),
            (SIMD3(-1, 0, 0), [SIMD3(-0.5, -0.5, 0.5), SIMD3(-0.5, 0.5, 0.5), SIMD3(-0.5, 0.5, -0.5), SIMD3(-0.5, -0.5, -0.5)]),
            (SIMD3(0, 1, 0), [SIMD3(-0.5, 0.5, 0.5), SIMD3(0.5, 0.5, 0.5), SIMD3(0.5, 0.5, -0.5), SIMD3(-0.5, 0.5, -0.5)]),
            (SIMD3(0, -1, 0), [SIMD3(-0.5, -0.5, -0.5), SIMD3(0.5, -0.5, -0.5), SIMD3(0.5, -0.5, 0.5), SIMD3(-0.5, -0.5, 0.5)]),
            (SIMD3(0, 0, 1), [SIMD3(-0.5, -0.5, 0.5), SIMD3(0.5, -0.5, 0.5), SIMD3(0.5, 0.5, 0.5), SIMD3(-0.5, 0.5, 0.5)]),
            (SIMD3(0, 0, -1), [SIMD3(0.5, -0.5, -0.5), SIMD3(-0.5, -0.5, -0.5), SIMD3(-0.5, 0.5, -0.5), SIMD3(0.5, 0.5, -0.5)]),
        ]
        for (n, corners) in faces {
            for i in [0, 1, 2, 0, 2, 3] {
                let c = corners[i]
                cube += [c.x, c.y, c.z, n.x, n.y, n.z]
            }
        }
        particleCubeBuffer = device.makeBuffer(bytes: cube, length: cube.count * 4,
                                               options: .storageModeShared)!
    }

    /// The scene state every voxel draw in the game runs under: depth
    /// test/write on, back-face culling with the production winding.
    /// This exact call is what the render tests exercise.
    public func setSceneState(_ enc: MTLRenderCommandEncoder) {
        enc.setDepthStencilState(depthState)
        enc.setCullMode(cullMode)
        enc.setFrontFacing(frontFacing)
    }

    /// Draw one voxel vertex buffer (a chunk mesh, a body mesh, or the
    /// paste ghost) with the given uniforms.
    public func drawVoxels(_ enc: MTLRenderCommandEncoder, buffer: MTLBuffer,
                           vertexCount: Int, uniforms: Uniforms, transparent: Bool) {
        guard vertexCount > 0 else { return }
        enc.setRenderPipelineState(transparent ? transparentPipeline : opaquePipeline)
        var u = uniforms
        enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.setVertexBuffer(buffer, offset: 0, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertexCount)
    }

    /// Draw instanced particle cubes. `instances` is the packed array
    /// [pos.xyz, color.rgba, size] × N (8 floats per instance).
    public func drawParticles(_ enc: MTLRenderCommandEncoder, instances: [Float], uniforms: Uniforms) {
        guard !instances.isEmpty else { return }
        guard let instBuf = device.makeBuffer(bytes: instances, length: instances.count * 4,
                                              options: .storageModeShared) else { return }
        enc.setRenderPipelineState(particlePipeline)
        var u = uniforms
        u.model = matrix_identity_float4x4
        enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.setVertexBuffer(particleCubeBuffer, offset: 0, index: 0)
        enc.setVertexBuffer(instBuf, offset: 0, index: 2)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 36,
                           instanceCount: instances.count / 8)
    }

    /// Draw line vertices ([pos.xyz, color.rgba] × N, 7 floats each).
    public func drawLines(_ enc: MTLRenderCommandEncoder, vertices: [Float], uniforms: Uniforms) {
        guard !vertices.isEmpty else { return }
        guard let buf = device.makeBuffer(bytes: vertices, length: vertices.count * 4,
                                          options: .storageModeShared) else { return }
        enc.setRenderPipelineState(linePipeline)
        var u = uniforms
        u.model = matrix_identity_float4x4
        enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.setVertexBuffer(buf, offset: 0, index: 0)
        enc.drawPrimitives(type: .line, vertexStart: 0, vertexCount: vertices.count / 7)
    }
}
