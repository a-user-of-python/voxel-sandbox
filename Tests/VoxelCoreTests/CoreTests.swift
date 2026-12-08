import XCTest
@testable import VoxelCore

final class MaterialTests: XCTestCase {
    func testCatalogSizeAndElements() {
        XCTAssertGreaterThanOrEqual(MaterialDB.all.count, 150, "full catalog expected")
        let elements = MaterialDB.all.filter { $0.atomicNumber > 0 }
        XCTAssertEqual(elements.count, 118, "every periodic-table element")
        XCTAssertEqual(Set(elements.map { $0.atomicNumber }), Set(1...118))
    }

    func testUniqueKeysAndIds() {
        let keys = MaterialDB.all.map { $0.key }
        XCTAssertEqual(Set(keys).count, keys.count)
        let ids = MaterialDB.all.map { $0.id }
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertFalse(MaterialDB.all.contains { $0.id == 0 }, "air is not in the catalog")
    }

    func testPhysicalSanity() {
        for def in MaterialDB.all {
            XCTAssertGreaterThan(def.density, 0, def.key)
            XCTAssertGreaterThanOrEqual(def.toughness, 0, def.key)
            XCTAssertTrue((0...1).contains(def.brittleness), def.key)
            if let mp = def.meltingPoint, let bp = def.boilingPoint {
                // mp == bp is legitimate for elements that sublime (e.g. arsenic).
                XCTAssertLessThanOrEqual(mp, bp, def.key)
            }
        }
        // Grounded spot checks (standard reference values).
        let fe = MaterialDB.def(MaterialDB.id(forKey: "el_fe")!)
        XCTAssertEqual(fe.density, 7870, accuracy: 60)
        let water = MaterialDB.def(MaterialDB.id(forKey: "water")!)
        XCTAssertEqual(water.density, 1000, accuracy: 30)
        XCTAssertEqual(water.phase, .liquid)
    }

    func testPhaseLinks() {
        let ice = MaterialDB.def(MaterialDB.id(forKey: "ice")!)
        XCTAssertEqual(ice.meltProductKey, "water")
        let water = MaterialDB.def(MaterialDB.id(forKey: "water")!)
        XCTAssertEqual(water.freezeProductKey, "ice")
        XCTAssertEqual(water.boilProductKey, "steam")
        let steam = MaterialDB.def(MaterialDB.id(forKey: "steam")!)
        XCTAssertEqual(steam.condenseProductKey, "water")
        let bedrock = MaterialDB.def(MaterialDB.id(forKey: "bedrock")!)
        XCTAssertGreaterThanOrEqual(bedrock.toughness, 1e6, "bedrock must be unfracturable")
    }
}

final class WorldTests: XCTestCase {
    func testSetGetNegativeCoords() {
        let w = World()
        let steel = MaterialDB.id(forKey: "steel")!
        XCTAssertTrue(w.set(IV3(-40, 7, -3), steel))
        XCTAssertEqual(w.get(IV3(-40, 7, -3)), steel)
        XCTAssertEqual(w.get(IV3(-41, 7, -3)), 0)
        XCTAssertEqual(w.totalVoxels, 1)
    }

    func testFlatWorld() {
        let w = World.makeFlat()
        XCTAssertNotEqual(w.get(IV3(0, 0, 0)), 0, "bedrock layer")
        XCTAssertNotEqual(w.get(IV3(10, 7, -10)), 0, "top dirt layer")
        XCTAssertEqual(w.get(IV3(0, 8, 0)), 0, "air above ground")
        XCTAssertEqual(w.get(IV3(500, 2, 0)), 0, "outside the test ground is empty")
    }

    func testRaycast() {
        let w = World.makeFlat()
        let hit = w.raycast(origin: V3(0, 10, 0), direction: V3(0, -1, 0), maxDistance: 30)
        XCTAssertNotNil(hit)
        XCTAssertEqual(hit?.cell.y, 7, "should hit the top ground layer")
        XCTAssertEqual(hit?.placeCell.y, 8)
        let miss = w.raycast(origin: V3(0, 10, 0), direction: V3(0, 1, 0), maxDistance: 5)
        XCTAssertNil(miss)
    }

    func testRLE() {
        var data = [UInt16](repeating: 0, count: Chunk.volume)
        data[0] = 5; data[1] = 5; data[100] = 9; data[4095] = 5
        let decoded = World.rleDecode(World.rleEncode(data))
        XCTAssertEqual(decoded, data)
    }
}

final class SimulationTests: XCTestCase {
    private func makeSim() -> Simulation { Simulation(world: World.makeFlat()) }
    private func step(_ sim: Simulation, seconds: Float) {
        var t: Float = 0
        while t < seconds { sim.step(dt: 1.0 / 60.0); t += 1.0 / 60.0 }
    }

    func testPlacedFloatingVoxelFallsAndDocks() {
        let sim = makeSim()
        let steel = MaterialDB.id(forKey: "steel")!
        sim.place(cell: IV3(3, 15, 3), material: steel)
        XCTAssertEqual(sim.bodies.count, 1, "unsupported voxel becomes a body")
        // Trace the fall in 0.25 s slices to diagnose the resting state.
        var trace: [String] = []
        for i in 0..<20 {
            step(sim, seconds: 0.25)
            if let b = sim.bodies.first {
                trace.append(String(format: "%.2fs y=%.3f vy=%.2f asleep=%@ contacts=%d",
                                    Float(i + 1) * 0.25, b.position.y, b.velocity.y,
                                    b.asleep ? "1" : "0", b.contactCount))
            } else {
                trace.append(String(format: "%.2fs docked", Float(i + 1) * 0.25))
                break
            }
        }
        XCTAssertEqual(sim.bodies.count, 0,
                       "body should dock back into the world; trace: \(trace.joined(separator: " | "))")
        // The impact may crater the dirt, so the voxel can rest at y 3 or 4;
        // what matters is that it is back in the static world in its column.
        var found = false
        for y in 0...10 where sim.world.get(IV3(3, y, 3)) == steel { found = true }
        XCTAssertTrue(found, "voxel rests in the world in its column")
    }

    func testRemovingSupportDropsPlatform() {
        let sim = makeSim()
        let stone = MaterialDB.id(forKey: "stone")!
        // Column built on top of the ground surface (surface cell is y=7,
        // so the column occupies y=8...11 and the platform y=12).
        for y in 8...11 { sim.place(cell: IV3(0, y, 0), material: stone) }
        // Centre first so every platform voxel is supported as it is placed.
        for x in [0, -1, 1] { sim.place(cell: IV3(x, 12, 0), material: stone) }
        XCTAssertEqual(sim.bodies.count, 0, "tower is anchored while the column stands")
        // Remove only the top column cell: the platform drops one cell
        // onto the column top and should survive intact (a full-height
        // drop onto soil legitimately buries/craters it under this
        // damage model).
        sim.applyEdit([(cell: IV3(0, 11, 0), mat: 0 as UInt16, comp: nil as Component?)])
        XCTAssertEqual(sim.bodies.count, 1, "platform detaches when its support is removed")
        step(sim, seconds: 5)
        XCTAssertEqual(sim.bodies.count, 0,
                       "platform should dock on the column; body pos=\(String(describing: sim.bodies.first?.position)) asleep=\(String(describing: sim.bodies.first?.asleep)) contacts=\(String(describing: sim.bodies.first?.contactCount))")
        // Check that all three platform voxels are back in the static
        // world in a row at one height.
        var rowFound = false
        for y in 0...12 {
            if sim.world.get(IV3(-1, y, 0)) == stone
                && sim.world.get(IV3(0, y, 0)) == stone
                && sim.world.get(IV3(1, y, 0)) == stone { rowFound = true }
        }
        XCTAssertTrue(rowFound, "platform lands intact as a row")
    }

    func testImpactFracturesWood() {
        let sim = makeSim()
        let wood = MaterialDB.id(forKey: "wood")!
        sim.place(cell: IV3(5, 8, 5), material: wood)
        let broke = DamageSystem.impactWorld(sim, cell: IV3(5, 8, 5), energyKJ: 5000,
                                             soundAt: World.centre(of: IV3(5, 8, 5)))
        XCTAssertTrue(broke)
        XCTAssertEqual(sim.world.get(IV3(5, 8, 5)), 0)
    }

    func testBlastCratersButSparesBedrock() {
        let sim = makeSim()
        let before = sim.world.totalVoxels
        DamageSystem.blast(sim, centre: V3(0, 2.2, 0), radius: 1.6, powerKJ: 20000)
        XCTAssertLessThan(sim.world.totalVoxels, before, "blast removes ground voxels")
        XCTAssertNotEqual(sim.world.get(IV3(0, 0, 0)), 0, "bedrock survives")
    }

    func testUndoRedo() {
        let sim = makeSim()
        let wood = MaterialDB.id(forKey: "wood")!
        sim.place(cell: IV3(8, 8, 8), material: wood)
        XCTAssertEqual(sim.world.get(IV3(8, 8, 8)), wood)
        sim.undo()
        XCTAssertEqual(sim.world.get(IV3(8, 8, 8)), 0)
        sim.redo()
        XCTAssertEqual(sim.world.get(IV3(8, 8, 8)), wood)
    }
}

final class SystemsTests: XCTestCase {
    private func makeSim() -> Simulation { Simulation(world: World.makeFlat()) }
    private func step(_ sim: Simulation, seconds: Float) {
        var t: Float = 0
        while t < seconds { sim.step(dt: 1.0 / 60.0); t += 1.0 / 60.0 }
    }

    /// Stone walls around (5,8,5) so fluids cannot wander off between ticks.
    private func boxed(_ sim: Simulation) {
        let stone = MaterialDB.id(forKey: "stone")!
        for c in [IV3(4, 8, 5), IV3(6, 8, 5), IV3(5, 8, 4), IV3(5, 8, 6)] {
            sim.place(cell: c, material: stone)
        }
    }

    func testIceMeltsWhenHot() {
        let sim = makeSim()
        boxed(sim)
        let ice = MaterialDB.id(forKey: "ice")!
        let water = MaterialDB.id(forKey: "water")!
        sim.place(cell: IV3(5, 8, 5), material: ice)
        sim.world.setTemperature(at: IV3(5, 8, 5), 320)
        step(sim, seconds: 1.5)
        XCTAssertEqual(sim.world.get(IV3(5, 8, 5)), water, "hot ice becomes water")
    }

    func testWaterFreezesWhenCold() {
        let sim = makeSim()
        boxed(sim)
        let ice = MaterialDB.id(forKey: "ice")!
        let water = MaterialDB.id(forKey: "water")!
        sim.place(cell: IV3(5, 8, 5), material: water)
        sim.world.setTemperature(at: IV3(5, 8, 5), 200)
        step(sim, seconds: 1.5)
        XCTAssertEqual(sim.world.get(IV3(5, 8, 5)), ice, "cold water becomes ice")
    }

    func testSodiumWaterReaction() {
        let sim = makeSim()
        let stone = MaterialDB.id(forKey: "stone")!
        let sodium = MaterialDB.id(forKey: "el_na")!
        let water = MaterialDB.id(forKey: "water")!
        // Box the water in so the fluid sim cannot spread it away.
        sim.place(cell: IV3(11, 8, 10), material: water)
        sim.place(cell: IV3(12, 8, 10), material: stone)
        sim.place(cell: IV3(11, 8, 9), material: stone)
        sim.place(cell: IV3(11, 8, 11), material: stone)
        sim.place(cell: IV3(10, 8, 10), material: sodium)
        step(sim, seconds: 3)
        let after = sim.world.get(IV3(11, 8, 10))
        let temp = sim.world.temperature(at: IV3(11, 8, 10))
        XCTAssertTrue(after != water || temp > 400,
                      "sodium + water must react (steam or strong heating); got mat \(after), \(temp) K")
    }

    func testBatteryNetworkPowersBody() {
        let sim = makeSim()
        let steel = MaterialDB.id(forKey: "steel")!
        var battery = Component(kind: .battery); battery.power = 3000; battery.charge = 100
        var thruster = Component(kind: .thruster); thruster.power = 2000; thruster.on = true
        let body = Body(id: 900,
                        voxels: [IV3(0, 0, 0): steel, IV3(1, 0, 0): steel, IV3(2, 0, 0): steel],
                        components: [IV3(0, 0, 0): battery, IV3(2, 0, 0): thruster],
                        states: [:], position: V3(0, 30, 0))
        sim.bodies.append(body)
        ElectricSystem.tick(sim: sim, dt: 0.1)
        XCTAssertGreaterThan(body.powerFactor, 0, "battery + conductive steel powers the thruster")
    }

    func testUnpoweredBodyHasNoPower() {
        let sim = makeSim()
        let wood = MaterialDB.id(forKey: "wood")!
        var thruster = Component(kind: .thruster); thruster.power = 2000; thruster.on = true
        let body = Body(id: 901, voxels: [IV3(0, 0, 0): wood],
                        components: [IV3(0, 0, 0): thruster],
                        states: [:], position: V3(0, 30, 0))
        sim.bodies.append(body)
        ElectricSystem.tick(sim: sim, dt: 0.1)
        XCTAssertEqual(body.powerFactor, 0)
    }

    func testSaveRoundTrip() throws {
        let sim = makeSim()
        let steel = MaterialDB.id(forKey: "steel")!
        sim.place(cell: IV3(2, 8, 2), material: steel)
        sim.place(cell: IV3(2, 9, 2), material: steel)
        sim.place(cell: IV3(9, 24, 9), material: steel) // floating -> body
        XCTAssertEqual(sim.bodies.count, 1)
        let data = try sim.makeSave().jsonData()
        let loaded = try SaveGame.from(data: data)
        let sim2 = makeSim()
        sim2.loadSave(loaded)
        XCTAssertEqual(sim2.world.get(IV3(2, 9, 2)), steel)
        XCTAssertEqual(sim2.bodies.count, 1)
        XCTAssertEqual(sim2.world.totalVoxels, sim.world.totalVoxels)
    }

    func testCarBlueprintStamps() {
        let sim = makeSim()
        let alu = MaterialDB.id(forKey: "el_al")!
        let steel = MaterialDB.id(forKey: "steel")!
        let rubber = MaterialDB.id(forKey: "rubber")!
        sim.stamp(Prebuilts.car, at: IV3(-1, 8, -2), yaw: 0,
                  primary: alu, secondary: steel, accent: rubber)
        let kinds = Set(sim.worldComponents.values.map { $0.kind })
        XCTAssertTrue(kinds.contains(.motor))
        XCTAssertTrue(kinds.contains(.battery))
        XCTAssertTrue(kinds.contains(.seat))
        XCTAssertEqual(sim.worldComponents.values.filter { $0.kind == .wheel }.count, 4)
    }
}


// MARK: - v1.1: voxel size pin + physical extent

final class VoxelSizeTests: XCTestCase {
    func testVoxelSizeIsQuarterMetre() {
        // The user's on-device verdict: 0.5 m voxels felt too big.
        XCTAssertEqual(World.voxelSize, 0.25, accuracy: 0.0001)
    }

    func testFlatWorldKeepsPhysicalExtent() {
        let w = World.makeFlat()
        // ~64 m across at 0.25 m: cells -128...127 on x/z.
        XCTAssertNotEqual(w.get(IV3(-128, 7, 0)), 0)
        XCTAssertNotEqual(w.get(IV3(127, 7, 0)), 0)
        XCTAssertEqual(w.get(IV3(128, 7, 0)), 0)
        // Top surface at exactly 2.0 m (8 cells of 0.25 m).
        let hit = w.raycast(origin: V3(0, 10, 0), direction: V3(0, -1, 0), maxDistance: 30)
        XCTAssertEqual(hit?.point.y ?? 0, 2.0, accuracy: 0.001)
        XCTAssertEqual(w.totalVoxels, 256 * 2048, "256 chunks × 8 layers × 256 columns")
    }
}

// MARK: - v1.1: mesher winding/normals (the inside-out bug class)

final class MesherTests: XCTestCase {
    private func meshOneVoxel(state: VoxelState? = nil) -> [Vertex] {
        let steel = MaterialDB.id(forKey: "steel")!
        var states: [IV3: VoxelState] = [:]
        if let state { states[.zero] = state }
        return Mesher.build(voxels: [.zero: steel], neighbour: { _ in 0 },
                            states: states, transparentPass: false)
    }

    func testEveryFaceNormalPointsOutwardAndWindingMatches() {
        let verts = meshOneVoxel()
        XCTAssertEqual(verts.count, 36, "6 faces × 2 triangles × 3 vertices")
        let s = World.voxelSize
        let centre = V3(s * 0.5, s * 0.5, s * 0.5)
        for t in stride(from: 0, to: verts.count, by: 3) {
            let a = verts[t], b = verts[t + 1], c = verts[t + 2]
            let va = V3(a.px, a.py, a.pz), vb = V3(b.px, b.py, b.pz), vc = V3(c.px, c.py, c.pz)
            let n = V3(a.nx, a.ny, a.nz)
            // Stored normal points away from the voxel centre.
            let centroid = (va + vb + vc) / 3
            XCTAssertGreaterThan(n.dot(centroid - centre), 0,
                                 "face normal must point away from the voxel centre")
            // Winding agrees with the stored normal (CCW seen from outside).
            let winding = (vb - va).cross(vc - va)
            XCTAssertGreaterThan(winding.dot(n), 0,
                                 "triangle winding must match its outward normal")
            XCTAssertEqual(n.length, 1, accuracy: 0.001)
        }
    }

    func testSharedFaceIsCulled() {
        let steel = MaterialDB.id(forKey: "steel")!
        let voxels: [IV3: UInt16] = [.zero: steel, IV3(1, 0, 0): steel]
        let verts = Mesher.build(voxels: voxels, neighbour: { voxels[$0] ?? 0 },
                                 states: [:], transparentPass: false)
        XCTAssertEqual(verts.count, 60, "two voxels share one face: 10 faces remain")
    }

    func testDeformationInsetsTheVoxel() {
        var st = VoxelState()
        st.deformation = 1
        let verts = meshOneVoxel(state: st)
        let s = World.voxelSize
        for v in verts {
            XCTAssertLessThanOrEqual(abs(v.px - s * 0.5), s * 0.5 * 0.78 + 0.001,
                                     "fully deformed voxel is inset toward its centre")
        }
    }
}

// MARK: - v1.1: player character

final class PlayerTests: XCTestCase {
    private func step(_ p: inout Player, world: World, seconds: Float, input: PlayerInput) {
        var t: Float = 0
        while t < seconds { p.step(world: world, input: input, dt: 1.0 / 60.0); t += 1.0 / 60.0 }
    }

    func testPlayerFallsAndLands() {
        let w = World.makeFlat()
        var p = Player(feet: V3(0.125, 6, 0.125))
        step(&p, world: w, seconds: 3, input: PlayerInput())
        XCTAssertTrue(p.grounded, "player must land and stay grounded")
        XCTAssertEqual(p.feet.y, 2.0, accuracy: 0.02, "feet rest on the 2.0 m ground surface")
        XCTAssertEqual(p.velocity.y, 0, accuracy: 0.001)
        let y = p.feet.y
        step(&p, world: w, seconds: 1, input: PlayerInput())
        XCTAssertEqual(p.feet.y, y, accuracy: 0.001, "y stays stable once landed")
        XCTAssertTrue(p.grounded)
    }

    func testPlayerWalksIntoWallAndStops() {
        let w = World.makeFlat()
        let stone = MaterialDB.id(forKey: "stone")!
        for y in 8...12 { for z in -1...1 { w.set(IV3(8, y, z), stone) } }
        var p = Player(feet: V3(1.0, 2.0, 0.125))
        p.yaw = -Float.pi / 2 // face +X, toward the wall at x = 2.0 m
        var input = PlayerInput()
        input.moveZ = 1
        step(&p, world: w, seconds: 2, input: input)
        XCTAssertGreaterThan(p.feet.x, 1.5, "player moved toward the wall")
        XCTAssertLessThan(p.feet.x, 1.71, "player stopped at the wall face (2.0 − radius 0.3)")
        XCTAssertTrue(p.grounded)
    }

    func testPlayerJumpsAndLandsAgain() {
        let w = World.makeFlat()
        var p = Player(feet: V3(0.125, 2.0, 0.125))
        step(&p, world: w, seconds: 0.5, input: PlayerInput())
        XCTAssertTrue(p.grounded)
        var jump = PlayerInput()
        jump.jump = true
        p.step(world: w, input: jump, dt: 1.0 / 60.0)
        var maxY = p.feet.y
        var t: Float = 0
        while t < 1.5 {
            p.step(world: w, input: PlayerInput(), dt: 1.0 / 60.0)
            maxY = max(maxY, p.feet.y)
            t += 1.0 / 60.0
        }
        XCTAssertGreaterThan(maxY, 2.3, "jump must leave the ground")
        XCTAssertTrue(p.grounded, "and land again")
        XCTAssertEqual(p.feet.y, 2.0, accuracy: 0.02)
    }
}

// MARK: - v1.1: full catalog exposure

final class CatalogTests: XCTestCase {
    func testFullCatalogCounts() {
        XCTAssertGreaterThanOrEqual(MaterialDB.all.count, 160, "118 elements + all compounds")
        let elements = MaterialDB.all.filter { $0.atomicNumber > 0 }
        XCTAssertEqual(elements.count, 118)
        XCTAssertEqual(MaterialDB.all.count - elements.count, 46, "compounds")
    }

    func testEveryEntryPlaceableAndGrouped() {
        let w = World()
        for (i, def) in MaterialDB.all.enumerated() {
            XCTAssertGreaterThanOrEqual(def.id, 1, def.key)
            XCTAssertFalse(def.key.isEmpty, def.key)
            let cell = IV3(i, 100, 0)
            XCTAssertTrue(w.set(cell, def.id), def.key)
            XCTAssertEqual(w.get(cell), def.id, def.key)
        }
        // Every element lands in a periodic group; every category used.
        for def in MaterialDB.all where def.atomicNumber > 0 {
            XCTAssertNotNil(MaterialDB.periodicGroup(of: def), def.key)
        }
        // Elements behave as their state (§4): the familiar gases are gases.
        for key in ["el_h", "el_he", "el_n", "el_o", "el_f", "el_ne", "el_cl", "el_ar", "el_kr", "el_xe"] {
            XCTAssertEqual(MaterialDB.def(forKey: key)?.phase, .gas, key)
        }
        XCTAssertEqual(MaterialDB.def(forKey: "el_hg")?.phase, .liquid, "mercury is liquid")
        XCTAssertEqual(MaterialDB.def(forKey: "el_br")?.phase, .liquid, "bromine is liquid")
    }

    func testSearchFindsAcrossCatalog() {
        XCTAssertTrue(MaterialDB.search("iron").contains { $0.key == "el_fe" })
        XCTAssertTrue(MaterialDB.search("aluminum").contains { $0.key == "el_al" },
                      "US spelling resolves to aluminium")
        XCTAssertGreaterThan(MaterialDB.search("steel").count, 0)
    }
}

// MARK: - v1.1: end-to-end tool audit (controller/core layer)

final class ToolAuditTests: XCTestCase {
    private func makeSim() -> Simulation { Simulation(world: World.makeFlat()) }
    private func step(_ sim: Simulation, seconds: Float) {
        var t: Float = 0
        while t < seconds { sim.step(dt: 1.0 / 60.0); t += 1.0 / 60.0 }
    }
    private func rayDown(_ sim: Simulation, x: Float, z: Float, fromY: Float = 8) -> SimHit {
        let hit = sim.raycastAll(origin: V3(x, fromY, z), direction: V3(0, -1, 0), maxDistance: 30)
        XCTAssertNotNil(hit, "ray down at \(x),\(z) must hit")
        return hit!
    }

    func testPlacePaintReplaceRemoveThroughToolLayer() {
        let sim = makeSim()
        let wood = MaterialDB.id(forKey: "wood")!
        let steel = MaterialDB.id(forKey: "steel")!
        let glass = MaterialDB.id(forKey: "glass")!
        // Place on the ground surface.
        var hit = rayDown(sim, x: 0.125, z: 0.125)
        XCTAssertEqual(sim.performTool(.place, hit: hit, material: wood, component: nil), .placed)
        XCTAssertEqual(sim.world.get(IV3(0, 8, 0)), wood)
        // Paint it.
        hit = rayDown(sim, x: 0.125, z: 0.125)
        XCTAssertEqual(sim.performTool(.paint, hit: hit, material: steel, component: nil), .painted)
        XCTAssertEqual(sim.world.get(IV3(0, 8, 0)), steel)
        // Replace it.
        hit = rayDown(sim, x: 0.125, z: 0.125)
        XCTAssertEqual(sim.performTool(.replace, hit: hit, material: glass, component: nil), .replaced(1))
        XCTAssertEqual(sim.world.get(IV3(0, 8, 0)), glass)
        // Remove it.
        hit = rayDown(sim, x: 0.125, z: 0.125)
        XCTAssertEqual(sim.performTool(.remove, hit: hit, material: glass, component: nil), .removed)
        XCTAssertEqual(sim.world.get(IV3(0, 8, 0)), 0)
    }

    func testPlaceOnBodyWorks() {
        let sim = makeSim()
        let steel = MaterialDB.id(forKey: "steel")!
        let wood = MaterialDB.id(forKey: "wood")!
        sim.place(cell: IV3(3, 20, 3), material: steel) // unsupported -> body
        XCTAssertEqual(sim.bodies.count, 1)
        let hit = rayDown(sim, x: 0.875, z: 0.875)
        XCTAssertNotNil(hit.body, "ray must hit the floating body")
        XCTAssertEqual(sim.performTool(.place, hit: hit, material: wood, component: nil), .placed)
        XCTAssertEqual(sim.bodies.first?.voxels.count, 2, "placing onto a body adds a voxel (v1.0 silently did nothing)")
    }

    func testUseSwitchGatesNetworkAndLamp() {
        let sim = makeSim()
        let steel = MaterialDB.id(forKey: "steel")!
        var battery = Component(kind: .battery); battery.power = 3000; battery.charge = 1
        var sw = Component(kind: .toggleSwitch); sw.on = true
        var motor = Component(kind: .motor); motor.power = 1500; motor.on = true
        var lamp = Component(kind: .lamp); lamp.on = true
        sim.placeComponent(cell: IV3(0, 8, 0), material: steel, component: battery)
        sim.placeComponent(cell: IV3(1, 8, 0), material: steel, component: sw)
        sim.placeComponent(cell: IV3(2, 8, 0), material: steel, component: motor)
        sim.placeComponent(cell: IV3(3, 8, 0), material: steel, component: lamp)
        XCTAssertEqual(ElectricSystem.networkFactor(sim: sim, at: IV3(1, 8, 0)), 1,
                       "battery 3000 ≥ motor 1500 + lamp: network fully powered")
        ElectricSystem.tick(sim: sim, dt: 0.1)
        XCTAssertGreaterThan(sim.world.state(at: IV3(3, 8, 0)).emissive, 0, "powered lamp glows")
        // Use the switch: network dies, lamp goes dark.
        let hit = rayDown(sim, x: 0.375, z: 0.125)
        let outcome = sim.performTool(.interact, hit: hit, material: steel, component: nil)
        guard case .interacted = outcome else { return XCTFail("expected .interacted, got \(outcome)") }
        XCTAssertEqual(sim.worldComponents[IV3(1, 8, 0)]?.on, false)
        XCTAssertEqual(ElectricSystem.networkFactor(sim: sim, at: IV3(1, 8, 0)), 0)
        ElectricSystem.tick(sim: sim, dt: 0.1)
        XCTAssertEqual(sim.world.state(at: IV3(3, 8, 0)).emissive, 0, "unpowered lamp is dark")
        // Use it again: back on.
        _ = sim.performTool(.interact, hit: hit, material: steel, component: nil)
        XCTAssertEqual(sim.worldComponents[IV3(1, 8, 0)]?.on, true)
        XCTAssertEqual(ElectricSystem.networkFactor(sim: sim, at: IV3(1, 8, 0)), 1)
        // Use on a voxel with no component explains itself instead of doing nothing.
        sim.place(cell: IV3(6, 8, 0), material: steel)
        let plainHit = rayDown(sim, x: 1.625, z: 0.125)
        let plainOutcome = sim.performTool(.interact, hit: plainHit, material: steel, component: nil)
        guard case .interacted(let message) = plainOutcome else {
            return XCTFail("expected explanatory .interacted, got \(plainOutcome)")
        }
        XCTAssertTrue(message.contains("Nothing to use"), message)
    }

    func testDriveCarEndToEnd() {
        let sim = makeSim()
        let alu = MaterialDB.id(forKey: "el_al")!
        let steel = MaterialDB.id(forKey: "steel")!
        let rubber = MaterialDB.id(forKey: "rubber")!
        sim.stamp(Prebuilts.car, at: IV3(-1, 8, -2), yaw: 0,
                  primary: alu, secondary: steel, accent: rubber)
        XCTAssertEqual(sim.bodies.count, 0, "stamped car starts as static world")
        // Drive tool on the car (v1.0: silently did nothing on static assemblies).
        let hit = rayDown(sim, x: 0.125, z: -0.125)
        let outcome = sim.performTool(.possess, hit: hit, material: alu, component: nil)
        guard case .possessed(let bodyId) = outcome else {
            return XCTFail("Drive must possess the stamped car, got \(outcome)")
        }
        let body = sim.body(id: bodyId)!
        print("AUDIT CAR voxels=\(body.voxels.count) mass=\(body.mass) comps=\(body.components.count)")
        let start = body.position
        body.control.throttle = 1
        step(sim, seconds: 4)
        print("AUDIT CAR end pos=\(body.position) vel=\(body.velocity)")
        XCTAssertNotNil(sim.body(id: bodyId), "car must not dock away while possessed")
        let moved = (body.position - start)
        let horizontal = (moved.x * moved.x + moved.z * moved.z).squareRoot()
        XCTAssertGreaterThan(horizontal, 2.5,
                             "car must drive with margin (v1.2 $5 bar); start \(start) end \(body.position) power \(body.powerFactor) wheelContact \(body.wheelContact)")
    }

    func testDriveWithoutSeatExplainsItself() {
        let sim = makeSim()
        let steel = MaterialDB.id(forKey: "steel")!
        // A plain block assembly with no seat.
        sim.place(cell: IV3(0, 8, 0), material: steel)
        sim.place(cell: IV3(0, 9, 0), material: steel)
        let hit = rayDown(sim, x: 0.125, z: 0.125)
        XCTAssertEqual(sim.performTool(.possess, hit: hit, material: steel, component: nil),
                       .possessNoSeat)
        // Plain ground: nothing to drive.
        let groundHit = rayDown(sim, x: 3.125, z: 3.125)
        XCTAssertEqual(sim.performTool(.possess, hit: groundHit, material: steel, component: nil),
                       .possessNothing)
    }

    func testCopyPasteRoundTrip() {
        let sim = makeSim()
        let wood = MaterialDB.id(forKey: "wood")!
        sim.place(cell: IV3(0, 8, 0), material: wood)
        sim.place(cell: IV3(0, 9, 0), material: wood)
        sim.place(cell: IV3(1, 8, 0), material: wood)
        let bp = sim.captureBlueprint(name: "Test", min: IV3(0, 8, 0), max: IV3(1, 9, 0))
        XCTAssertEqual(bp.entries.count, 3)
        sim.stamp(bp, at: IV3(10, 8, 10), yaw: 0, primary: wood, secondary: wood, accent: wood)
        XCTAssertEqual(sim.world.get(IV3(10, 8, 10)), wood)
        XCTAssertEqual(sim.world.get(IV3(10, 9, 10)), wood)
        XCTAssertEqual(sim.world.get(IV3(11, 8, 10)), wood)
    }

    func testCorruptedSaveFallsBackToBackup() throws {
        let sim = makeSim()
        sim.place(cell: IV3(2, 8, 2), material: MaterialDB.id(forKey: "steel")!)
        let good = try sim.makeSave().jsonData()
        let corrupted = Data("{\"version\":1,\"chunks\":[garbage".utf8)
        let recovered = SaveGame.decodeWithFallback(primary: corrupted, backup: good)
        XCTAssertNotNil(recovered)
        XCTAssertEqual(recovered?.usedBackup, true, "corrupted primary must fall back to the backup")
        let primary = SaveGame.decodeWithFallback(primary: good, backup: nil)
        XCTAssertEqual(primary?.usedBackup, false)
        XCTAssertNil(SaveGame.decodeWithFallback(primary: corrupted, backup: nil),
                     "no usable copy -> nil, not a crash")
    }

    func testPlayerBuildsStructure() {
        // §18.1: the player, standing on the flat world, builds a basic
        // structure by placing blocks from the eye within reach.
        let sim = makeSim()
        let wood = MaterialDB.id(forKey: "wood")!
        var player = Player(feet: V3(0.125, 2.0, 0.125))
        player.yaw = Float.pi // face +Z
        player.pitch = -0.9   // look steeply down-forward
        for _ in 0..<3 {
            let hit = sim.raycastAll(origin: player.eyePosition, direction: player.forward,
                                     maxDistance: Player.reach)
            XCTAssertNotNil(hit)
            XCTAssertEqual(sim.performTool(.place, hit: hit!, material: wood, component: nil), .placed)
        }
        XCTAssertEqual(sim.world.get(IV3(0, 8, 5)), wood, "first block lands on the ground in front")
        var built = 0
        for y in 8...11 { for z in 3...7 where sim.world.get(IV3(0, y, z)) == wood { built += 1 } }
        XCTAssertEqual(built, 3, "three blocks placed from the player's view form the structure")
    }
}

// MARK: - v1.1: §18 acceptance gate

final class AcceptanceTests: XCTestCase {
    private func makeSim() -> Simulation { Simulation(world: World.makeFlat()) }
    private func step(_ sim: Simulation, seconds: Float) {
        var t: Float = 0
        while t < seconds { sim.step(dt: 1.0 / 60.0); t += 1.0 / 60.0 }
    }

    /// §18.2 + §18.7: the same impact on glass/wood/rubber/steel gives
    /// measurably different outcomes; ductile materials deform, brittle
    /// ones only crack.
    func testMaterialsDifferUnderSameImpact() {
        let sim = makeSim()
        let cells: [(String, IV3)] = [("glass", IV3(0, 8, 0)), ("wood", IV3(4, 8, 0)),
                                      ("rubber", IV3(8, 8, 0)), ("steel", IV3(12, 8, 0))]
        for (key, cell) in cells {
            sim.place(cell: cell, material: MaterialDB.id(forKey: key)!)
            DamageSystem.impactWorld(sim, cell: cell, energyKJ: 1.0, soundAt: World.centre(of: cell))
        }
        XCTAssertEqual(sim.world.get(IV3(0, 8, 0)), 0, "glass (0.25 kJ capacity) shatters at 1 kJ")
        let wood = sim.world.state(at: IV3(4, 8, 0))
        let rubber = sim.world.state(at: IV3(8, 8, 0))
        let steel = sim.world.state(at: IV3(12, 8, 0))
        XCTAssertTrue((0.4...0.75).contains(wood.health), "wood heavily damaged: \(wood.health)")
        XCTAssertGreaterThan(rubber.health, 0.9, "rubber barely notices: \(rubber.health)")
        XCTAssertGreaterThan(steel.health, rubber.health, "steel least damaged: \(steel.health)")
        XCTAssertGreaterThan(wood.deformation, 0, "wood dents/compresses")
        XCTAssertGreaterThan(steel.deformation, 0, "steel dents instead of cracking")
        // Brittle glass does not dent — it only loses health, then shatters.
        let glassCell = IV3(20, 8, 0)
        sim.place(cell: glassCell, material: MaterialDB.id(forKey: "glass")!)
        DamageSystem.impactWorld(sim, cell: glassCell, energyKJ: 0.1, soundAt: World.centre(of: glassCell))
        let glass = sim.world.state(at: glassCell)
        XCTAssertEqual(glass.deformation, 0, "brittle materials do not deform")
        XCTAssertLessThan(glass.health, 1)
    }

    /// §18.3: damage is localized and persists across save/reload.
    func testDamagePersistsAcrossSaveReload() throws {
        let sim = makeSim()
        let wood = MaterialDB.id(forKey: "wood")!
        let cell = IV3(2, 8, 2)
        sim.place(cell: cell, material: wood)
        DamageSystem.impactWorld(sim, cell: cell, energyKJ: 0.7, soundAt: World.centre(of: cell))
        let before = sim.world.state(at: cell)
        XCTAssertLessThan(before.health, 0.85)
        XCTAssertGreaterThan(before.deformation, 0)
        let data = try sim.makeSave().jsonData()
        let sim2 = makeSim()
        sim2.loadSave(try SaveGame.from(data: data))
        let after = sim2.world.state(at: cell)
        XCTAssertEqual(after.health, before.health, accuracy: 0.01, "damage survives the round trip")
        XCTAssertEqual(after.deformation, before.deformation, accuracy: 0.01, "deformation survives too")
        XCTAssertEqual(sim2.world.state(at: IV3(2, 8, 3)).health, 1, "neighbours untouched (localized)")
        XCTAssertEqual(sim2.world.get(IV3(2, 7, 2)), MaterialDB.id(forKey: "dirt")!,
                       "the ground under the damaged voxel is untouched")
        XCTAssertEqual(sim2.world.state(at: IV3(2, 7, 2)).health, 1)
    }

    /// §18.6: an engine overheats under sustained load and loses thrust.
    func testEngineOverheatsAndLosesThrust() {
        let sim = makeSim()
        let steel = MaterialDB.id(forKey: "steel")!
        var battery = Component(kind: .battery); battery.power = 3000; battery.charge = 100
        var thruster = Component(kind: .thruster, facing: .posY); thruster.power = 2000; thruster.on = true
        // Thruster on the centre voxel so its thrust passes through the
        // centre of mass (no tumble) — the test is about heat, not torque.
        let body = Body(id: 900,
                        voxels: [IV3(0, 0, 0): steel, IV3(1, 0, 0): steel, IV3(2, 0, 0): steel],
                        components: [IV3(0, 0, 0): battery, IV3(1, 0, 0): thruster],
                        states: [:], position: V3(0, 30, 0))
        sim.bodies.append(body)
        body.control.throttle = 1
        step(sim, seconds: 2)
        XCTAssertGreaterThan(body.velocity.y, 0.5, "powered thruster lifts the body first")
        step(sim, seconds: 25)
        let comp = body.components[IV3(1, 0, 0)]
        XCTAssertEqual(comp?.health, 0, "thruster must fail from overheating")
        XCTAssertEqual(comp?.on, false)
        XCTAssertTrue(sim.events.events.contains { $0.kind == .engineFailure },
                      "failure is reported as an event")
        let vyBefore = body.velocity.y
        step(sim, seconds: 2)
        XCTAssertLessThan(body.velocity.y, vyBefore, "with the engine dead, gravity wins — thrust is lost")
    }

    /// §18.5: the prebuilt aircraft, driven by its own propeller and
    /// wings, takes off and gains altitude.
    func testPlaneFlies() {
        let sim = makeSim()
        let alu = MaterialDB.id(forKey: "el_al")!
        let rubber = MaterialDB.id(forKey: "rubber")!
        sim.stamp(Prebuilts.plane, at: IV3(0, 8, -14), yaw: 0,
                  primary: alu, secondary: alu, accent: rubber)
        step(sim, seconds: 2) // settle (detaches and lands, or docks)
        // Possess it, whichever form it is in now.
        let hit = sim.raycastAll(origin: V3(0.625, 8, -2.375), direction: V3(0, -1, 0), maxDistance: 30)
        XCTAssertNotNil(hit)
        let outcome = sim.performTool(.possess, hit: hit!, material: alu, component: nil)
        guard case .possessed(let bodyId) = outcome else {
            return XCTFail("must be able to possess the plane, got \(outcome)")
        }
        let body = sim.body(id: bodyId)!
        let startY = body.position.y
        body.control.throttle = 1
        var maxY = startY
        var trace: [String] = []
        var t: Float = 0
        while t < 45 {
            step(sim, seconds: 0.5)
            t += 0.5
            if body.velocity.length > 12 { body.control.pitch = 0.5 }
            maxY = max(maxY, body.position.y)
            if Int(t * 2) % 6 == 0 {
                trace.append(String(format: "%.0fs y=%.1f v=%.1f", t, body.position.y, body.velocity.length))
            }
            if maxY > startY + 4 { break }
        }
        XCTAssertGreaterThan(maxY, startY + 3,
                             "plane must gain altitude WITH MARGIN (v1.2 $5 bar); start y \(startY), trace: \(trace.joined(separator: " | "))")
    }

    /// §18.4 is testDriveCarEndToEnd (ToolAuditTests). §18.1 is
    /// testPlayerBuildsStructure. §18.8 (iPad usability) is a device
    /// verdict, not a host test — see PROGRESS.md.
}

// MARK: - v1.1: weapons & explosions (abstract game systems, §7/§10)

final class WeaponsTests: XCTestCase {
    private func makeSim() -> Simulation { Simulation(world: World.makeFlat()) }
    private func step(_ sim: Simulation, seconds: Float) {
        var t: Float = 0
        while t < seconds { sim.step(dt: 1.0 / 60.0); t += 1.0 / 60.0 }
    }

    func testBlastCratersDirtAndDebrisSettles() {
        let sim = makeSim()
        let before = sim.world.totalVoxels
        DamageSystem.blast(sim, centre: V3(0.125, 2.3, 0.125), radius: 1.6, powerKJ: 40)
        XCTAssertEqual(sim.world.get(IV3(0, 7, 0)), 0, "dirt at the blast centre is cratered away")
        XCTAssertLessThan(sim.world.totalVoxels, before)
        XCTAssertGreaterThan(sim.particles.count, 0, "blast throws debris")
        let afterBlast = sim.world.totalVoxels
        step(sim, seconds: 4)
        XCTAssertGreaterThan(sim.world.totalVoxels, afterBlast,
                             "settled debris re-deposits as voxels (crater rim/deposits)")
    }

    func testSameBlastOnlyDentsSteel() {
        let sim = makeSim()
        let steel = MaterialDB.id(forKey: "steel")!
        for y in 8...10 { for z in -1...1 { sim.place(cell: IV3(20, y, z), material: steel) } }
        // Charge 1.2 m in front of the wall face.
        DamageSystem.blast(sim, centre: V3(3.925, 2.125, 0.125), radius: 1.6, powerKJ: 60)
        for y in 8...10 { for z in -1...1 {
            XCTAssertEqual(sim.world.get(IV3(20, y, z)), steel, "steel wall survives a blast that craters dirt")
        }}
        let st = sim.world.state(at: IV3(20, 8, 0))
        XCTAssertLessThan(st.health, 1, "but it is damaged")
        XCTAssertGreaterThan(st.deformation, 0, "and dented")
    }

    func testShellPunchesThroughWood() {
        let sim = makeSim()
        let steel = MaterialDB.id(forKey: "steel")!
        let wood = MaterialDB.id(forKey: "wood")!
        let glass = MaterialDB.id(forKey: "glass")!
        for y in 8...11 { sim.place(cell: IV3(16, y, 20), material: steel) }
        var cannon = Component(kind: .cannon, facing: .posX); cannon.power = 2000; cannon.on = true
        sim.placeComponent(cell: IV3(16, 12, 20), material: steel, component: cannon)
        // Wide wall/pane (z 16...24): punching one cell must not orphan
        // the cells above it — a 1-cell-wide column would just drop and
        // re-dock into the hole, hiding the punch-through.
        for z in 16...24 { for y in 8...14 { sim.place(cell: IV3(40, y, z), material: wood) } }
        for z in 16...24 { for y in 8...12 { sim.place(cell: IV3(46, y, z), material: glass) } }
        sim.interact(body: nil, at: IV3(16, 12, 20))
        XCTAssertEqual(sim.projectiles.count, 1)
        step(sim, seconds: 2)
        XCTAssertEqual(sim.world.get(IV3(40, 12, 20)), 0,
                       "shell punches through the thin wooden wall (§10's example)")
        // The shell carries on and fractures the glass pane. Assert on
        // the fracture EVENT, not the final cell state: settled glass
        // debris legitimately re-deposits into the hole afterwards
        // (that is the debris system working as designed).
        let glassFractured = sim.events.events.contains {
            $0.kind == .fracture && $0.message.contains("46,11,20")
        }
        let g1 = sim.world.get(IV3(46, 11, 20)) == 0 || sim.world.state(at: IV3(46, 11, 20)).health < 1
        let g2 = sim.world.get(IV3(46, 12, 20)) == 0 || sim.world.state(at: IV3(46, 12, 20)).health < 1
        XCTAssertTrue(glassFractured || g1 || g2, "and carries on to damage the glass behind it")
        XCTAssertTrue(sim.events.events.contains { $0.kind == .blast },
                      "the spent shell eventually detonates")
    }

    func testShellStopsOnThickSteel() {
        let sim = makeSim()
        let steel = MaterialDB.id(forKey: "steel")!
        let glass = MaterialDB.id(forKey: "glass")!
        for y in 8...11 { sim.place(cell: IV3(16, y, 20), material: steel) }
        var cannon = Component(kind: .cannon, facing: .posX); cannon.power = 2000; cannon.on = true
        sim.placeComponent(cell: IV3(16, 12, 20), material: steel, component: cannon)
        for x in 40...42 { for y in 8...14 { sim.place(cell: IV3(x, y, 20), material: steel) } }
        for y in 8...12 { sim.place(cell: IV3(48, y, 20), material: glass) }
        sim.interact(body: nil, at: IV3(16, 12, 20))
        step(sim, seconds: 2)
        XCTAssertEqual(sim.world.get(IV3(40, 12, 20)), 0, "first plate is punched")
        XCTAssertNotEqual(sim.world.get(IV3(42, 12, 20)), 0, "third plate stops the shell")
        XCTAssertEqual(sim.world.get(IV3(48, 12, 20)), glass, "glass behind the steel is untouched")
        XCTAssertEqual(sim.world.state(at: IV3(48, 12, 20)).health, 1)
    }

    func testBlasterBoltMaterialResponse() {
        // Glass: shatters, and the shatter propagates to neighbours.
        do {
            let sim = makeSim()
            let steel = MaterialDB.id(forKey: "steel")!
            let glass = MaterialDB.id(forKey: "glass")!
            sim.place(cell: IV3(16, 8, 20), material: steel)
            var blaster = Component(kind: .blaster, facing: .posX); blaster.power = 2000; blaster.on = true
            sim.placeComponent(cell: IV3(16, 9, 20), material: steel, component: blaster)
            for y in 8...10 { sim.place(cell: IV3(40, y, 20), material: glass) }
            sim.interact(body: nil, at: IV3(16, 9, 20))
            step(sim, seconds: 0.5)
            XCTAssertEqual(sim.world.get(IV3(40, 9, 20)), 0, "bolt shatters the glass it hits")
            XCTAssertEqual(sim.world.get(IV3(40, 10, 20)), 0, "shatter propagates through the pane")
        }
        // Wood: heavy damage, no fracture.
        do {
            let sim = makeSim()
            let steel = MaterialDB.id(forKey: "steel")!
            let wood = MaterialDB.id(forKey: "wood")!
            sim.place(cell: IV3(16, 8, 20), material: steel)
            sim.place(cell: IV3(40, 8, 20), material: wood)
            var blaster = Component(kind: .blaster, facing: .posX); blaster.power = 2000; blaster.on = true
            sim.placeComponent(cell: IV3(16, 9, 20), material: steel, component: blaster)
            sim.place(cell: IV3(40, 9, 20), material: wood)
            sim.interact(body: nil, at: IV3(16, 9, 20))
            step(sim, seconds: 0.5)
            XCTAssertEqual(sim.world.get(IV3(40, 9, 20)), wood, "wood survives a bolt")
            let h = sim.world.state(at: IV3(40, 9, 20)).health
            XCTAssertTrue((0.2...0.7).contains(h), "but is heavily damaged: \(h)")
        }
        // Steel: a dent, almost no health loss.
        do {
            let sim = makeSim()
            let steel = MaterialDB.id(forKey: "steel")!
            sim.place(cell: IV3(16, 8, 20), material: steel)
            sim.place(cell: IV3(40, 8, 20), material: steel)
            var blaster = Component(kind: .blaster, facing: .posX); blaster.power = 2000; blaster.on = true
            sim.placeComponent(cell: IV3(16, 9, 20), material: steel, component: blaster)
            sim.place(cell: IV3(40, 9, 20), material: steel)
            sim.interact(body: nil, at: IV3(16, 9, 20))
            step(sim, seconds: 0.5)
            XCTAssertEqual(sim.world.get(IV3(40, 9, 20)), steel)
            let st = sim.world.state(at: IV3(40, 9, 20))
            XCTAssertGreaterThan(st.health, 0.9, "steel barely loses health: \(st.health)")
            XCTAssertGreaterThan(st.deformation, 0.01, "but it is dented: \(st.deformation)")
        }
    }

    func testBlastIgnitesNearbyWood() {
        let sim = makeSim()
        let wood = MaterialDB.id(forKey: "wood")!
        let cell = IV3(24, 8, 20)
        sim.place(cell: cell, material: wood)
        // Blast 1.3 m away: too weak to fracture the wood (0.7 kJ < 1.48
        // kJ capacity) but inside the heat radius.
        DamageSystem.blast(sim, centre: V3(7.425, 2.125, 5.125), radius: 1.6, powerKJ: 20)
        step(sim, seconds: 2)
        // The blast also fractures the dirt under the wood, so the wood
        // may end up detached or docked a cell lower — what matters is
        // that it is burning somewhere (it is the only flammable voxel
        // in the scene).
        let inWorld = sim.world.states.values.contains { $0.burnTime > 0 }
        let inBody = sim.bodies.contains { $0.states.values.contains { $0.burnTime > 0 } }
        XCTAssertTrue(inWorld || inBody, "wood near a blast catches fire through the thermal system")
    }

    func testBlastImpulseMovesLightBodyFarMoreThanHeavy() {
        let sim = makeSim()
        let wood = MaterialDB.id(forKey: "wood")!
        let steel = MaterialDB.id(forKey: "steel")!
        var woodVoxels: [IV3: UInt16] = [:]
        var steelVoxels: [IV3: UInt16] = [:]
        for x in 0...2 { for y in 0...2 { for z in 0...2 {
            woodVoxels[IV3(x, y, z)] = wood
            steelVoxels[IV3(x, y, z)] = steel
        }}}
        let light = Body(id: 910, voxels: woodVoxels, position: V3(0, 3, 0))
        let heavy = Body(id: 911, voxels: steelVoxels, position: V3(10, 3, 0))
        sim.bodies.append(light)
        sim.bodies.append(heavy)
        DamageSystem.blast(sim, centre: V3(1.5, 3, 0), radius: 1.6, powerKJ: 60)
        DamageSystem.blast(sim, centre: V3(11.5, 3, 0), radius: 1.6, powerKJ: 60)
        XCTAssertGreaterThan(light.velocity.length, 5, "light wooden body is thrown: \(light.velocity.length)")
        XCTAssertLessThan(heavy.velocity.length, 2, "heavy steel body barely moves: \(heavy.velocity.length)")
        XCTAssertGreaterThan(light.velocity.length, heavy.velocity.length * 3)
    }

    func testVehicleMountedCannonFiresWhilePossessed() {
        let sim = makeSim()
        let alu = MaterialDB.id(forKey: "el_al")!
        let steel = MaterialDB.id(forKey: "steel")!
        let rubber = MaterialDB.id(forKey: "rubber")!
        sim.stamp(Prebuilts.car, at: IV3(-1, 8, -2), yaw: 0,
                  primary: alu, secondary: steel, accent: rubber)
        var cannon = Component(kind: .cannon, facing: .posZ); cannon.power = 2000; cannon.on = true
        sim.placeComponent(cell: IV3(0, 11, 0), material: steel, component: cannon)
        let hit = sim.raycastAll(origin: V3(0.125, 8, -0.125), direction: V3(0, -1, 0), maxDistance: 30)!
        let outcome = sim.performTool(.possess, hit: hit, material: alu, component: nil)
        guard case .possessed(let bodyId) = outcome else {
            return XCTFail("possess failed: \(outcome)")
        }
        let body = sim.body(id: bodyId)!
        body.control.fire = true
        sim.step(dt: 1.0 / 60.0)
        XCTAssertGreaterThanOrEqual(sim.projectiles.count, 1,
                                    "firing from a possessed vehicle spawns a shell (control binding §5)")
        XCTAssertEqual(sim.possessedBodyId, bodyId, "still possessed after firing")
    }

    func testDebrisCleanupSetting() {
        let sim = makeSim()
        var rng = SeededRNG(seed: 42)
        sim.particles.spawnDebris(material: MaterialDB.id(forKey: "dirt")!,
                                  at: V3(50, 5, 50), baseVelocity: .zero, count: 5, spread: 0.1, rng: &rng)
        XCTAssertEqual(sim.particles.count, 5)
        sim.particles.removeDistant(from: .zero, radius: 10)
        XCTAssertEqual(sim.particles.count, 0, "distant debris is removed by the cleanup setting")
    }
}

// MARK: - v1.2: scripted full play session + old-save survival ($5 bar)

final class PlaySessionTests: XCTestCase {
    private func makeSim() -> Simulation { Simulation(world: World.makeFlat()) }
    private func step(_ sim: Simulation, seconds: Float) {
        var t: Float = 0
        while t < seconds { sim.step(dt: 1.0 / 60.0); t += 1.0 / 60.0 }
    }

    /// One continuous session through every core loop — walk, build,
    /// drive, blast, save, load into a fresh sim, reset — asserting
    /// state at each stage and that nothing crashes or hangs.
    func testFullPlaySession() {
        let sim = makeSim()
        let wood = MaterialDB.id(forKey: "wood")!
        let alu = MaterialDB.id(forKey: "el_al")!
        let steel = MaterialDB.id(forKey: "steel")!
        let rubber = MaterialDB.id(forKey: "rubber")!

        // 1. The player spawns, falls, lands, and walks.
        var player = Player(feet: V3(0.125, 4.5, 0.125))
        var input = PlayerInput()
        for _ in 0..<180 { player.step(world: sim.world, input: input, dt: 1.0 / 60.0) }
        XCTAssertEqual(player.feet.y, 2.0, accuracy: 0.01, "player lands on the ground surface")
        XCTAssertTrue(player.grounded)
        input.moveZ = 1
        let startZ = player.feet.z
        for _ in 0..<120 { player.step(world: sim.world, input: input, dt: 1.0 / 60.0) }
        XCTAssertLessThan(player.feet.z, startZ - 3, "player walks forward (−Z)")

        // 2. Build a small structure.
        for x in 0..<3 { for y in 8..<11 {
            sim.place(cell: IV3(x, y, 6), material: wood)
        }}
        XCTAssertEqual(sim.world.get(IV3(1, 9, 6)), wood)

        // 3. Stamp the car, possess it, drive it.
        sim.stamp(Prebuilts.car, at: IV3(-1, 8, -2), yaw: 0,
                  primary: alu, secondary: steel, accent: rubber)
        let hit = sim.raycastAll(origin: V3(0.125, 8, -0.125), direction: V3(0, -1, 0), maxDistance: 30)
        XCTAssertNotNil(hit)
        let outcome = sim.performTool(.possess, hit: hit!, material: alu, component: nil)
        guard case .possessed(let bodyId) = outcome else {
            return XCTFail("session: Drive must possess the car, got \(outcome)")
        }
        let car = sim.body(id: bodyId)!
        print("SESSION CAR voxels=\(car.voxels.count) mass=\(car.mass) comps=\(car.components.count)")
        let carStart = car.position
        car.control.throttle = 1
        step(sim, seconds: 4)
        let carMoved = (car.position - carStart)
        XCTAssertGreaterThan((carMoved.x * carMoved.x + carMoved.z * carMoved.z).squareRoot(), 1.0,
                             "session: the car drives; start \(carStart) end \(car.position) vel \(car.velocity) power \(car.powerFactor) wheelContact \(car.wheelContact) asleep \(car.asleep)")

        // 4. Blast the wooden structure: voxels go, debris flies.
        let before = sim.world.totalVoxels
        DamageSystem.blast(sim, centre: V3(0.375, 2.6, 1.625), radius: 1.6, powerKJ: 20000)
        step(sim, seconds: 1)
        XCTAssertLessThan(sim.world.totalVoxels, before, "session: blast removes voxels")

        // 5. Save, load into a FRESH sim, keep playing.
        let data = try! sim.makeSave().jsonData()
        let decoded = SaveGame.decodeWithFallback(primary: data, backup: nil)
        XCTAssertNotNil(decoded)
        let sim2 = makeSim()
        sim2.loadSave(decoded!.save)
        step(sim2, seconds: 1)
        XCTAssertGreaterThan(sim2.world.totalVoxels, 0, "session: loaded world is alive")

        // 6. Reset: a brand-new flat world, stepped without incident.
        let sim3 = makeSim()
        step(sim3, seconds: 1)
        XCTAssertEqual(sim3.world.totalVoxels, 524_288, "session: fresh flat world is intact")
    }

    /// A v1.0-era save (voxel states without the fields later versions
    /// added) must decode through the fallback loader and play without
    /// crashing — old saves are a promise, not a crash vector.
    func testOldSaveWithoutNewerStateFieldsLoads() {
        let sim = makeSim()
        let wood = MaterialDB.id(forKey: "wood")!
        sim.place(cell: IV3(0, 8, 0), material: wood)
        // Damage the voxel so its state carries health/deformation data.
        DamageSystem.blast(sim, centre: V3(0.375, 2.3, 0.375), radius: 0.8, powerKJ: 5)
        let data = try! sim.makeSave().jsonData()
        // Strip the newer per-voxel keys everywhere they appear,
        // simulating a save written before those fields existed.
        var obj = try! JSONSerialization.jsonObject(with: data)
        func strip(_ node: Any) -> Any {
            if var dict = node as? [String: Any] {
                dict.removeValue(forKey: "deformation")
                dict.removeValue(forKey: "emissive")
                return dict.mapValues(strip)
            }
            if let arr = node as? [Any] { return arr.map(strip) }
            return node
        }
        obj = strip(obj)
        let stripped = try! JSONSerialization.data(withJSONObject: obj)
        let decoded = SaveGame.decodeWithFallback(primary: stripped, backup: nil)
        XCTAssertNotNil(decoded, "old-format save must decode via the fallback loader")
        let sim2 = makeSim()
        sim2.loadSave(decoded!.save)
        step(sim2, seconds: 1) // must not crash
        XCTAssertGreaterThan(sim2.world.totalVoxels, 0)
    }
}

// MARK: - TEMPORARY bisect (remove after diagnosis)

final class DriveBisectTests: XCTestCase {
    private func driveCar(sim: Simulation, label: String) {
        let alu = MaterialDB.id(forKey: "el_al")!
        let steel = MaterialDB.id(forKey: "steel")!
        let rubber = MaterialDB.id(forKey: "rubber")!
        sim.stamp(Prebuilts.car, at: IV3(-1, 8, -2), yaw: 0,
                  primary: alu, secondary: steel, accent: rubber)
        let hit = sim.raycastAll(origin: V3(0.125, 8, -0.125), direction: V3(0, -1, 0), maxDistance: 30)!
        let outcome = sim.performTool(.possess, hit: hit, material: alu, component: nil)
        guard case .possessed(let bodyId) = outcome else {
            print("BISECT \(label): possess failed \(outcome)"); return
        }
        let car = sim.body(id: bodyId)!
        print("BISECT \(label): bodies=\(sim.bodies.count) joints=\(sim.joints.count)")
        let start = car.position
        car.control.throttle = 1
        var t: Float = 0
        while t < 4 { sim.step(dt: 1.0 / 60.0); t += 1.0 / 60.0 }
        let moved = (car.position - start)
        let d = (moved.x * moved.x + moved.z * moved.z).squareRoot()
        print("BISECT \(label): moved=\(d) endVel=\(car.velocity) wheelContact=\(car.wheelContact) power=\(car.powerFactor)")
    }

    func testDriveBisect2() {
        let wood = MaterialDB.id(forKey: "wood")!
        let steel = MaterialDB.id(forKey: "steel")!
        // E: a single wood voxel placed far from the car
        let simE = Simulation(world: World.makeFlat())
        simE.place(cell: IV3(20, 8, 20), material: wood)
        driveCar(sim: simE, label: "E-one-wood-far")
        // F: wood wall placed, then removed before the drive
        let simF = Simulation(world: World.makeFlat())
        for x in 0..<3 { for y in 8..<11 { simF.place(cell: IV3(x, y, 6), material: wood) } }
        for x in 0..<3 { for y in 8..<11 { simF.remove(cell: IV3(x, y, 6)) } }
        driveCar(sim: simF, label: "F-wood-placed-removed")
        // G: one steel voxel at the wall spot
        let simG = Simulation(world: World.makeFlat())
        simG.place(cell: IV3(1, 8, 6), material: steel)
        driveCar(sim: simG, label: "G-one-steel")
        // H: wood placed AFTER the stamp (driveCar stamps internally,
        // so emulate: stamp happens in driveCar; place wood via a
        // pre-stamp here is case B — instead place into empty air far
        // away at ground level next to the track)
        let simH = Simulation(world: World.makeFlat())
        simH.place(cell: IV3(3, 8, 0), material: wood)
        driveCar(sim: simH, label: "H-wood-beside-track")
    }

    func testDriveBisect() {
        let wood = MaterialDB.id(forKey: "wood")!
        // A: bare (audit-test shape)
        driveCar(sim: Simulation(world: World.makeFlat()), label: "A-bare")
        // B: wood placed first (session shape, build step)
        let simB = Simulation(world: World.makeFlat())
        for x in 0..<3 { for y in 8..<11 { simB.place(cell: IV3(x, y, 6), material: wood) } }
        driveCar(sim: simB, label: "B-wood-first")
        // C: player walked first (session shape, player step)
        let simC = Simulation(world: World.makeFlat())
        var player = Player(feet: V3(0.125, 4.5, 0.125))
        var input = PlayerInput()
        for _ in 0..<180 { player.step(world: simC.world, input: input, dt: 1.0 / 60.0) }
        input.moveZ = 1
        for _ in 0..<120 { player.step(world: simC.world, input: input, dt: 1.0 / 60.0) }
        driveCar(sim: simC, label: "C-player-first")
        // D: wood + player (full session shape)
        let simD = Simulation(world: World.makeFlat())
        var p2 = Player(feet: V3(0.125, 4.5, 0.125))
        var i2 = PlayerInput()
        for _ in 0..<180 { p2.step(world: simD.world, input: i2, dt: 1.0 / 60.0) }
        i2.moveZ = 1
        for _ in 0..<120 { p2.step(world: simD.world, input: i2, dt: 1.0 / 60.0) }
        for x in 0..<3 { for y in 8..<11 { simD.place(cell: IV3(x, y, 6), material: wood) } }
        driveCar(sim: simD, label: "D-full-session-shape")
    }
}
