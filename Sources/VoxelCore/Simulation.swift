// Simulation.swift — the orchestrator (spec §16).
//
// Owns the static world, rigid bodies, joints, particles, projectiles and
// the event log, and advances everything with a fixed-step pipeline:
//   forces (Vehicles) -> integrate -> collisions (this file) -> joints ->
//   sleep/dock -> projectiles/particles, with fluids/thermal/chemistry/
//   electrics on a slower tick (SimSystems.swift).
//
// Support model: static voxels are "anchored" if connected (through solid,
// non-granular voxels) to the y==0 layer. Anything unanchored becomes a
// rigid body. Settled bodies that align with the grid dock back into the
// static world, which keeps structures stable and editable.

import Foundation

public struct Joint {
    public var bodyAId: Int
    public var bodyBId: Int?          // nil = anchored to a static world cell
    public var anchorALocal: IV3      // joint voxel in body A
    public var anchorBLocal: IV3      // joint voxel in body B, or world cell if B is nil
    public var kind: ComponentKind    // .hinge or .slider
    public var axisLocal: V3          // slider axis / hinge axis in A's frame
    public init(bodyAId: Int, bodyBId: Int?, anchorALocal: IV3, anchorBLocal: IV3,
                kind: ComponentKind, axisLocal: V3) {
        self.bodyAId = bodyAId; self.bodyBId = bodyBId
        self.anchorALocal = anchorALocal; self.anchorBLocal = anchorBLocal
        self.kind = kind; self.axisLocal = axisLocal
    }
}

public struct SimHit {
    public var point: V3
    public var normal: V3
    public var distance: Float
    public var worldCell: IV3?        // set for static-world hits
    public var body: Body?            // set for body hits
    public var bodyLocal: IV3?        // hit voxel in body-local coords
    /// Cell where a placed voxel would go (static) or local cell (body).
    public var placeWorldCell: IV3?
    public var placeBodyLocal: IV3?
}

public struct CellChange {
    public var cell: IV3
    public var oldMat: UInt16, newMat: UInt16
    public var oldComp: Component?, newComp: Component?
    public var oldState: VoxelState?, newState: VoxelState?
}

public final class Simulation {
    public var world: World
    public var bodies: [Body] = []
    public var worldComponents: [IV3: Component] = [:]
    public var joints: [Joint] = []
    public var particles = ParticleSystem()
    public var projectiles: [Projectile] = []
    public var events = EventLog()
    public var pendingSounds: [SoundEvent] = []
    /// Cells the fluid/thermal/chemistry systems keep active.
    public var fluidInterest: Set<IV3> = []

    public var time: Float = 0
    public var rng = SeededRNG(seed: 0xC0FFEE)
    public var paused = false
    public var timeScale: Float = 1
    public var supportDirty = false
    private var supportSeeds: [IV3] = []

    public var possessedBodyId: Int?
    var nextBodyId = 1

    // Diagnostics (read by the overlay).
    public var lastStepMs: Double = 0
    public var lastPhysicsMs: Double = 0
    public var lastSlowTickMs: Double = 0
    public var lastChemistryMs: Double = 0

    var undoStack: [[CellChange]] = []
    var redoStack: [[CellChange]] = []
    private var slowTickAcc: Float = 0
    public let slowTickInterval: Float = 0.1

    public init(world: World = World.makeFlat()) {
        self.world = world
    }

    public func body(id: Int) -> Body? { bodies.first { $0.id == id } }

    // MARK: - Editing

    /// Flag that support may have changed around a cell (used by damage,
    /// blasts and debris deposits, which are not undoable edits).
    public func markSupportDirty(around cell: IV3) {
        supportDirty = true
        supportSeeds.append(cell)
    }

    /// Record + apply a batch of world-cell changes as one undoable edit.
    public func applyEdit(_ changes: [(cell: IV3, mat: UInt16, comp: Component?)]) {
        var record: [CellChange] = []
        for ch in changes {
            let oldMat = world.get(ch.cell)
            let oldComp = worldComponents[ch.cell]
            let oldState = world.states[ch.cell]
            if oldMat == ch.mat && oldComp == ch.comp { continue }
            setCellDirect(ch.cell, ch.mat, ch.comp)
            record.append(CellChange(cell: ch.cell, oldMat: oldMat, newMat: ch.mat,
                                     oldComp: oldComp, newComp: ch.comp,
                                     oldState: oldState, newState: world.states[ch.cell]))
        }
        if !record.isEmpty {
            undoStack.append(record)
            redoStack.removeAll()
            supportDirty = true
            supportSeeds += record.map { $0.cell }
            wakeBodiesNear(record.map { $0.cell })
            // Edits resolve support immediately (placing into thin air or
            // cutting a support detaches right away, not on the next frame).
            recheckSupport()
        }
    }

    private func setCellDirect(_ cell: IV3, _ mat: UInt16, _ comp: Component?) {
        world.set(cell, mat)
        if let comp = comp, mat != 0 {
            worldComponents[cell] = comp
        } else {
            worldComponents.removeValue(forKey: cell)
        }
        if mat != 0, let t = MaterialDB.def(mat).placementTemperature {
            world.setTemperature(at: cell, t)
        }
        if mat != 0 { registerFluidInterest(at: cell) }
    }

    public func place(cell: IV3, material: UInt16) {
        applyEdit([(cell, material, nil)])
    }
    public func placeComponent(cell: IV3, material: UInt16, component: Component) {
        applyEdit([(cell, material, component)])
    }
    public func remove(cell: IV3) {
        applyEdit([(cell, 0, nil)])
    }
    /// Repair: restore health of a voxel and its neighbours (spec §12).
    public func repair(cell: IV3) {
        for d in [IV3.zero] + IV3.dirs6 {
            let c = cell + d
            var st = world.state(at: c)
            if st.health < 1 {
                st.health = 1
                world.setState(at: c, st)
            }
        }
        for b in bodies {
            let local = b.localCell(atLocalPoint: b.toLocal(World.centre(of: cell)))
            var st = b.state(atLocal: local)
            if st.health < 1 { st.health = 1; b.setState(atLocal: local, st) }
        }
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public func undo() {
        guard let record = undoStack.popLast() else { return }
        removeBodiesOverlapping(record.map { $0.cell })
        for ch in record.reversed() {
            setCellDirect(ch.cell, ch.oldMat, ch.oldComp)
            if let s = ch.oldState { world.states[ch.cell] = s } else { world.states.removeValue(forKey: ch.cell) }
        }
        redoStack.append(record)
        supportDirty = true
        supportSeeds += record.map { $0.cell }
    }
    public func redo() {
        guard let record = redoStack.popLast() else { return }
        removeBodiesOverlapping(record.map { $0.cell })
        for ch in record {
            setCellDirect(ch.cell, ch.newMat, ch.newComp)
            if let s = ch.newState { world.states[ch.cell] = s } else { world.states.removeValue(forKey: ch.cell) }
        }
        undoStack.append(record)
        supportDirty = true
        supportSeeds += record.map { $0.cell }
    }

    private func removeBodiesOverlapping(_ cells: [IV3]) {
        let set = Set(cells)
        for b in bodies where b.voxels.keys.contains(where: { set.contains(worldCell(of: b, local: $0)) }) {
            removeBody(b)
        }
    }

    public func worldCell(of body: Body, local: IV3) -> IV3 {
        World.cell(at: body.worldCentre(of: local))
    }

    private func wakeBodiesNear(_ cells: [IV3]) {
        for b in bodies where b.asleep {
            let (lo, hi) = b.worldAABB
            for c in cells {
                let p = World.centre(of: c)
                if p.x > lo.x - 1 && p.x < hi.x + 1 && p.y > lo.y - 1 && p.y < hi.y + 1 && p.z > lo.z - 1 && p.z < hi.z + 1 {
                    b.wake()
                    break
                }
            }
        }
    }

    // MARK: - Support analysis & detachment

    public func isStructural(_ cell: IV3) -> Bool {
        let id = world.get(cell)
        if id == 0 { return false }
        if world.phase(at: cell) != .solid { return false }
        return !MaterialDB.def(id).granular
    }

    /// Is the face between `cell` and its neighbour in direction `dir` a joint face?
    private func isJointFace(from cell: IV3, dir: Int) -> (Bool, ComponentKind, IV3) {
        let n = cell + IV3.dirs6[dir]
        if let comp = worldComponents[cell], comp.isJoint, comp.facing.rawValue == dir {
            return (true, comp.kind, cell)
        }
        if let comp = worldComponents[n], comp.isJoint, comp.facing.rawValue == (dir ^ 1) {
            return (true, comp.kind, n)
        }
        return (false, .hinge, cell)
    }

    /// Breadth-first collect of one structural component, stopping at joint
    /// faces. Returns the component, joint links found, and whether the
    /// search found a ground anchor (y == 0 cell) or hit the visited cap.
    private func collectComponent(from start: IV3, cap: Int)
        -> (cells: Set<IV3>, jointLinks: [(inCell: IV3, outCell: IV3, kind: ComponentKind)], anchored: Bool, capped: Bool) {
        var visited = Set<IV3>()
        var queue: [IV3] = [start]
        var links: [(IV3, IV3, ComponentKind)] = []
        var anchored = false
        visited.insert(start)
        var head = 0
        while head < queue.count {
            let c = queue[head]; head += 1
            if c.y == 0 { anchored = true; break }
            if visited.count > cap { return (visited, links, anchored, true) }
            for d in 0..<6 {
                let n = c + IV3.dirs6[d]
                if visited.contains(n) || !isStructural(n) { continue }
                let (isJoint, kind, _) = isJointFace(from: c, dir: d)
                if isJoint {
                    links.append((c, n, kind))
                    continue
                }
                visited.insert(n)
                queue.append(n)
            }
        }
        return (visited, links, anchored, false)
    }

    public func recheckSupport() {
        if !supportDirty { return }
        supportDirty = false
        let seeds = supportSeeds
        supportSeeds.removeAll()
        var starts = Set<IV3>()
        for s in seeds {
            if isStructural(s) { starts.insert(s) }
            for d in 0..<6 {
                let n = s + IV3.dirs6[d]
                if isStructural(n) { starts.insert(n) }
            }
        }
        var processed = Set<IV3>()
        var detachQueue: [(cells: Set<IV3>, links: [(IV3, IV3, ComponentKind)])] = []
        for start in starts where !processed.contains(start) {
            // Cap scales with the 0.25 m grid (structures hold 8× the
            // voxels of the 0.5 m grid for the same physical size).
            let r = collectComponent(from: start, cap: 60000)
            processed.formUnion(r.cells)
            if r.capped {
                fullRecheck()
                return
            }
            if !r.anchored && !r.cells.isEmpty {
                detachQueue.append((r.cells, r.jointLinks))
            }
        }
        // Detach, remembering which body each cell went to, then wire joints.
        var cellToBody: [IV3: Int] = [:]
        var createdLinks: [(IV3, IV3, ComponentKind)] = []
        for item in detachQueue {
            if let b = detachComponent(item.cells) {
                for c in item.cells { cellToBody[c] = b.id }
                createdLinks += item.links
            }
        }
        for (inCell, outCell, kind) in createdLinks {
            guard let aId = cellToBody[inCell] else { continue }
            let facingDir = (0..<6).first { inCell + IV3.dirs6[$0] == outCell } ?? 2
            let axis = jointAxis(facing: Direction(rawValue: facingDir) ?? .posY)
            if let bId = cellToBody[outCell], bId != aId {
                joints.append(Joint(bodyAId: aId, bodyBId: bId, anchorALocal: localOf(aId, worldCell: inCell),
                                    anchorBLocal: localOf(bId, worldCell: outCell), kind: kind, axisLocal: axis))
            } else if isStructural(outCell) {
                joints.append(Joint(bodyAId: aId, bodyBId: nil, anchorALocal: localOf(aId, worldCell: inCell),
                                    anchorBLocal: outCell, kind: kind, axisLocal: axis))
            }
        }
    }

    private func jointAxis(facing: Direction) -> V3 {
        let f = facing.vector
        let up = abs(f.y) > 0.5 ? V3(1, 0, 0) : V3(0, 1, 0)
        return f.cross(up).normalized
    }

    /// Local coord of a world cell inside a body that was just detached from it
    /// (bodies remember their detachment origin via their voxel keys).
    private func localOf(_ bodyId: Int, worldCell: IV3) -> IV3 {
        guard let b = body(id: bodyId) else { return worldCell }
        // The body's local frame origin in world cells:
        return worldCell - b.originCell
    }

    private func fullRecheck() {
        // Global anchored flood fill from every y==0 structural cell.
        var anchored = Set<IV3>()
        var queue: [IV3] = []
        for (cc, chunk) in world.chunks {
            for i in 0..<Chunk.volume where chunk.data[i] != 0 {
                let local = IV3(i % 16, (i / 256) % 16, (i / 16) % 16)
                let cell = IV3(cc.x * 16 + local.x, cc.y * 16 + local.y, cc.z * 16 + local.z)
                if cell.y == 0 && isStructural(cell) {
                    anchored.insert(cell)
                    queue.append(cell)
                }
            }
        }
        var head = 0
        while head < queue.count {
            let c = queue[head]; head += 1
            for d in 0..<6 {
                let n = c + IV3.dirs6[d]
                if anchored.contains(n) || !isStructural(n) { continue }
                if isJointFace(from: c, dir: d).0 { continue }
                anchored.insert(n)
                queue.append(n)
            }
        }
        // Everything structural and unanchored detaches.
        var remaining = Set<IV3>()
        for (cc, chunk) in world.chunks {
            for i in 0..<Chunk.volume where chunk.data[i] != 0 {
                let local = IV3(i % 16, (i / 256) % 16, (i / 16) % 16)
                let cell = IV3(cc.x * 16 + local.x, cc.y * 16 + local.y, cc.z * 16 + local.z)
                if isStructural(cell) && !anchored.contains(cell) { remaining.insert(cell) }
            }
        }
        var seen = Set<IV3>()
        for cell in remaining where !seen.contains(cell) {
            let r = collectComponent(from: cell, cap: Int.max)
            seen.formUnion(r.cells)
            detachComponent(r.cells)
        }
    }

    /// Turn a set of static cells into a rigid body. Returns the body.
    @discardableResult
    public func detachComponent(_ cells: Set<IV3>) -> Body? {
        guard let first = cells.first else { return nil }
        let origin = first
        var voxels: [IV3: UInt16] = [:]
        var comps: [IV3: Component] = [:]
        var sts: [IV3: VoxelState] = [:]
        for c in cells {
            let local = c - origin
            voxels[local] = world.get(c)
            if let comp = worldComponents[c] { comps[local] = comp }
            if let st = world.states[c] { sts[local] = st }
        }
        let body = Body(id: nextBodyId, voxels: voxels, components: comps, states: sts,
                        position: .zero)
        nextBodyId += 1
        body.originCell = origin
        body.position = origin.toV3() * World.voxelSize + body.centreOfMassLocal
        for c in cells {
            world.set(c, 0)
            worldComponents.removeValue(forKey: c)
            world.states.removeValue(forKey: c)
        }
        bodies.append(body)
        if cells.count >= 4 {
            events.log(time: time, kind: .detach,
                       message: "Structure detached (\(cells.count) voxels) and is now a falling body")
        }
        return body
    }

    public func removeBody(_ body: Body) {
        bodies.removeAll { $0 === body }
        joints.removeAll { $0.bodyAId == body.id || $0.bodyBId == body.id }
        if possessedBodyId == body.id { possessedBodyId = nil }
    }

    /// After a body loses voxels it may be in several pieces; split off the
    /// pieces beyond the largest as new bodies sharing the parent's frame.
    public func splitBodyIfNeeded(_ body: Body) {
        guard body.voxels.count > 1 else { return }
        var visited = Set<IV3>()
        var components: [[IV3]] = []
        for start in body.voxels.keys where !visited.contains(start) {
            var comp: [IV3] = []
            var queue = [start]
            visited.insert(start)
            var head = 0
            while head < queue.count {
                let c = queue[head]; head += 1
                comp.append(c)
                for d in 0..<6 {
                    let n = c + IV3.dirs6[d]
                    if visited.contains(n) || body.voxels[n] == nil { continue }
                    // Joint faces split bodies too.
                    if let cj = body.components[c], cj.isJoint, cj.facing.rawValue == d { continue }
                    if let nj = body.components[n], nj.isJoint, nj.facing.rawValue == (d ^ 1) { continue }
                    visited.insert(n)
                    queue.append(n)
                }
            }
            components.append(comp)
        }
        if components.count <= 1 { return }
        components.sort { $0.count > $1.count }
        let parentCom = body.centreOfMassLocal
        for compCells in components.dropFirst() {
            var voxels: [IV3: UInt16] = [:]
            var comps: [IV3: Component] = [:]
            var sts: [IV3: VoxelState] = [:]
            for c in compCells {
                voxels[c] = body.voxels[c]
                if let cp = body.components[c] { comps[c] = cp }
                if let st = body.states[c] { sts[c] = st }
                body.voxels.removeValue(forKey: c)
                body.components.removeValue(forKey: c)
                body.states.removeValue(forKey: c)
            }
            let nb = Body(id: nextBodyId, voxels: voxels, components: comps, states: sts, position: .zero)
            nextBodyId += 1
            nb.originCell = body.originCell
            nb.orientation = body.orientation
            let comDelta = nb.centreOfMassLocal - parentCom
            nb.position = body.position + body.orientation.rotate(comDelta)
            let r = nb.position - body.position
            nb.velocity = body.velocity + body.angularVelocity.cross(r)
            nb.angularVelocity = body.angularVelocity
            bodies.append(nb)
        }
        body.recomputeMassProperties()
        body.rebuildSurfaceList()
        body.meshDirty = true
    }

    // MARK: - Raycast (world + bodies)

    public func raycastAll(origin: V3, direction: V3, maxDistance: Float) -> SimHit? {
        var best: SimHit?
        if let hit = world.raycast(origin: origin, direction: direction, maxDistance: maxDistance) {
            best = SimHit(point: hit.point, normal: hit.normal.toV3(), distance: hit.distance,
                          worldCell: hit.cell, body: nil, bodyLocal: nil,
                          placeWorldCell: hit.normal == IV3.zero ? nil : hit.placeCell, placeBodyLocal: nil)
        }
        for b in bodies {
            if let h = raycastBody(b, origin: origin, direction: direction, maxDistance: maxDistance),
               h.distance < (best?.distance ?? .infinity) {
                best = h
            }
        }
        return best
    }

    private func raycastBody(_ b: Body, origin: V3, direction: V3, maxDistance: Float) -> SimHit? {
        // Transform the ray into body-local cell space (metres -> cells).
        let inv = b.orientation.conjugate
        let lo = inv.rotate(origin - b.position) + b.centreOfMassLocal
        let ld = inv.rotate(direction.normalized)
        let cellOrigin = lo / World.voxelSize
        var cell = IV3(Int(floor(cellOrigin.x)), Int(floor(cellOrigin.y)), Int(floor(cellOrigin.z)))
        let step = IV3(ld.x > 0 ? 1 : -1, ld.y > 0 ? 1 : -1, ld.z > 0 ? 1 : -1)
        func bdist(_ o: Float, _ d: Float, _ c: Int) -> Float {
            if d == 0 { return .infinity }
            let next = d > 0 ? Float(c) + 1 : Float(c)
            return (next - o) / d
        }
        var tMax = V3(bdist(cellOrigin.x, ld.x, cell.x), bdist(cellOrigin.y, ld.y, cell.y), bdist(cellOrigin.z, ld.z, cell.z))
        let tDelta = V3(ld.x != 0 ? abs(1 / ld.x) : .infinity, ld.y != 0 ? abs(1 / ld.y) : .infinity, ld.z != 0 ? abs(1 / ld.z) : .infinity)
        var t: Float = 0
        var normal = IV3.zero
        if b.voxels[cell] != nil {
            return SimHit(point: origin, normal: .zero, distance: 0, worldCell: nil, body: b,
                          bodyLocal: cell, placeWorldCell: nil, placeBodyLocal: nil)
        }
        while t * World.voxelSize <= maxDistance {
            if tMax.x < tMax.y && tMax.x < tMax.z {
                cell.x += step.x; t = tMax.x; tMax.x += tDelta.x; normal = IV3(-step.x, 0, 0)
            } else if tMax.y < tMax.z {
                cell.y += step.y; t = tMax.y; tMax.y += tDelta.y; normal = IV3(0, -step.y, 0)
            } else {
                cell.z += step.z; t = tMax.z; tMax.z += tDelta.z; normal = IV3(0, 0, -step.z)
            }
            if b.voxels[cell] != nil {
                let distM = t * World.voxelSize
                let worldNormal = b.orientation.rotate(normal.toV3())
                return SimHit(point: origin + direction.normalized * distM, normal: worldNormal,
                              distance: distM, worldCell: nil, body: b, bodyLocal: cell,
                              placeWorldCell: nil, placeBodyLocal: cell + normal)
            }
        }
        return nil
    }

    // MARK: - Main step

    public func step(dt rawDt: Float) {
        let t0 = ProcessInfo.processInfo.systemUptime
        if supportDirty { recheckSupport() }
        if paused { lastStepMs = 0; return }
        let dt = min(rawDt, 0.05) * timeScale
        if dt <= 0 { return }
        time += dt
        // Control handling: a possessed body never sleeps (so it can
        // never dock away mid-drive), any body receiving control input
        // wakes, and a possessed body's fire input triggers its weapon
        // components (control binding, §5). In v1.0 stepPhysics skipped
        // asleep bodies entirely, so a settled vehicle ignored the
        // throttle forever — one of the reasons Drive "didn't work".
        for b in bodies {
            let c = b.control
            let driven = b.id == possessedBodyId
                || abs(c.throttle) + abs(c.steer) + abs(c.pitch) + abs(c.roll) + abs(c.yaw) > 0.01
            if driven && b.asleep { b.wake() }
            if b.id == possessedBodyId && c.fire {
                b.control.fire = false
                for (local, comp) in b.components where comp.kind == .blaster || comp.kind == .cannon {
                    fireWeapon(from: b, at: local, comp: comp)
                }
            }
        }
        let substeps = 2
        let sdt = dt / Float(substeps)
        for _ in 0..<substeps {
            stepPhysics(sdt)
        }
        let physEnd = ProcessInfo.processInfo.systemUptime
        lastPhysicsMs = (physEnd - t0) * 1000

        // Projectiles & particles run once per frame step.
        stepProjectiles(dt)
        particles.step(dt: dt, world: world) { [weak self] p in
            guard let self = self else { return }
            // Settled debris deposits as a voxel if its cell is free — and
            // not inside a dynamic body (a voxel materialising inside a
            // resting body wedges it into the floor; found by CI trace).
            let cell = World.cell(at: p.position + V3(0, World.voxelSize * 0.6, 0))
            let cellCentre = World.centre(of: cell)
            let insideBody = self.bodies.contains { b in
                let (lo, hi) = b.worldAABB
                let m = World.voxelSize * 0.55
                return cellCentre.x > lo.x - m && cellCentre.x < hi.x + m
                    && cellCentre.y > lo.y - m && cellCentre.y < hi.y + m
                    && cellCentre.z > lo.z - m && cellCentre.z < hi.z + m
            }
            if !insideBody && self.world.get(cell) == 0 && p.material != 0 {
                self.world.set(cell, p.material)
                self.supportDirty = true
                self.supportSeeds.append(cell)
            }
        }

        slowTickAcc += dt
        if slowTickAcc >= slowTickInterval {
            let tickDt = slowTickAcc
            slowTickAcc = 0
            slowTick(dt: tickDt)
        }
        lastStepMs = (ProcessInfo.processInfo.systemUptime - t0) * 1000
    }

    private func stepPhysics(_ dt: Float) {
        // Forces & integration.
        for b in bodies where !b.asleep {
            VehicleSystem.applyForces(sim: self, body: b, dt: dt)
            b.velocity.y -= 9.8 * dt
            // Mild air drag.
            b.velocity = b.velocity * (1 - 0.02 * dt)
            b.angularVelocity = b.angularVelocity * (1 - 0.4 * dt)
            b.velocity = b.velocity.clampedLength(max: 60)
            b.position += b.velocity * dt
            b.orientation = b.orientation.integrated(omega: b.angularVelocity, dt: dt)
        }
        // Collisions.
        for b in bodies where !b.asleep {
            collideBodyWithWorld(b)
        }
        collideBodies()
        solveJoints()
        // Sleep & docking.
        for b in bodies {
            updateSleep(b, dt: dt)
        }
    }

    // MARK: - Collision: body vs static world

    private struct Contact {
        var bodyVoxel: IV3
        var worldCell: IV3
        var normal: V3
        var depth: Float
        var point: V3
    }

    private func collideBodyWithWorld(_ b: Body) {
        var contacts: [Contact] = []
        for local in b.surfaceVoxels {
            let wc = b.worldCentre(of: local)
            let centreCell = World.cell(at: wc)
            for dz in -1...1 {
                for dy in -1...1 {
                    for dx in -1...1 {
                        let sc = centreCell + IV3(dx, dy, dz)
                        if !world.isSolid(at: sc) { continue }
                        let cc = World.centre(of: sc)
                        let delta = wc - cc
                        if delta.lengthSquared < 0.0001 { continue } // coincident centres: no valid normal
                        let overlap = V3(World.voxelSize - abs(delta.x),
                                         World.voxelSize - abs(delta.y),
                                         World.voxelSize - abs(delta.z))
                        if overlap.x <= 0 || overlap.y <= 0 || overlap.z <= 0 { continue }
                        // Normal = axis of least penetration, from static cell toward body voxel.
                        // VERTICAL BIAS (v1.2): when the body voxel's centre is
                        // clearly above/below the cell's centre and the vertical
                        // penetration is within a small band of the minimum, the
                        // contact is a resting/rolling one and takes the Y normal
                        // even if a horizontal axis has slightly less penetration.
                        // Without this, a wheel rolling over a cell boundary gets
                        // a SIDEWAYS normal from the cell it is leaving (the
                        // min-axis rule fires on a corner sliver) and the contact
                        // resolves as a head-on crash at full driving speed —
                        // a braking impulse plus impact damage every 0.25 m,
                        // which is what actually crippled driving in v1.0–v1.2
                        // (acceptance car: 2.7 m in 4 s, decaying to a crawl,
                        // digging in and damaging itself). A genuine wall hit
                        // has its centre near the wall cell's height, so the
                        // |delta.y| guard keeps its side normal.
                        var n = V3.zero
                        var depth: Float = 0
                        let minPen = min(overlap.x, min(overlap.y, overlap.z))
                        if abs(delta.y) > World.voxelSize * 0.4 && overlap.y <= minPen * 3 + 0.02 {
                            n = V3(0, delta.y >= 0 ? 1 : -1, 0); depth = overlap.y
                        } else if overlap.x <= overlap.y && overlap.x <= overlap.z {
                            n = V3(delta.x >= 0 ? 1 : -1, 0, 0); depth = overlap.x
                        } else if overlap.y <= overlap.z {
                            n = V3(0, delta.y >= 0 ? 1 : -1, 0); depth = overlap.y
                        } else {
                            n = V3(0, 0, delta.z >= 0 ? 1 : -1); depth = overlap.z
                        }
                        contacts.append(Contact(bodyVoxel: local, worldCell: sc, normal: n, depth: depth, point: wc))
                    }
                }
            }
        }
        b.contactCount = contacts.count
        b.wheelContact = false
        if contacts.isEmpty { return }
        let mEff = b.mass / Float(max(1, contacts.count))
        var maxPush = V3.zero
        for c in contacts {
            // An earlier contact in this same pass may have fractured this
            // world cell away; the contact is then stale — skip it.
            if world.get(c.worldCell) == 0 { continue }
            if let comp = b.components[c.bodyVoxel], comp.kind == .wheel, c.normal.y > 0.4 {
                b.wheelContact = true
            }
            let vp = b.velocityAt(point: c.point)
            let vn = vp.dot(c.normal)
            if vn < 0 {
                let worldMat = MaterialDB.def(world.get(c.worldCell))
                let bodyMat = MaterialDB.def(b.voxels[c.bodyVoxel] ?? 1)
                var e = (worldMat.restitution + bodyMat.restitution) * 0.5
                if -vn < 1.2 { e = 0 }
                let jn = -(1 + e) * vn * mEff
                b.applyImpulse(c.normal * jn, at: c.point)
                // Friction. Wheel voxels roll: their contact friction is
                // heavily reduced, or a wheeled vehicle can never
                // overcome its own contact friction to start moving.
                let vpAfter = b.velocityAt(point: c.point)
                let vt = vpAfter - c.normal * vpAfter.dot(c.normal)
                var mu = (worldMat.friction + bodyMat.friction) * 0.5
                if b.components[c.bodyVoxel]?.kind == .wheel { mu *= 0.35 }
                if vt.lengthSquared > 1e-8 {
                    var jt = vt * (-mEff * mu * 2)
                    if jt.length > jn * mu { jt = jt.normalized * (jn * mu) }
                    b.applyImpulse(jt, at: c.point)
                }
                // Impact damage (energy at this contact, kJ).
                let energy = 0.5 * mEff * vn * vn / 1000 // true kinetic energy share, kJ
                if energy > 0.05 {
                    DamageSystem.impactWorld(self, cell: c.worldCell, energyKJ: energy, soundAt: c.point)
                    DamageSystem.impactBody(self, body: b, local: c.bodyVoxel, energyKJ: energy, soundAt: c.point)
                    if energy > 6 {
                        events.log(time: time, kind: .crash,
                                   message: "Impact \(Int(energy)) kJ — \(bodyMat.name) on \(worldMat.name)")
                    }
                }
            }
            // Positional de-penetration: keep the strongest push per axis,
            // so a side contact can never cancel the vertical recovery.
            let push = c.normal * max(0, c.depth - 0.004) * 0.6
            if abs(push.x) > abs(maxPush.x) { maxPush.x = push.x }
            if abs(push.y) > abs(maxPush.y) { maxPush.y = push.y }
            if abs(push.z) > abs(maxPush.z) { maxPush.z = push.z }
        }
        if maxPush.lengthSquared > 0 {
            b.position += maxPush.clampedLength(max: 0.12)
        }
    }

    // MARK: - Collision: body vs body

    private func collideBodies() {
        if bodies.count < 2 { return }
        for i in 0..<bodies.count {
            for j in (i + 1)..<bodies.count {
                let a = bodies[i], b = bodies[j]
                if a.asleep && b.asleep { continue }
                let (aLo, aHi) = a.worldAABB
                let (bLo, bHi) = b.worldAABB
                if aHi.x < bLo.x || bHi.x < aLo.x || aHi.y < bLo.y || bHi.y < aLo.y || aHi.z < bLo.z || bHi.z < aLo.z { continue }
                collidePair(a, b)
            }
        }
    }

    private func collidePair(_ a: Body, _ b: Body) {
        // Sample the smaller body's surface voxels into the larger's grid.
        // Contact normals point from the big body's voxel toward the small
        // body's voxel (i.e. the direction that pushes `small` away).
        let (small, big) = a.voxels.count <= b.voxels.count ? (a, b) : (b, a)
        var contacts: [(point: V3, normal: V3, depth: Float, sLocal: IV3, bLocal: IV3)] = []
        for local in small.surfaceVoxels {
            let wc = small.worldCentre(of: local)
            let cell = big.localCell(atLocalPoint: big.toLocal(wc))
            guard big.voxels[cell] != nil else { continue }
            let bc = big.worldCentre(of: cell)
            let delta = wc - bc
            if delta.lengthSquared < 1e-9 { continue }
            let depth = World.voxelSize - delta.length
            if depth <= 0 { continue }
            contacts.append((wc, delta.normalized, depth, local, cell))
        }
        if contacts.isEmpty { return }
        a.wake(); b.wake()
        let invSmall = 1 / max(small.mass, 0.001)
        let invBig = 1 / max(big.mass, 0.001)
        let invSum = invSmall + invBig
        let mEff = (1 / invSum) / Float(contacts.count)
        for c in contacts {
            let relVel = small.velocityAt(point: c.point) - big.velocityAt(point: c.point)
            let vn = relVel.dot(c.normal)
            if vn < 0 {
                let matS = MaterialDB.def(small.voxels[c.sLocal] ?? 1)
                let matB = MaterialDB.def(big.voxels[c.bLocal] ?? 1)
                var e = (matS.restitution + matB.restitution) * 0.5
                if -vn < 1.2 { e = 0 }
                let j = -(1 + e) * vn * mEff
                small.applyImpulse(c.normal * j, at: c.point)
                big.applyImpulse(-c.normal * j, at: c.point)
                let energy = 0.5 * mEff * vn * vn / 1000 // true kinetic energy share, kJ
                if energy > 0.05 {
                    DamageSystem.impactBody(self, body: small, local: c.sLocal, energyKJ: energy, soundAt: c.point)
                    DamageSystem.impactBody(self, body: big, local: c.bLocal, energyKJ: energy, soundAt: c.point)
                }
            }
            // Positional correction split by inverse mass.
            let corr = c.normal * (max(0, c.depth - 0.004) * 0.4)
            small.position += corr * (invSmall / invSum)
            big.position -= corr * (invBig / invSum)
        }
    }

    // MARK: - Joints (point constraints — see PROGRESS.md)

    private func solveJoints() {
        for _ in 0..<2 {
            for joint in joints {
                guard let a = body(id: joint.bodyAId) else { continue }
                let aPoint = a.worldCentre(of: joint.anchorALocal) + a.orientation.rotate(jointFaceOffset(a, joint))
                if let bId = joint.bodyBId, let b = body(id: bId) {
                    let bPoint = b.worldCentre(of: joint.anchorBLocal) + b.orientation.rotate(jointFaceOffset(b, joint))
                    var delta = bPoint - aPoint
                    if joint.kind == .slider {
                        let axis = a.orientation.rotate(joint.axisLocal)
                        delta = delta - axis * delta.dot(axis)
                    }
                    if delta.lengthSquared < 1e-10 { continue }
                    let totalInv = 1 / max(a.mass, 0.001) + 1 / max(b.mass, 0.001)
                    a.position += delta * ((1 / max(a.mass, 0.001)) / totalInv) * 0.8
                    b.position -= delta * ((1 / max(b.mass, 0.001)) / totalInv) * 0.8
                    a.wake(); b.wake()
                } else {
                    let target = World.centre(of: joint.anchorBLocal)
                    var delta = target - aPoint
                    if joint.kind == .slider {
                        let axis = a.orientation.rotate(joint.axisLocal)
                        delta = delta - axis * delta.dot(axis)
                    }
                    if delta.lengthSquared < 1e-10 { continue }
                    a.position += delta * 0.8
                    a.wake()
                }
            }
        }
    }

    private func jointFaceOffset(_ body: Body, _ joint: Joint) -> V3 {
        // Anchor at the centre of the joint voxel; offset refinement is minor.
        _ = body; _ = joint
        return .zero
    }

    // MARK: - Sleep & docking

    private func updateSleep(_ b: Body, dt: Float) {
        // A possessed body never sleeps and never docks while driven.
        if b.id == possessedBodyId {
            if b.asleep { b.wake() }
            b.sleepTimer = 0
            return
        }
        if b.asleep {
            // Wake if the support under the body has disappeared (e.g. the
            // voxel it rests on was fractured or removed).
            var supported = false
            for local in b.surfaceVoxels {
                let below = World.cell(at: b.worldCentre(of: local)) + IV3(0, -1, 0)
                if world.isSolid(at: below) { supported = true; break }
            }
            if !supported { b.wake() }
            return
        }
        let slow = b.velocity.length < 0.09 && b.angularVelocity.length < 0.09
        if slow && b.contactCount > 0 {
            b.sleepTimer += dt
            if b.sleepTimer > 0.8 {
                b.asleep = true
                b.velocity = .zero
                b.angularVelocity = .zero
                tryDock(b)
            }
        } else {
            b.sleepTimer = 0
        }
    }

    /// A sleeping body aligned to the grid merges back into the static world.
    private func tryDock(_ b: Body) {
        if b.orientation.angleToNearestAxisAlignment > 0.06 { return }
        // Snap orientation to the nearest axis-aligned rotation.
        let snapped = snapOrientation(b.orientation)
        var targets: [IV3: (mat: UInt16, comp: Component?, state: VoxelState?)] = [:]
        for (local, mat) in b.voxels {
            let wc = b.position + snapped.rotate(b.comOffset(of: local))
            let cell = World.cell(at: wc)
            let centre = World.centre(of: cell)
            if (wc - centre).length > World.dockTolerance { return }
            if world.get(cell) != 0 { return }
            if targets[cell] != nil { return }
            targets[cell] = (mat, b.components[local], b.states[local])
        }
        for (cell, v) in targets {
            world.set(cell, v.mat)
            if let c = v.comp { worldComponents[cell] = c }
            if let s = v.state { world.states[cell] = s }
        }
        events.log(time: time, kind: .dock, message: "Body settled and merged back into the world (\(targets.count) voxels)")
        removeBody(b)
        supportDirty = true
        supportSeeds += targets.keys.map { $0 }
    }

    private func snapOrientation(_ q: Quat) -> Quat {
        // Round each rotated basis vector to its dominant axis.
        func snapVec(_ v: V3) -> V3 {
            let ax = abs(v.x), ay = abs(v.y), az = abs(v.z)
            if ax >= ay && ax >= az { return V3(v.x >= 0 ? 1 : -1, 0, 0) }
            if ay >= ax && ay >= az { return V3(0, v.y >= 0 ? 1 : -1, 0) }
            return V3(0, 0, v.z >= 0 ? 1 : -1)
        }
        let bx = snapVec(q.rotate(V3(1, 0, 0)))
        var by = snapVec(q.rotate(V3(0, 1, 0)))
        // Ensure orthogonality: by = bz × bx recomputed after bz.
        let bz = bx.cross(by).normalized
        by = bz.cross(bx).normalized
        // Build quaternion from basis matrix (columns bx, by, bz).
        let m00 = bx.x, m01 = by.x, m02 = bz.x
        let m10 = bx.y, m11 = by.y, m12 = bz.y
        let m20 = bx.z, m21 = by.z, m22 = bz.z
        let trace = m00 + m11 + m22
        var out: Quat
        if trace > 0 {
            let s = (trace + 1).squareRoot() * 2
            out = Quat((m21 - m12) / s, (m02 - m20) / s, (m10 - m01) / s, s / 4)
        } else if m00 > m11 && m00 > m22 {
            let s = (1 + m00 - m11 - m22).squareRoot() * 2
            out = Quat(s / 4, (m01 + m10) / s, (m02 + m20) / s, (m21 - m12) / s)
        } else if m11 > m22 {
            let s = (1 + m11 - m00 - m22).squareRoot() * 2
            out = Quat((m01 + m10) / s, s / 4, (m12 + m21) / s, (m02 - m20) / s)
        } else {
            let s = (1 + m22 - m00 - m11).squareRoot() * 2
            out = Quat((m02 + m20) / s, (m12 + m21) / s, s / 4, (m10 - m01) / s)
        }
        return out.normalized
    }
}
