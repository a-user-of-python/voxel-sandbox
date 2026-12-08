// Mesher.swift — face-culled voxel meshing (spec §8).
//
// Lives in VoxelCore (moved out of the app target in v1.1) so the winding
// and normal conventions are covered by host unit tests: the v1.0 device
// build rendered every model inside out because the app set Metal's
// back-face culling without matching frontFace state — a class of bug
// that must be caught by CI, not by the user's eyes.
//
// Convention: right-handed, counter-clockwise winding seen from OUTSIDE
// the voxel; every stored normal points away from the voxel centre, and
// cross(v1-v0, v2-v0) of each emitted triangle is a positive multiple of
// the stored normal (asserted by MesherTests). The Metal renderer pairs
// this with `setFrontFacing(.counterClockwise)` — settled by GPU
// evidence, not derivation: the v1.2 offscreen render test rendered
// the diagnostic cube both ways, and `.clockwise` (v1.1's ship state)
// showed the far inner faces while `.counterClockwise` matched the
// unculled depth-only reference exactly (CI run 47966438195).

import Foundation

public struct Vertex {
    public var px: Float, py: Float, pz: Float
    public var nx: Float, ny: Float, nz: Float
    public var r: Float, g: Float, b: Float, a: Float
    /// Per-face deterministic hash in [0, 1) — drives the shader's
    /// per-voxel brightness variation so large flat areas of one material
    /// don't read as a single plastic sheet (spec §14).
    public var sparkle: Float
    /// Surface sheen 0...1 — how strongly the material throws a
    /// view-dependent specular highlight (metals high, matte organics
    /// near zero). Derived from the material's data in `Mesher`.
    public var sheen: Float
    /// Visible damage 0...1 (1 − health, plus deformation) — the shader
    /// grows crack veins with it so damage reads at gameplay distance.
    public var crack: Float
    public init(px: Float, py: Float, pz: Float, nx: Float, ny: Float, nz: Float,
                r: Float, g: Float, b: Float, a: Float,
                sparkle: Float = 0.5, sheen: Float = 0, crack: Float = 0) {
        self.px = px; self.py = py; self.pz = pz
        self.nx = nx; self.ny = ny; self.nz = nz
        self.r = r; self.g = g; self.b = b; self.a = a
        self.sparkle = sparkle; self.sheen = sheen; self.crack = crack
    }
}

/// Builds face-culled meshes for chunks and bodies. Face shading is baked
/// per direction; hot voxels are tinted toward orange so heat is visible,
/// damaged voxels darken (cracks), deformed voxels are inset and
/// darkened (dents/compression), powered lamps glow.
public enum Mesher {
    public static let faceShade: [Float] = [0.78, 0.78, 1.0, 0.5, 0.68, 0.68] // +x -x +y -y +z -z
    // Corner offsets per face (two triangles, CCW outward).
    public static let faceCorners: [[(Float, Float, Float)]] = [
        [(1,0,0),(1,1,0),(1,1,1),(1,0,0),(1,1,1),(1,0,1)],   // +x
        [(0,0,1),(0,1,1),(0,1,0),(0,0,1),(0,1,0),(0,0,0)],   // -x
        [(0,1,1),(1,1,1),(1,1,0),(0,1,1),(1,1,0),(0,1,0)],   // +y
        [(0,0,0),(1,0,0),(1,0,1),(0,0,0),(1,0,1),(0,0,1)],   // -y
        [(0,0,1),(1,0,1),(1,1,1),(0,0,1),(1,1,1),(0,1,1)],   // +z
        [(1,0,0),(0,0,0),(0,1,0),(1,0,0),(0,1,0),(1,1,0)],   // -z
    ]
    public static let faceNormals: [(Float, Float, Float)] = [
        (1,0,0), (-1,0,0), (0,1,0), (0,-1,0), (0,0,1), (0,0,-1),
    ]

    public static func colour(of mat: UInt16, state: VoxelState?) -> (Float, Float, Float, Float) {
        let def = MaterialDB.def(mat)
        var r = def.colorR, g = def.colorG, b = def.colorB
        var a: Float = 1
        if def.transparent { a = 0.55 }
        if def.phase == .liquid { a = min(a, 0.75) }
        if def.phase == .gas { a = min(a, 0.35) }
        if let st = state {
            let heat = max(0, min(1, (st.temperature - 500) / 900))
            r = r + (1.0 - r) * heat; g = g * (1 - heat * 0.55); b = b * (1 - heat * 0.85)
            if st.health < 0.999 {
                let crack = 0.45 + 0.55 * st.health
                r *= crack; g *= crack; b *= crack
            }
            if st.deformation > 0.001 {
                let dent = 1 - 0.3 * st.deformation
                r *= dent; g *= dent; b *= dent
            }
            if st.emissive > 0.001 {
                // Powered lamp glow (warm white), added on top.
                r += st.emissive * 0.95; g += st.emissive * 0.8; b += st.emissive * 0.45
            }
        }
        return (r, g, b, a)
    }

    /// Deterministic per-(cell, face) hash in [0, 1). SplitMix-style
    /// integer mixing; stable across runs and platforms so a given voxel
    /// face always gets the same surface variation.
    public static func faceHash(cell: IV3, dir: Int) -> Float {
        var h: UInt64 = UInt64(bitPattern: Int64(cell.x)) &* 0x9E3779B97F4A7C15
        h ^= UInt64(bitPattern: Int64(cell.y)) &* 0xC2B2AE3D27D4EB4F
        h ^= UInt64(bitPattern: Int64(cell.z)) &* 0x165667B19E3779F9
        h ^= UInt64(dir &+ 1) &* 0x85EBCA77C2B2AE63
        h ^= h >> 33; h &*= 0xFF51AFD7ED558CCD
        h ^= h >> 33; h &*= 0xC4CEB9FE1A85EC53
        h ^= h >> 33
        return Float(h >> 40) / Float(1 << 24)
    }

    /// Specular sheen for a material, from its own data (spec §14:
    /// materials must LOOK different, not just behave differently).
    /// Electrical conductivity is the metalness proxy already in the
    /// catalog: good conductors are metals and throw a hard highlight;
    /// transparent solids (glass) get a moderate sheen; liquids a
    /// little; matte organics/minerals almost none.
    public static func surfaceSheen(of mat: UInt16) -> Float {
        let def = MaterialDB.def(mat)
        if def.phase == .liquid { return 0.35 }
        if def.phase == .gas { return 0 }
        let cond = def.electricalConductivity
        var sheen: Float = 0.05
        if cond > 1 { sheen = 0.05 + 0.8 * min(1, Float(log10(Double(cond))) / 7) }
        if def.transparent { sheen = max(sheen, 0.5) }
        return min(sheen, 0.9)
    }

    public static func isTransparent(_ mat: UInt16) -> Bool {
        let def = MaterialDB.def(mat)
        return def.transparent || def.phase == .liquid || def.phase == .gas
    }

    /// Mesh a set of voxels. `neighbour` resolves material ids in the same
    /// space (world cells or body-local cells); `states` carries the
    /// per-voxel dynamic state in that same space (may be empty).
    public static func build(voxels: [IV3: UInt16], neighbour: (IV3) -> UInt16,
                             states: [IV3: VoxelState], transparentPass: Bool) -> [Vertex] {
        var out: [Vertex] = []
        let s = World.voxelSize
        for (cell, mat) in voxels {
            if isTransparent(mat) != transparentPass { continue }
            let st = states[cell]
            let (r, g, b, a) = colour(of: mat, state: st)
            // Deformation insets the voxel's faces toward its centre.
            let inset = 1 - 0.22 * (st?.deformation ?? 0)
            for d in 0..<6 {
                let n = cell + IV3.dirs6[d]
                let nm = neighbour(n)
                if nm != 0 {
                    if transparentPass {
                        // Transparent faces draw against air or a *different*
                        // transparent material.
                        if !isTransparent(nm) || nm == mat { continue }
                    } else {
                        // Opaque faces draw against air or anything transparent.
                        if !isTransparent(nm) { continue }
                    }
                }
                let shade = faceShade[d]
                let nrm = faceNormals[d]
                let sparkle = faceHash(cell: cell, dir: d)
                let sheen = surfaceSheen(of: mat)
                let crack = min(1, (1 - (st?.health ?? 1)) + (st?.deformation ?? 0) * 0.5)
                for c in faceCorners[d] {
                    let cx = 0.5 + (c.0 - 0.5) * inset
                    let cy = 0.5 + (c.1 - 0.5) * inset
                    let cz = 0.5 + (c.2 - 0.5) * inset
                    out.append(Vertex(px: (Float(cell.x) + cx) * s,
                                      py: (Float(cell.y) + cy) * s,
                                      pz: (Float(cell.z) + cz) * s,
                                      nx: nrm.0, ny: nrm.1, nz: nrm.2,
                                      r: r * shade, g: g * shade, b: b * shade, a: a,
                                      sparkle: sparkle, sheen: sheen, crack: crack))
                }
            }
        }
        return out
    }
}
