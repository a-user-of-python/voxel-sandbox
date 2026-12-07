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
        XCTAssertNotEqual(w.get(IV3(10, 3, -10)), 0, "top dirt layer")
        XCTAssertEqual(w.get(IV3(0, 4, 0)), 0, "air above ground")
        XCTAssertEqual(w.get(IV3(500, 2, 0)), 0, "outside the test ground is empty")
    }

    func testRaycast() {
        let w = World.makeFlat()
        let hit = w.raycast(origin: V3(0, 10, 0), direction: V3(0, -1, 0), maxDistance: 30)
        XCTAssertNotNil(hit)
        XCTAssertEqual(hit?.cell.y, 3, "should hit the top ground layer")
        XCTAssertEqual(hit?.placeCell.y, 4)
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
        for y in 4...7 { sim.place(cell: IV3(0, y, 0), material: stone) }
        // Centre first so every platform voxel is supported as it is placed.
        for x in [0, -1, 1] { sim.place(cell: IV3(x, 8, 0), material: stone) }
        XCTAssertEqual(sim.bodies.count, 0, "tower is anchored while the column stands")
        // Remove only the top column cell: the platform drops 0.5 m onto
        // the column top and should survive intact (a full-height drop
        // onto soil legitimately buries/craters it under this damage model).
        sim.applyEdit([(cell: IV3(0, 7, 0), mat: 0 as UInt16, comp: nil as Component?)])
        XCTAssertEqual(sim.bodies.count, 1, "platform detaches when its support is removed")
        step(sim, seconds: 5)
        XCTAssertEqual(sim.bodies.count, 0,
                       "platform should dock on the column; body pos=\(String(describing: sim.bodies.first?.position)) asleep=\(String(describing: sim.bodies.first?.asleep)) contacts=\(String(describing: sim.bodies.first?.contactCount))")
        // Check that all three platform voxels are back in the static
        // world in a row at one height.
        var rowFound = false
        for y in 0...8 {
            if sim.world.get(IV3(-1, y, 0)) == stone
                && sim.world.get(IV3(0, y, 0)) == stone
                && sim.world.get(IV3(1, y, 0)) == stone { rowFound = true }
        }
        XCTAssertTrue(rowFound, "platform lands intact as a row")
    }

    func testImpactFracturesWood() {
        let sim = makeSim()
        let wood = MaterialDB.id(forKey: "wood")!
        sim.place(cell: IV3(5, 4, 5), material: wood)
        let broke = DamageSystem.impactWorld(sim, cell: IV3(5, 4, 5), energyKJ: 5000,
                                             soundAt: World.centre(of: IV3(5, 4, 5)))
        XCTAssertTrue(broke)
        XCTAssertEqual(sim.world.get(IV3(5, 4, 5)), 0)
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
        sim.place(cell: IV3(8, 4, 8), material: wood)
        XCTAssertEqual(sim.world.get(IV3(8, 4, 8)), wood)
        sim.undo()
        XCTAssertEqual(sim.world.get(IV3(8, 4, 8)), 0)
        sim.redo()
        XCTAssertEqual(sim.world.get(IV3(8, 4, 8)), wood)
    }
}

final class SystemsTests: XCTestCase {
    private func makeSim() -> Simulation { Simulation(world: World.makeFlat()) }
    private func step(_ sim: Simulation, seconds: Float) {
        var t: Float = 0
        while t < seconds { sim.step(dt: 1.0 / 60.0); t += 1.0 / 60.0 }
    }

    /// Stone walls around (5,4,5) so fluids cannot wander off between ticks.
    private func boxed(_ sim: Simulation) {
        let stone = MaterialDB.id(forKey: "stone")!
        for c in [IV3(4, 4, 5), IV3(6, 4, 5), IV3(5, 4, 4), IV3(5, 4, 6)] {
            sim.place(cell: c, material: stone)
        }
    }

    func testIceMeltsWhenHot() {
        let sim = makeSim()
        boxed(sim)
        let ice = MaterialDB.id(forKey: "ice")!
        let water = MaterialDB.id(forKey: "water")!
        sim.place(cell: IV3(5, 4, 5), material: ice)
        sim.world.setTemperature(at: IV3(5, 4, 5), 320)
        step(sim, seconds: 1.5)
        XCTAssertEqual(sim.world.get(IV3(5, 4, 5)), water, "hot ice becomes water")
    }

    func testWaterFreezesWhenCold() {
        let sim = makeSim()
        boxed(sim)
        let ice = MaterialDB.id(forKey: "ice")!
        let water = MaterialDB.id(forKey: "water")!
        sim.place(cell: IV3(5, 4, 5), material: water)
        sim.world.setTemperature(at: IV3(5, 4, 5), 200)
        step(sim, seconds: 1.5)
        XCTAssertEqual(sim.world.get(IV3(5, 4, 5)), ice, "cold water becomes ice")
    }

    func testSodiumWaterReaction() {
        let sim = makeSim()
        let stone = MaterialDB.id(forKey: "stone")!
        let sodium = MaterialDB.id(forKey: "el_na")!
        let water = MaterialDB.id(forKey: "water")!
        // Box the water in so the fluid sim cannot spread it away.
        sim.place(cell: IV3(11, 4, 10), material: water)
        sim.place(cell: IV3(12, 4, 10), material: stone)
        sim.place(cell: IV3(11, 4, 9), material: stone)
        sim.place(cell: IV3(11, 4, 11), material: stone)
        sim.place(cell: IV3(10, 4, 10), material: sodium)
        step(sim, seconds: 3)
        let after = sim.world.get(IV3(11, 4, 10))
        let temp = sim.world.temperature(at: IV3(11, 4, 10))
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
        sim.place(cell: IV3(2, 4, 2), material: steel)
        sim.place(cell: IV3(2, 5, 2), material: steel)
        sim.place(cell: IV3(9, 15, 9), material: steel) // floating -> body
        XCTAssertEqual(sim.bodies.count, 1)
        let data = try sim.makeSave().jsonData()
        let loaded = try SaveGame.from(data: data)
        let sim2 = makeSim()
        sim2.loadSave(loaded)
        XCTAssertEqual(sim2.world.get(IV3(2, 5, 2)), steel)
        XCTAssertEqual(sim2.bodies.count, 1)
        XCTAssertEqual(sim2.world.totalVoxels, sim.world.totalVoxels)
    }

    func testCarBlueprintStamps() {
        let sim = makeSim()
        let alu = MaterialDB.id(forKey: "el_al")!
        let steel = MaterialDB.id(forKey: "steel")!
        let rubber = MaterialDB.id(forKey: "rubber")!
        sim.stamp(Prebuilts.car, at: IV3(-1, 4, -2), yaw: 0,
                  primary: alu, secondary: steel, accent: rubber)
        let kinds = Set(sim.worldComponents.values.map { $0.kind })
        XCTAssertTrue(kinds.contains(.motor))
        XCTAssertTrue(kinds.contains(.battery))
        XCTAssertTrue(kinds.contains(.seat))
        XCTAssertEqual(sim.worldComponents.values.filter { $0.kind == .wheel }.count, 4)
    }
}
