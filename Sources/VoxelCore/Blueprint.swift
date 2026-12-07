import Foundation

// MARK: - Blueprints (spec §6: reusable designs, save/load/share)

/// One voxel of a blueprint. materialKey is a MaterialDB key, or one of the
/// placeholders "primary" / "secondary" / "accent" resolved at stamp time.
public struct BlueprintEntry: Codable {
    public var cell: IV3
    public var materialKey: String
    public var component: Component?
    public init(cell: IV3, materialKey: String, component: Component? = nil) {
        self.cell = cell; self.materialKey = materialKey; self.component = component
    }
}

public struct Blueprint: Codable {
    public var name: String
    public var entries: [BlueprintEntry]
    public init(name: String, entries: [BlueprintEntry]) {
        self.name = name; self.entries = entries
    }

    public var size: IV3 {
        var mx = IV3.zero
        for e in entries { mx = IV3(max(mx.x, e.cell.x), max(mx.y, e.cell.y), max(mx.z, e.cell.z)) }
        return mx + IV3(1, 1, 1)
    }
}

extension Simulation {
    /// Capture a region of the static world as a blueprint.
    public func captureBlueprint(name: String, min mn: IV3, max mx: IV3) -> Blueprint {
        var entries: [BlueprintEntry] = []
        for y in mn.y...mx.y { for z in mn.z...mx.z { for x in mn.x...mx.x {
            let cell = IV3(x, y, z)
            let mat = world.get(cell)
            if mat == 0 { continue }
            entries.append(BlueprintEntry(cell: cell - mn,
                                          materialKey: MaterialDB.def(mat).key,
                                          component: worldComponents[cell]))
        }}}
        return Blueprint(name: name, entries: entries)
    }

    /// Stamp a blueprint into the world as one undoable edit.
    public func stamp(_ bp: Blueprint, at origin: IV3, yaw: Int,
                      primary: UInt16, secondary: UInt16, accent: UInt16) {
        func rot(_ c: IV3) -> IV3 {
            switch ((yaw % 4) + 4) % 4 {
            case 1: return IV3(c.z, c.y, -c.x)
            case 2: return IV3(-c.x, c.y, -c.z)
            case 3: return IV3(-c.z, c.y, c.x)
            default: return c
            }
        }
        func rotDir(_ d: Direction) -> Direction {
            let v = rot(IV3(Int(d.vector.x), Int(d.vector.y), Int(d.vector.z)))
            return Direction.closest(to: v.toV3())
        }
        // Dedupe by cell (component entries override plain material entries).
        var byCell: [IV3: BlueprintEntry] = [:]
        for e in bp.entries { byCell[e.cell] = e }
        var changes: [(cell: IV3, mat: UInt16, comp: Component?)] = []
        for e in byCell.values {
            let mat: UInt16
            switch e.materialKey {
            case "primary": mat = primary
            case "secondary": mat = secondary
            case "accent": mat = accent
            default: mat = MaterialDB.id(forKey: e.materialKey) ?? 0
            }
            if mat == 0 { continue }
            var comp = e.component
            if var c = comp { c.facing = rotDir(c.facing); comp = c }
            changes.append((origin + rot(e.cell), mat, comp))
        }
        applyEdit(changes)
    }
}

// MARK: - Prebuilt stamps (spec §6)

public enum Prebuilts {
    private static func box(_ entries: inout [BlueprintEntry], from a: IV3, to b: IV3,
                            key: String, hollow: Bool = false) {
        for y in a.y...b.y { for z in a.z...b.z { for x in a.x...b.x {
            let c = IV3(x, y, z)
            if hollow {
                let inner = x > a.x && x < b.x && y > a.y && y < b.y && z > a.z && z < b.z
                if inner { continue }
            }
            entries.append(BlueprintEntry(cell: c, materialKey: key))
        }}}
    }

    private static func comp(_ kind: ComponentKind, facing: Direction = .posY,
                             power: Float = 1, on: Bool = false, charge: Float = 0) -> Component {
        var c = Component(kind: kind, facing: facing)
        c.power = power; c.on = on; c.charge = charge
        return c
    }

    public static var all: [Blueprint] { [
        wallSection, tower, bridgeSpan, houseFrame, ramp, bunker,
        car, truck, plane, boat, rocket, windmill,
    ] }

    public static var wallSection: Blueprint {
        var e: [BlueprintEntry] = []
        box(&e, from: IV3(0, 0, 0), to: IV3(5, 2, 0), key: "primary")
        return Blueprint(name: "Wall Section", entries: e)
    }

    public static var tower: Blueprint {
        var e: [BlueprintEntry] = []
        box(&e, from: IV3(0, 0, 0), to: IV3(2, 7, 2), key: "primary", hollow: true)
        box(&e, from: IV3(0, 8, 0), to: IV3(2, 8, 2), key: "secondary")
        return Blueprint(name: "Tower", entries: e)
    }

    public static var bridgeSpan: Blueprint {
        var e: [BlueprintEntry] = []
        box(&e, from: IV3(0, 0, 0), to: IV3(9, 0, 2), key: "primary")
        box(&e, from: IV3(0, 1, 0), to: IV3(9, 1, 0), key: "secondary")
        box(&e, from: IV3(0, 1, 2), to: IV3(9, 1, 2), key: "secondary")
        return Blueprint(name: "Bridge Span", entries: e)
    }

    public static var houseFrame: Blueprint {
        var e: [BlueprintEntry] = []
        box(&e, from: IV3(0, 0, 0), to: IV3(6, 0, 4), key: "secondary")       // floor
        box(&e, from: IV3(0, 1, 0), to: IV3(6, 3, 4), key: "primary", hollow: true)
        // Door gap.
        e.removeAll { $0.cell == IV3(3, 1, 0) || $0.cell == IV3(3, 2, 0) }
        box(&e, from: IV3(0, 4, 0), to: IV3(6, 4, 4), key: "accent")          // roof
        return Blueprint(name: "House Frame", entries: e)
    }

    public static var ramp: Blueprint {
        var e: [BlueprintEntry] = []
        for i in 0..<5 { box(&e, from: IV3(i, 0, 0), to: IV3(i, i, 2), key: "primary") }
        return Blueprint(name: "Ramp", entries: e)
    }

    public static var bunker: Blueprint {
        var e: [BlueprintEntry] = []
        box(&e, from: IV3(0, 0, 0), to: IV3(5, 3, 4), key: "primary", hollow: true)
        box(&e, from: IV3(0, 4, 0), to: IV3(5, 4, 4), key: "primary")
        e.removeAll { $0.cell == IV3(2, 1, 0) || $0.cell == IV3(3, 1, 0) }
        return Blueprint(name: "Bunker", entries: e)
    }

    /// A drivable car: chassis, cabin, 4 wheels, motor, battery, seat, lamp.
    /// Forward is +Z; motor drives when any wheel touches ground.
    public static var car: Blueprint {
        var e: [BlueprintEntry] = []
        box(&e, from: IV3(0, 1, 0), to: IV3(2, 1, 4), key: "primary")          // chassis
        box(&e, from: IV3(0, 2, 1), to: IV3(2, 2, 2), key: "secondary")        // cabin
        for (x, z) in [(0, 0), (2, 0), (0, 4), (2, 4)] {
            e.append(BlueprintEntry(cell: IV3(x, 0, z), materialKey: "accent",
                                    component: comp(.wheel, facing: .posX, power: 1)))
        }
        e.append(BlueprintEntry(cell: IV3(1, 1, 4), materialKey: "secondary",
                                component: comp(.motor, facing: .posZ, power: 2200, on: true)))
        e.append(BlueprintEntry(cell: IV3(1, 1, 0), materialKey: "secondary",
                                component: comp(.battery, power: 3000, charge: 100)))
        e.append(BlueprintEntry(cell: IV3(1, 2, 1), materialKey: "accent",
                                component: comp(.seat)))
        e.append(BlueprintEntry(cell: IV3(1, 1, 3), materialKey: "secondary",
                                component: comp(.toggleSwitch, on: true)))
        return Blueprint(name: "Car", entries: e)
    }

    public static var truck: Blueprint {
        var e: [BlueprintEntry] = []
        box(&e, from: IV3(0, 1, 0), to: IV3(2, 1, 7), key: "primary")
        box(&e, from: IV3(0, 2, 6), to: IV3(2, 3, 7), key: "secondary")        // cab
        box(&e, from: IV3(0, 2, 0), to: IV3(2, 2, 5), key: "accent")           // bed walls base
        for (x, z) in [(0, 0), (2, 0), (0, 3), (2, 3), (0, 7), (2, 7)] {
            e.append(BlueprintEntry(cell: IV3(x, 0, z), materialKey: "accent",
                                    component: comp(.wheel, facing: .posX, power: 1)))
        }
        e.append(BlueprintEntry(cell: IV3(1, 1, 7), materialKey: "secondary",
                                component: comp(.motor, facing: .posZ, power: 3800, on: true)))
        e.append(BlueprintEntry(cell: IV3(1, 1, 1), materialKey: "secondary",
                                component: comp(.battery, power: 5000, charge: 160)))
        e.append(BlueprintEntry(cell: IV3(1, 2, 6), materialKey: "accent",
                                component: comp(.seat)))
        return Blueprint(name: "Truck", entries: e)
    }

    /// A simple aircraft: fuselage, wings with control surfaces, propeller,
    /// tail, seat, battery. Forward is +Z; propeller thrust faces +Z.
    public static var plane: Blueprint {
        var e: [BlueprintEntry] = []
        box(&e, from: IV3(2, 1, 0), to: IV3(2, 1, 6), key: "primary")          // fuselage
        box(&e, from: IV3(0, 1, 3), to: IV3(4, 1, 3), key: "secondary")        // main wing row
        for x in [0, 1, 3, 4] {
            e.append(BlueprintEntry(cell: IV3(x, 1, 3), materialKey: "secondary",
                                    component: comp(.wing, facing: .posY, power: 1)))
        }
        for x in [0, 4] {
            e.append(BlueprintEntry(cell: IV3(x, 1, 4), materialKey: "accent",
                                    component: comp(.controlSurface, facing: .posY, power: 40)))
        }
        box(&e, from: IV3(1, 1, 0), to: IV3(3, 1, 0), key: "secondary")        // tail wing
        e.append(BlueprintEntry(cell: IV3(2, 2, 0), materialKey: "secondary")) // tail fin
        e.append(BlueprintEntry(cell: IV3(2, 1, 7), materialKey: "accent",
                                component: comp(.propeller, facing: .posZ, power: 5200, on: true)))
        e.append(BlueprintEntry(cell: IV3(2, 1, 2), materialKey: "secondary",
                                component: comp(.battery, power: 6000, charge: 200)))
        e.append(BlueprintEntry(cell: IV3(2, 2, 4), materialKey: "accent",
                                component: comp(.seat)))
        e.append(BlueprintEntry(cell: IV3(2, 1, 5), materialKey: "secondary",
                                component: comp(.toggleSwitch, on: true)))
        return Blueprint(name: "Plane", entries: e)
    }

    public static var boat: Blueprint {
        var e: [BlueprintEntry] = []
        box(&e, from: IV3(0, 0, 0), to: IV3(3, 0, 6), key: "primary")          // hull floor
        box(&e, from: IV3(0, 1, 0), to: IV3(0, 1, 6), key: "primary")
        box(&e, from: IV3(3, 1, 0), to: IV3(3, 1, 6), key: "primary")
        box(&e, from: IV3(0, 1, 0), to: IV3(3, 1, 0), key: "primary")
        box(&e, from: IV3(0, 1, 6), to: IV3(3, 1, 6), key: "primary")
        e.append(BlueprintEntry(cell: IV3(1, 1, 3), materialKey: "accent",
                                component: comp(.seat)))
        e.append(BlueprintEntry(cell: IV3(1, 1, 1), materialKey: "secondary",
                                component: comp(.battery, power: 2500, charge: 90)))
        e.append(BlueprintEntry(cell: IV3(2, 1, 0), materialKey: "secondary",
                                component: comp(.propeller, facing: .negZ, power: 2600, on: true)))
        return Blueprint(name: "Boat", entries: e)
    }

    public static var rocket: Blueprint {
        var e: [BlueprintEntry] = []
        box(&e, from: IV3(1, 1, 1), to: IV3(1, 6, 1), key: "primary")          // body
        e.append(BlueprintEntry(cell: IV3(1, 7, 1), materialKey: "accent"))    // nose
        for (x, z) in [(0, 1), (2, 1), (1, 0), (1, 2)] {
            e.append(BlueprintEntry(cell: IV3(x, 1, z), materialKey: "secondary",
                                    component: comp(.wing, facing: .posY, power: 1)))
        }
        e.append(BlueprintEntry(cell: IV3(1, 0, 1), materialKey: "accent",
                                component: comp(.thruster, facing: .posY, power: 9000, on: true)))
        e.append(BlueprintEntry(cell: IV3(1, 3, 1), materialKey: "secondary",
                                component: comp(.battery, power: 4000, charge: 120)))
        e.append(BlueprintEntry(cell: IV3(1, 5, 1), materialKey: "accent",
                                component: comp(.seat)))
        return Blueprint(name: "Rocket", entries: e)
    }

    public static var windmill: Blueprint {
        var e: [BlueprintEntry] = []
        box(&e, from: IV3(0, 0, 0), to: IV3(0, 5, 0), key: "primary")
        e.append(BlueprintEntry(cell: IV3(0, 6, 1), materialKey: "secondary",
                                component: comp(.propeller, facing: .posZ, power: 1500)))
        e.append(BlueprintEntry(cell: IV3(0, 0, 1), materialKey: "secondary",
                                component: comp(.battery, power: 1500, charge: 50)))
        e.append(BlueprintEntry(cell: IV3(0, 3, 1), materialKey: "accent",
                                component: comp(.lamp, on: true)))
        return Blueprint(name: "Windmill", entries: e)
    }
}
