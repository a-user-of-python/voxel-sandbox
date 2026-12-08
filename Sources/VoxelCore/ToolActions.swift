// ToolActions.swift — the tool layer, shared by the app controller and
// the host tests (spec §3 player abilities + the v1.1 tool audit).
//
// In v1.0 the tool logic lived only in the app's GameController, where
// several paths silently did nothing: Drive only handled hits on
// already-dynamic bodies (a stamped car is static world — tapping it
// did nothing at all), and Place ignored body hits entirely. The logic
// now lives here, returns an explicit outcome for every tap, and is
// exercised end-to-end by ToolAuditTests so a dead tool fails CI.

import Foundation

public enum ToolAction {
    case place, remove, paint, replace, inspect, repair, interact, possess
}

/// What a tool tap actually did. The controller turns these into
/// on-screen notices so a tap is never silently swallowed.
public enum ToolOutcome: Equatable {
    case placed
    case removed
    case painted
    case replaced(Int)          // voxels changed
    case inspected
    case repaired
    case interacted(String)     // human-readable result
    case possessed(bodyId: Int)
    case possessNoSeat          // an assembly, but it has no seat
    case possessNothing         // nothing driveable there
    case nothing                // no valid target
}

public enum DetachResult {
    case detached(Body)
    case noAssembly             // plain ground / nothing structural there
    case noSeat                 // an assembly, but it has no seat
}

extension Simulation {

    // MARK: - Possession of static assemblies

    /// True for cells that are part of the original flat ground (so a
    /// possess flood-fill never tries to detach the terrain itself).
    public func isOriginalGroundCell(_ cell: IV3) -> Bool {
        guard cell.y >= 0 && cell.y <= World.groundTopY else { return false }
        guard cell.x >= -World.groundHalf && cell.x < World.groundHalf
                && cell.z >= -World.groundHalf && cell.z < World.groundHalf else { return false }
        guard let key = World.groundMaterialKey(atY: cell.y),
              let id = MaterialDB.id(forKey: key) else { return false }
        return world.get(cell) == id
    }

    /// Detach the connected structural assembly containing `cell` into a
    /// rigid body so it can be driven. The flood never enters original
    /// ground cells, so a car resting on the terrain detaches while the
    /// terrain stays put. Requires a seat somewhere in the assembly.
    /// (Joints crossing the assembly boundary are not preserved by this
    /// path — see PROGRESS.md.)
    public func detachAssembly(containing cell: IV3) -> DetachResult {
        guard isStructural(cell), !isOriginalGroundCell(cell) else { return .noAssembly }
        var visited = Set<IV3>()
        var queue: [IV3] = [cell]
        visited.insert(cell)
        var head = 0
        var hasSeat = false
        while head < queue.count {
            let c = queue[head]; head += 1
            if worldComponents[c]?.kind == .seat { hasSeat = true }
            if visited.count > 20000 { return .noAssembly }
            for d in 0..<6 {
                let n = c + IV3.dirs6[d]
                if visited.contains(n) || !isStructural(n) || isOriginalGroundCell(n) { continue }
                visited.insert(n)
                queue.append(n)
            }
        }
        guard hasSeat else { return .noSeat }
        guard let body = detachComponent(visited) else { return .noAssembly }
        body.wake()
        return .detached(body)
    }

    // MARK: - Replace tool (§3: swap the material of existing voxels)

    /// Flood-replace every voxel connected to the hit voxel that shares
    /// its material. Returns the number replaced (0 = nothing sensible
    /// to do, including "region too large" for the static world).
    @discardableResult
    public func replaceRegion(hit: SimHit, with material: UInt16) -> Int {
        if let body = hit.body, let local = hit.bodyLocal, let old = body.voxels[local] {
            if old == material { return 0 }
            var visited = Set<IV3>()
            var queue: [IV3] = [local]
            visited.insert(local)
            var head = 0
            while head < queue.count {
                let c = queue[head]; head += 1
                for d in 0..<6 {
                    let n = c + IV3.dirs6[d]
                    if visited.contains(n) || body.voxels[n] != old { continue }
                    visited.insert(n)
                    queue.append(n)
                }
            }
            for c in visited { body.voxels[c] = material }
            body.recomputeMassProperties()
            body.meshDirty = true
            return visited.count
        }
        if let cell = hit.worldCell {
            let old = world.get(cell)
            if old == 0 || old == material { return 0 }
            var visited = Set<IV3>()
            var queue: [IV3] = [cell]
            visited.insert(cell)
            var head = 0
            while head < queue.count {
                let c = queue[head]; head += 1
                if visited.count > 20000 { return 0 } // refuse rather than repaint the world
                for d in 0..<6 {
                    let n = c + IV3.dirs6[d]
                    if visited.contains(n) || world.get(n) != old { continue }
                    visited.insert(n)
                    queue.append(n)
                }
            }
            applyEdit(visited.map { (cell: $0, mat: material, comp: worldComponents[$0]) })
            return visited.count
        }
        return 0
    }

    // MARK: - The tools themselves

    public func performTool(_ action: ToolAction, hit: SimHit,
                            material: UInt16, component: Component?) -> ToolOutcome {
        switch action {
        case .place:
            if let body = hit.body, let local = hit.placeBodyLocal {
                body.voxels[local] = material
                if let component {
                    body.components[local] = component
                } else {
                    body.components.removeValue(forKey: local)
                }
                body.recomputeMassProperties()
                body.rebuildSurfaceList()
                body.meshDirty = true
                body.wake()
                return .placed
            }
            if let cell = hit.placeWorldCell {
                if let component {
                    placeComponent(cell: cell, material: material, component: component)
                } else {
                    place(cell: cell, material: material)
                }
                return .placed
            }
            return .nothing

        case .remove:
            if let body = hit.body, let local = hit.bodyLocal {
                body.removeVoxel(local)
                if body.voxels.isEmpty { removeBody(body) } else { splitBodyIfNeeded(body) }
                return .removed
            }
            if let cell = hit.worldCell {
                remove(cell: cell)
                return .removed
            }
            return .nothing

        case .paint:
            if let body = hit.body, let local = hit.bodyLocal {
                body.voxels[local] = material
                body.recomputeMassProperties()
                body.meshDirty = true
                return .painted
            }
            if let cell = hit.worldCell {
                applyEdit([(cell, material, worldComponents[cell])])
                return .painted
            }
            return .nothing

        case .replace:
            let n = replaceRegion(hit: hit, with: material)
            return n > 0 ? .replaced(n) : .nothing

        case .inspect:
            return .inspected

        case .repair:
            repair(cell: hit.worldCell ?? World.cell(at: hit.point))
            return .repaired

        case .interact:
            if let body = hit.body, let local = hit.bodyLocal {
                guard let comp = body.components[local] else {
                    return .interacted("Nothing to use on that voxel — it has no component.")
                }
                interact(body: body, at: local)
                return .interacted(interactMessage(kind: comp.kind, body: body, at: local))
            }
            let cell = hit.worldCell ?? World.cell(at: hit.point)
            guard let comp = worldComponents[cell] else {
                return .interacted("Nothing to use there — place a component first (switch, lamp, weapon…).")
            }
            interact(body: nil, at: cell)
            return .interacted(interactMessage(kind: comp.kind, body: nil, at: cell))

        case .possess:
            if let body = hit.body {
                if body.hasSeat {
                    possessedBodyId = body.id
                    body.wake()
                    return .possessed(bodyId: body.id)
                }
                return .possessNoSeat
            }
            if let cell = hit.worldCell {
                switch detachAssembly(containing: cell) {
                case .detached(let body):
                    possessedBodyId = body.id
                    return .possessed(bodyId: body.id)
                case .noSeat:
                    return .possessNoSeat
                case .noAssembly:
                    return .possessNothing
                }
            }
            return .possessNothing
        }
    }

    private func interactMessage(kind: ComponentKind, body: Body?, at local: IV3) -> String {
        switch kind {
        case .toggleSwitch, .lamp, .thruster, .motor, .propeller:
            let on = body != nil ? (body!.components[local]?.on ?? false)
                                 : (worldComponents[local]?.on ?? false)
            return "\(kind.displayName) \(on ? "on" : "off")"
        case .blaster: return "Blaster fired."
        case .cannon: return "Cannon fired."
        case .blastCharge: return "Charge armed — detonation in under a second."
        default: return "\(kind.displayName) used."
        }
    }

    // MARK: - Assembly composition (inspector, §5)

    /// What a body is made of: material and component counts, largest first.
    public func compositionSummary(of body: Body)
        -> (materials: [(name: String, count: Int)], components: [(name: String, count: Int)]) {
        var mats: [UInt16: Int] = [:]
        for m in body.voxels.values { mats[m, default: 0] += 1 }
        var comps: [ComponentKind: Int] = [:]
        for c in body.components.values { comps[c.kind, default: 0] += 1 }
        return (mats.map { (MaterialDB.def($0.key).name, $0.value) }.sorted { $0.1 > $1.1 },
                comps.map { ($0.key.displayName, $0.value) }.sorted { $0.1 > $1.1 })
    }
}
