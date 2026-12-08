// VoxelWorld.swift — sparse chunked voxel storage (spec §3).
//
// The world is a sparse map of 16^3 chunks keyed by chunk coordinate.
// Material ids are UInt16 (0 = air). Per-voxel dynamic state (temperature,
// damage, phase override, burning) lives in a sparse dictionary so untouched
// voxels cost nothing.

import Foundation

/// Dynamic per-voxel state, stored only for voxels that differ from default.
public struct VoxelState: Equatable {
    public var temperature: Float = World.ambientTemperature  // K
    public var health: Float = 1                              // 1 = undamaged
    public var phaseOverride: UInt8 = 0                       // 0 none, 1 molten, 2 vaporised
    public var burnTime: Float = 0                            // seconds of combustion left
    /// Permanent dent/compression from sub-fracture impacts (spec §10
    /// deformation model): 0 = pristine, 1 = fully buckled/compressed.
    /// Ductile materials accumulate this instead of losing health; it
    /// darkens and insets the rendered voxel and weakens it (see
    /// DamageSystem). Brittle materials do not deform — they crack.
    public var deformation: Float = 0
    /// Emissive glow 0...1 (powered lamps), written by ElectricSystem.
    public var emissive: Float = 0
    public init() {}
    public var isDefault: Bool {
        temperature == World.ambientTemperature && health == 1 && phaseOverride == 0
            && burnTime == 0 && deformation == 0 && emissive == 0
    }
}

// Manual Codable so v1.0 saves (which lack deformation/emissive) still load.
extension VoxelState: Codable {
    private enum CodingKeys: String, CodingKey {
        case temperature, health, phaseOverride, burnTime, deformation, emissive
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        temperature = try c.decodeIfPresent(Float.self, forKey: .temperature) ?? World.ambientTemperature
        health = try c.decodeIfPresent(Float.self, forKey: .health) ?? 1
        phaseOverride = try c.decodeIfPresent(UInt8.self, forKey: .phaseOverride) ?? 0
        burnTime = try c.decodeIfPresent(Float.self, forKey: .burnTime) ?? 0
        deformation = try c.decodeIfPresent(Float.self, forKey: .deformation) ?? 0
        emissive = try c.decodeIfPresent(Float.self, forKey: .emissive) ?? 0
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(temperature, forKey: .temperature)
        try c.encode(health, forKey: .health)
        try c.encode(phaseOverride, forKey: .phaseOverride)
        try c.encode(burnTime, forKey: .burnTime)
        try c.encode(deformation, forKey: .deformation)
        try c.encode(emissive, forKey: .emissive)
    }
}

public final class Chunk {
    public static let size = 16
    public static let volume = size * size * size
    public var data: [UInt16]
    public var solidCount: Int = 0
    public init() { data = [UInt16](repeating: 0, count: Chunk.volume) }
    public init(data: [UInt16]) {
        self.data = data
        solidCount = data.reduce(0) { $0 + ($1 != 0 ? 1 : 0) }
    }
    @inline(__always) public static func index(_ x: Int, _ y: Int, _ z: Int) -> Int {
        x + size * (z + size * y)
    }
    @inline(__always) public func get(_ x: Int, _ y: Int, _ z: Int) -> UInt16 {
        data[Chunk.index(x, y, z)]
    }
    /// Returns true if the value changed.
    @discardableResult public func set(_ x: Int, _ y: Int, _ z: Int, _ v: UInt16) -> Bool {
        let i = Chunk.index(x, y, z)
        let old = data[i]
        if old == v { return false }
        data[i] = v
        solidCount += (v != 0 ? 1 : 0) - (old != 0 ? 1 : 0)
        return true
    }
}

public struct RayHit {
    public var cell: IV3        // the solid cell that was hit
    public var normal: IV3      // face normal of the hit (points back along the ray)
    public var distance: Float
    public var point: V3
    public init(cell: IV3, normal: IV3, distance: Float, point: V3) {
        self.cell = cell; self.normal = normal; self.distance = distance; self.point = point
    }
    /// The empty cell adjacent to the hit face — where a new voxel is placed.
    public var placeCell: IV3 { cell + normal }
}

public final class World {
    /// Edge length of one voxel in metres. All physics uses metres.
    /// v1.1: 0.25 m — the user's on-device verdict was that the v1.0
    /// 0.5 m voxels felt too big. Pinned by a unit test.
    public static let voxelSize: Float = 0.25
    public static let voxelVolume: Float = voxelSize * voxelSize * voxelSize
    /// How close (metres) a settling body's voxel centres must be to cell
    /// centres for the body to dock back into the static world. Relative
    /// to voxel size so it scales with the grid.
    public static let dockTolerance: Float = voxelSize * 0.3
    public static let ambientTemperature: Float = 293
    public static let minY = 0
    public static let maxY = 255

    public var chunks: [IV3: Chunk] = [:]
    public var states: [IV3: VoxelState] = [:]
    /// Chunks whose meshes need rebuilding (renderer consumes and clears).
    public var dirtyChunks: Set<IV3> = []
    public var totalVoxels: Int = 0

    public init() {}

    // MARK: - Coordinates
    public static func chunkCoord(of cell: IV3) -> IV3 {
        IV3(floorDiv(cell.x, Chunk.size), floorDiv(cell.y, Chunk.size), floorDiv(cell.z, Chunk.size))
    }
    public static func localCoord(of cell: IV3) -> IV3 {
        IV3(cell.x - floorDiv(cell.x, Chunk.size) * Chunk.size,
            cell.y - floorDiv(cell.y, Chunk.size) * Chunk.size,
            cell.z - floorDiv(cell.z, Chunk.size) * Chunk.size)
    }
    /// World-space centre of a voxel cell.
    public static func centre(of cell: IV3) -> V3 {
        V3((Float(cell.x) + 0.5) * voxelSize, (Float(cell.y) + 0.5) * voxelSize, (Float(cell.z) + 0.5) * voxelSize)
    }
    /// Voxel cell containing a world-space point.
    public static func cell(at p: V3) -> IV3 {
        IV3(Int(floor(p.x / voxelSize)), Int(floor(p.y / voxelSize)), Int(floor(p.z / voxelSize)))
    }

    // MARK: - Access
    @inline(__always) public func get(_ cell: IV3) -> UInt16 {
        guard cell.y >= World.minY && cell.y <= World.maxY else { return 0 }
        guard let chunk = chunks[World.chunkCoord(of: cell)] else { return 0 }
        let l = World.localCoord(of: cell)
        return chunk.get(l.x, l.y, l.z)
    }
    public func get(_ x: Int, _ y: Int, _ z: Int) -> UInt16 { get(IV3(x, y, z)) }

    @discardableResult
    public func set(_ cell: IV3, _ value: UInt16) -> Bool {
        guard cell.y >= World.minY && cell.y <= World.maxY else { return false }
        let cc = World.chunkCoord(of: cell)
        var chunk = chunks[cc]
        if chunk == nil {
            if value == 0 { return false }
            chunk = Chunk()
            chunks[cc] = chunk!
        }
        let l = World.localCoord(of: cell)
        let old = chunk!.get(l.x, l.y, l.z)
        let changed = chunk!.set(l.x, l.y, l.z, value)
        if changed {
            totalVoxels += (value != 0 ? 1 : 0) - (old != 0 ? 1 : 0)
            markDirty(at: cell)
            if value == 0 { states.removeValue(forKey: cell) }
        }
        return changed
    }
    public func set(_ x: Int, _ y: Int, _ z: Int, _ value: UInt16) { set(IV3(x, y, z), value) }

    /// Fix totalVoxels after direct chunk manipulation (used by generation/load).
    public func recountVoxels() {
        totalVoxels = chunks.values.reduce(0) { $0 + $1.solidCount }
    }

    private func markDirty(at cell: IV3) {
        let cc = World.chunkCoord(of: cell)
        dirtyChunks.insert(cc)
        // Neighbouring chunks are dirty when the cell is on a chunk border,
        // because their face culling depends on this cell.
        let l = World.localCoord(of: cell)
        if l.x == 0 { dirtyChunks.insert(cc + IV3(-1, 0, 0)) }
        if l.x == Chunk.size - 1 { dirtyChunks.insert(cc + IV3(1, 0, 0)) }
        if l.y == 0 { dirtyChunks.insert(cc + IV3(0, -1, 0)) }
        if l.y == Chunk.size - 1 { dirtyChunks.insert(cc + IV3(0, 1, 0)) }
        if l.z == 0 { dirtyChunks.insert(cc + IV3(0, 0, -1)) }
        if l.z == Chunk.size - 1 { dirtyChunks.insert(cc + IV3(0, 0, 1)) }
    }
    public func markAllDirty() { dirtyChunks.formUnion(chunks.keys) }
    /// Flag a cell's chunk (and border neighbours) for mesh rebuild after
    /// a state-only visual change, e.g. a lamp's emissive glow changing.
    public func noteVisualChange(at cell: IV3) { markDirty(at: cell) }

    // MARK: - State
    public func state(at cell: IV3) -> VoxelState { states[cell] ?? VoxelState() }
    public func setState(at cell: IV3, _ s: VoxelState) {
        if s.isDefault { states.removeValue(forKey: cell) } else { states[cell] = s }
    }
    public func temperature(at cell: IV3) -> Float { states[cell]?.temperature ?? World.ambientTemperature }
    public func setTemperature(at cell: IV3, _ t: Float) {
        var s = state(at: cell); s.temperature = t; setState(at: cell, s)
    }
    /// Effective phase of a voxel: its phase override if set, else the material's.
    public func phase(at cell: IV3) -> Phase {
        let id = get(cell)
        if id == 0 { return .gas }
        if let s = states[cell] {
            if s.phaseOverride == 1 { return .liquid }
            if s.phaseOverride == 2 { return .gas }
        }
        return MaterialDB.def(id).phase
    }
    public func isSolid(at cell: IV3) -> Bool {
        let id = get(cell)
        return id != 0 && phase(at: cell) == .solid
    }

    // MARK: - Flat test world (spec §3: broad, flat, undamaged)
    /// Ground footprint in cells: x,z in [-128, 127] — the same ~64 m
    /// across as v1.0, at twice the resolution. Layers keep the same
    /// physical thicknesses as v1.0: y=0..1 bedrock (0.5 m), y=2..3
    /// stone (0.5 m), y=4..7 dirt (1 m). Top surface is y=7's top face
    /// at height 2.0 m.
    public static let groundHalf = 128
    public static let groundTopY = 7
    /// Material key the flat generator puts at a given ground layer.
    public static func groundMaterialKey(atY y: Int) -> String? {
        switch y {
        case 0...1: return "bedrock"
        case 2...3: return "stone"
        case 4...7: return "dirt"
        default: return nil
        }
    }
    public static func makeFlat() -> World {
        let w = World()
        let bedrock = MaterialDB.id(forKey: "bedrock")!
        let stone = MaterialDB.id(forKey: "stone")!
        let dirt = MaterialDB.id(forKey: "dirt")!
        for cx in -8...7 {
            for cz in -8...7 {
                let chunk = Chunk()
                for x in 0..<Chunk.size {
                    for z in 0..<Chunk.size {
                        chunk.set(x, 0, z, bedrock)
                        chunk.set(x, 1, z, bedrock)
                        chunk.set(x, 2, z, stone)
                        chunk.set(x, 3, z, stone)
                        for y in 4...7 { chunk.set(x, y, z, dirt) }
                    }
                }
                w.chunks[IV3(cx, 0, cz)] = chunk
            }
        }
        w.recountVoxels()
        w.markAllDirty()
        return w
    }

    // MARK: - Raycast (Amanatides & Woo voxel traversal)
    public func raycast(origin: V3, direction: V3, maxDistance: Float) -> RayHit? {
        let dir = direction.normalized
        if dir.lengthSquared == 0 { return nil }
        var cell = World.cell(at: origin)
        let step = IV3(dir.x > 0 ? 1 : -1, dir.y > 0 ? 1 : -1, dir.z > 0 ? 1 : -1)
        func boundaryDist(_ o: Float, _ d: Float, _ c: Int) -> Float {
            if d == 0 { return .infinity }
            let cellMin = Float(c) * World.voxelSize
            let next = d > 0 ? cellMin + World.voxelSize : cellMin
            return (next - o) / d
        }
        var tMax = V3(boundaryDist(origin.x, dir.x, cell.x),
                      boundaryDist(origin.y, dir.y, cell.y),
                      boundaryDist(origin.z, dir.z, cell.z))
        let tDelta = V3(dir.x != 0 ? abs(World.voxelSize / dir.x) : .infinity,
                        dir.y != 0 ? abs(World.voxelSize / dir.y) : .infinity,
                        dir.z != 0 ? abs(World.voxelSize / dir.z) : .infinity)
        var t: Float = 0
        var normal = IV3.zero
        // If the origin is inside a solid cell, report it with a zero normal.
        if get(cell) != 0 {
            return RayHit(cell: cell, normal: IV3.zero, distance: 0, point: origin)
        }
        while t <= maxDistance {
            if tMax.x < tMax.y && tMax.x < tMax.z {
                cell.x += step.x; t = tMax.x; tMax.x += tDelta.x
                normal = IV3(-step.x, 0, 0)
            } else if tMax.y < tMax.z {
                cell.y += step.y; t = tMax.y; tMax.y += tDelta.y
                normal = IV3(0, -step.y, 0)
            } else {
                cell.z += step.z; t = tMax.z; tMax.z += tDelta.z
                normal = IV3(0, 0, -step.z)
            }
            if get(cell) != 0 {
                return RayHit(cell: cell, normal: normal, distance: t, point: origin + dir * t)
            }
        }
        return nil
    }

    // MARK: - Run-length coding for saves
    public static func rleEncode(_ data: [UInt16]) -> [UInt32] {
        var out: [UInt32] = []
        var i = 0
        while i < data.count {
            let v = data[i]
            var run = 1
            while i + run < data.count && data[i + run] == v && run < 0xFFFF { run += 1 }
            out.append(UInt32(v) | (UInt32(run) << 16))
            i += run
        }
        return out
    }
    public static func rleDecode(_ rle: [UInt32]) -> [UInt16] {
        var out: [UInt16] = []
        out.reserveCapacity(Chunk.volume)
        for word in rle {
            let v = UInt16(word & 0xFFFF)
            let run = Int(word >> 16)
            for _ in 0..<run { out.append(v) }
        }
        return out
    }
}
