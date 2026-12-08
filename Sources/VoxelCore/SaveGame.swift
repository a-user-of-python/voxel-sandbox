import Foundation

// MARK: - World save/load (spec §15) — versioned Codable format

/// Serialised world: RLE-compressed chunks, sparse per-voxel states,
/// components, dynamic bodies, joints and the event history.
public struct SaveGame: Codable {
    public var version: Int = 1
    public var time: Float = 0
    public var nextBodyId: Int = 1
    public var chunks: [ChunkDTO] = []
    public var states: [StateDTO] = []
    public var worldComponents: [CompDTO] = []
    public var bodies: [BodyDTO] = []
    public var joints: [JointDTO] = []
    public var events: [SimEvent] = []

    public struct ChunkDTO: Codable { public var coord: IV3; public var rle: [UInt32] }
    public struct StateDTO: Codable { public var cell: IV3; public var state: VoxelState }
    public struct CompDTO: Codable { public var cell: IV3; public var component: Component }
    public struct JointDTO: Codable {
        public var bodyAId: Int; public var bodyBId: Int?
        public var anchorALocal: IV3; public var anchorBLocal: IV3
        public var kind: ComponentKind; public var axisLocal: V3
    }
    public struct BodyDTO: Codable {
        public var id: Int
        public var originCell: IV3
        public var voxels: [IV3: UInt16]
        public var components: [IV3: Component]
        public var states: [IV3: VoxelState]
        public var position: V3
        public var orientation: Quat
        public var velocity: V3
        public var angularVelocity: V3
        public var asleep: Bool
    }

    public func jsonData() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return try enc.encode(self)
    }
    public static func from(data: Data) throws -> SaveGame {
        try JSONDecoder().decode(SaveGame.self, from: data)
    }

    /// Corrupted/incompatible save recovery (§15): try the primary data;
    /// if it does not decode as a current-version save, fall back to the
    /// backup copy. Returns nil only when neither is usable, so the
    /// caller can keep playing on a fresh world instead of crashing.
    public static func decodeWithFallback(primary: Data, backup: Data?)
        -> (save: SaveGame, usedBackup: Bool)? {
        if let s = try? from(data: primary), s.version == 1 { return (s, false) }
        if let backup, let s = try? from(data: backup), s.version == 1 { return (s, true) }
        return nil
    }
}

extension Simulation {
    public func makeSave() -> SaveGame {
        var save = SaveGame()
        save.time = time
        save.nextBodyId = nextBodyId
        save.chunks = world.chunks.map { (coord, chunk) in
            SaveGame.ChunkDTO(coord: coord, rle: World.rleEncode(chunk.data))
        }
        save.states = world.states.map { SaveGame.StateDTO(cell: $0.key, state: $0.value) }
        save.worldComponents = worldComponents.map { SaveGame.CompDTO(cell: $0.key, component: $0.value) }
        save.bodies = bodies.map { b in
            SaveGame.BodyDTO(id: b.id, originCell: b.originCell, voxels: b.voxels,
                             components: b.components, states: b.states,
                             position: b.position, orientation: b.orientation,
                             velocity: b.velocity, angularVelocity: b.angularVelocity,
                             asleep: b.asleep)
        }
        save.joints = joints.map { j in
            SaveGame.JointDTO(bodyAId: j.bodyAId, bodyBId: j.bodyBId,
                              anchorALocal: j.anchorALocal, anchorBLocal: j.anchorBLocal,
                              kind: j.kind, axisLocal: j.axisLocal)
        }
        save.events = events.events
        return save
    }

    public func loadSave(_ save: SaveGame) {
        world.chunks.removeAll()
        world.states.removeAll()
        for dto in save.chunks {
            let data = World.rleDecode(dto.rle)
            if data.count == Chunk.volume {
                world.chunks[dto.coord] = Chunk(data: data)
            }
        }
        world.recountVoxels()
        world.states = Dictionary(uniqueKeysWithValues: save.states.map { ($0.cell, $0.state) })
        worldComponents = Dictionary(uniqueKeysWithValues: save.worldComponents.map { ($0.cell, $0.component) })
        bodies = save.bodies.map { dto in
            let b = Body(id: dto.id, voxels: dto.voxels, components: dto.components,
                         states: dto.states, position: dto.position)
            b.originCell = dto.originCell
            b.orientation = dto.orientation
            b.velocity = dto.velocity
            b.angularVelocity = dto.angularVelocity
            b.asleep = dto.asleep
            return b
        }
        joints = save.joints.map { dto in
            Joint(bodyAId: dto.bodyAId, bodyBId: dto.bodyBId, anchorALocal: dto.anchorALocal,
                  anchorBLocal: dto.anchorBLocal, kind: dto.kind, axisLocal: dto.axisLocal)
        }
        nextBodyId = save.nextBodyId
        time = save.time
        events.restore(save.events)
        particles.clear()
        projectiles.removeAll()
        undoStack.removeAll()
        redoStack.removeAll()
        fluidInterest.removeAll()
        for cell in worldComponents.keys { registerFluidInterest(at: cell) }
        world.markAllDirty()
    }
}
