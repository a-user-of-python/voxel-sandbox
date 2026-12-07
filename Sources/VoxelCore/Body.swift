// Body.swift — a rigid body made of voxels (spec §8 layer 1).
//
// Bodies are connected voxel clusters that lost their support (or were
// spawned by fracture). Local voxel coordinates are integer offsets from
// the body's local origin; `position` is the world-space position of the
// centre of mass, and voxel world positions are derived through
// centreOfMassLocal. Inertia uses the diagonal of the true inertia tensor
// in the body frame (documented approximation).

import Foundation

public final class Body: Identifiable {
    public let id: Int
    /// World cell that local voxel (0,0,0) occupied when this body detached.
    /// Local coords are worldCell - originCell at detachment time; used to
    /// resolve joint anchors during support rechecks.
    public var originCell: IV3 = .zero
    public var voxels: [IV3: UInt16] = [:]
    public var components: [IV3: Component] = [:]
    public var states: [IV3: VoxelState] = [:]

    /// World position of the centre of mass.
    public var position: V3
    public var orientation: Quat = .identity
    public var velocity: V3 = .zero
    public var angularVelocity: V3 = .zero

    public private(set) var mass: Float = 0
    /// Centre of mass in local voxel-centre coordinates (metres, body frame).
    public private(set) var centreOfMassLocal: V3 = .zero
    /// Diagonal inertia (kg·m²) and its inverse, in the body frame.
    public private(set) var inertia: V3 = V3(1, 1, 1)
    public private(set) var inverseInertia: V3 = V3(1, 1, 1)

    public var asleep = false
    public var sleepTimer: Float = 0
    /// Number of world contacts found in the most recent physics step.
    public var contactCount: Int = 0
    /// True while any contact is with a wheel voxel (vehicle logic).
    public var wheelContact: Bool = false
    public var control = ControlInput()
    public var meshDirty = true
    /// Cached surface voxels (voxels with at least one exposed face).
    public private(set) var surfaceVoxels: [IV3] = []
    /// Electric power factor computed for this body (0...1) by ElectricSystem.
    public var powerFactor: Float = 0
    /// True if the body contains a seat someone could possess.
    public var hasSeat: Bool { components.values.contains { $0.kind == .seat } }

    public init(id: Int, voxels: [IV3: UInt16], components: [IV3: Component] = [:],
                states: [IV3: VoxelState] = [:], position: V3) {
        self.id = id
        self.voxels = voxels
        self.components = components
        self.states = states
        self.position = position
        recomputeMassProperties()
        rebuildSurfaceList()
    }

    // MARK: - Geometry
    /// Local centre (metres) of a voxel, before COM offset.
    public static func localCentre(of voxel: IV3) -> V3 {
        V3((Float(voxel.x) + 0.5) * World.voxelSize,
           (Float(voxel.y) + 0.5) * World.voxelSize,
           (Float(voxel.z) + 0.5) * World.voxelSize)
    }
    /// Offset of a voxel centre from the centre of mass, in the body frame.
    public func comOffset(of voxel: IV3) -> V3 { Body.localCentre(of: voxel) - centreOfMassLocal }
    /// World-space centre of a voxel.
    public func worldCentre(of voxel: IV3) -> V3 {
        position + orientation.rotate(comOffset(of: voxel))
    }
    /// Convert a world point into the body's local frame (metres, COM-relative).
    public func toLocal(_ worldPoint: V3) -> V3 {
        orientation.conjugate.rotate(worldPoint - position)
    }
    /// Local voxel cell (integer coords) containing a COM-relative local point.
    public func localCell(atLocalPoint p: V3) -> IV3 {
        let q = p + centreOfMassLocal
        return IV3(Int(floor(q.x / World.voxelSize)),
                   Int(floor(q.y / World.voxelSize)),
                   Int(floor(q.z / World.voxelSize)))
    }
    public func velocityAt(point worldPoint: V3) -> V3 {
        velocity + angularVelocity.cross(worldPoint - position)
    }
    /// World axis-aligned bounding box.
    public var worldAABB: (min: V3, max: V3) {
        var lo = V3(Float.greatestFiniteMagnitude, Float.greatestFiniteMagnitude, Float.greatestFiniteMagnitude)
        var hi = -lo
        for v in voxels.keys {
            let c = worldCentre(of: v)
            let h = World.voxelSize * 0.5
            lo = V3(min(lo.x, c.x - h), min(lo.y, c.y - h), min(lo.z, c.z - h))
            hi = V3(max(hi.x, c.x + h), max(hi.y, c.y + h), max(hi.z, c.z + h))
        }
        if voxels.isEmpty { return (position, position) }
        return (lo, hi)
    }

    // MARK: - Mass properties
    public func recomputeMassProperties() {
        var m: Float = 0
        var com = V3.zero
        for (cell, mat) in voxels {
            let vm = MaterialDB.def(mat).voxelMass
            m += vm
            com += Body.localCentre(of: cell) * vm
        }
        mass = m
        centreOfMassLocal = m > 0 ? com / m : .zero
        // Diagonal of the inertia tensor about the COM (solid-cube terms included).
        var ix: Float = 0, iy: Float = 0, iz: Float = 0
        let s = World.voxelSize
        for (cell, mat) in voxels {
            let vm = MaterialDB.def(mat).voxelMass
            let d = Body.localCentre(of: cell) - centreOfMassLocal
            let selfI = vm * s * s / 6
            ix += vm * (d.y * d.y + d.z * d.z) + selfI
            iy += vm * (d.x * d.x + d.z * d.z) + selfI
            iz += vm * (d.x * d.x + d.y * d.y) + selfI
        }
        inertia = V3(max(ix, 0.01), max(iy, 0.01), max(iz, 0.01))
        inverseInertia = V3(1 / inertia.x, 1 / inertia.y, 1 / inertia.z)
    }

    public func rebuildSurfaceList() {
        var out: [IV3] = []
        out.reserveCapacity(voxels.count)
        for cell in voxels.keys {
            for d in 0..<6 where voxels[cell + IV3.dirs6[d]] == nil {
                out.append(cell)
                break
            }
        }
        surfaceVoxels = out
    }

    // MARK: - Dynamics helpers
    /// Apply an impulse at a world point.
    public func applyImpulse(_ impulse: V3, at worldPoint: V3) {
        if asleep && impulse.lengthSquared > 0 { wake() }
        velocity += impulse / max(mass, 0.001)
        let r = worldPoint - position
        let torqueImpulse = r.cross(impulse)
        // World-frame inverse inertia via rotation of the diagonal tensor.
        let local = orientation.conjugate.rotate(torqueImpulse)
        let localDelta = V3(local.x * inverseInertia.x, local.y * inverseInertia.y, local.z * inverseInertia.z)
        angularVelocity += orientation.rotate(localDelta)
    }
    public func applyForce(_ force: V3, at worldPoint: V3, dt: Float) {
        applyImpulse(force * dt, at: worldPoint)
    }
    public func wake() { asleep = false; sleepTimer = 0 }

    public func state(atLocal cell: IV3) -> VoxelState { states[cell] ?? VoxelState() }
    public func setState(atLocal cell: IV3, _ s: VoxelState) {
        if s.isDefault { states.removeValue(forKey: cell) } else { states[cell] = s }
    }
    public func temperature(atLocal cell: IV3) -> Float { states[cell]?.temperature ?? World.ambientTemperature }

    /// Remove a voxel (fracture). Returns false if the body became empty.
    @discardableResult
    public func removeVoxel(_ cell: IV3) -> Bool {
        voxels.removeValue(forKey: cell)
        components.removeValue(forKey: cell)
        states.removeValue(forKey: cell)
        meshDirty = true
        if voxels.isEmpty { return false }
        recomputeMassProperties()
        rebuildSurfaceList()
        return true
    }
}
