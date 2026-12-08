import Foundation

// MARK: - Slow-system orchestration + fluid interest registry

extension Simulation {
    /// Cells the fluid/thermal systems should keep processing. Fed by edits,
    /// particles, and the systems themselves (active regions propagate).
    func registerFluidInterest(at cell: IV3) {
        fluidInterest.insert(cell)
    }

    /// 10 Hz tick: fluids, thermal, chemistry, electrics, charge timers.
    func slowTick(dt: Float) {
        let t0 = ProcessInfo.processInfo.systemUptime
        // Keep interest alive around dynamic bodies (molten debris etc.).
        for b in bodies {
            for local in b.surfaceVoxels where MaterialDB.def(b.voxels[local] ?? 0).phase == .liquid {
                registerFluidInterest(at: World.cell(at: b.worldCentre(of: local)))
            }
        }
        ThermalSystem.tick(sim: self, dt: dt)
        let chemStart = ProcessInfo.processInfo.systemUptime
        ChemistrySystem.tick(sim: self, dt: dt)
        lastChemistryMs = (ProcessInfo.processInfo.systemUptime - chemStart) * 1000
        FluidsSystem.tick(sim: self, dt: dt)
        ElectricSystem.tick(sim: self, dt: dt)
        tickBlastCharges(dt: dt)
        tickComponentHeat(dt: dt)
        lastSlowTickMs = (ProcessInfo.processInfo.systemUptime - t0) * 1000
    }

    private func tickBlastCharges(dt: Float) {
        // Charges in the static world.
        var worldTriggers: [IV3] = []
        for (cell, comp) in worldComponents where comp.kind == .blastCharge {
            if world.states[cell]?.burnTime ?? 0 > 0 { worldTriggers.append(cell) }
        }
        for cell in worldTriggers {
            let comp = worldComponents[cell]
            applyEdit([(cell, 0, nil)])
            DamageSystem.blast(self, centre: World.centre(of: cell),
                               radius: 1.5, powerKJ: comp?.charge ?? 120)
            events.log(time: time, kind: .blast, message: "Blast charge detonated")
        }
        // Charges inside bodies.
        var bodyTriggers: [(Body, IV3)] = []
        for b in bodies {
            for (local, comp) in b.components where comp.kind == .blastCharge {
                if b.states[local]?.burnTime ?? 0 > 0 { bodyTriggers.append((b, local)) }
            }
        }
        for (b, local) in bodyTriggers {
            guard let comp = b.components[local] else { continue }
            let pos = b.worldCentre(of: local)
            b.removeVoxel(local)
            DamageSystem.blast(self, centre: pos, radius: 1.5, powerKJ: comp.charge)
            events.log(time: time, kind: .blast, message: "Blast charge detonated")
            if b.voxels.isEmpty { removeBody(b) } else { splitBodyIfNeeded(b) }
        }
    }

    /// Engines/thrusters dump waste heat into their host voxel; overheated
    /// components fail (spec §11: engine failure from heat/damage).
    private func tickComponentHeat(dt: Float) {
        for b in bodies where !b.asleep {
            for (local, comp) in b.components {
                guard comp.kind == .thruster || comp.kind == .motor || comp.kind == .propeller else { continue }
                let input = b.control
                let load = abs(input.throttle) + abs(input.steer) * 0.3
                if load < 0.05 { continue }
                var st = b.states[local] ?? VoxelState()
                st.temperature += load * comp.power * 0.00004 * dt * 600
                b.states[local] = st
                if st.temperature > 1150 && comp.on {
                    var c = comp
                    c.on = false
                    c.health = 0
                    b.components[local] = c
                    events.log(time: time, kind: .engineFailure, message: "\(comp.kind.displayName) overheated and failed")
                    particles.spawnEffect(kind: .smoke, at: b.worldCentre(of: local), count: 6, color: (0.4, 0.4, 0.4), rng: &rng, speed: 1.5)
                }
            }
        }
    }
}

// MARK: - Vehicle forces (spec §11)

extension Body {
    /// Apply a world-frame torque (N·m) over dt seconds.
    func applyTorqueWorld(_ torque: V3, dt: Float) {
        if asleep { wake() }
        let local = orientation.conjugate.rotate(torque * dt)
        let d = V3(local.x * inverseInertia.x, local.y * inverseInertia.y, local.z * inverseInertia.z)
        angularVelocity += orientation.rotate(d)
    }
}



/// Applies thruster/propeller force, motor wheel torque, wing lift/drag and
/// control-surface torque for one body. Force directions: a component's
/// `facing` is the direction its thrust pushes the body (thrusters exhaust
/// out the back, so facing = direction of travel force).
public enum VehicleSystem {
    public static func applyForces(sim: Simulation, body: Body, dt: Float) {
        let input = body.control
        let pf = body.powerFactor
        let up = body.orientation.rotate(V3(0, 1, 0))

        // Buoyancy for bodies touching liquid.
        var submerged: Float = 0
        for local in body.surfaceVoxels {
            let cell = World.cell(at: body.worldCentre(of: local))
            if sim.world.phase(at: cell) == .liquid { submerged += 1 }
        }
        if submerged > 0 {
            let frac = min(1, submerged / Float(max(1, body.surfaceVoxels.count)))
            body.applyForce(V3(0, 9.81 * body.mass * 1.6 * frac, 0), at: body.position, dt: dt)
        }

        for (local, comp) in body.components {
            guard comp.on, comp.health > 0 else { continue }
            let worldPos = body.worldCentre(of: local)
            let facingWorld = body.orientation.rotate(comp.facing.vector)
            switch comp.kind {
            case .thruster:
                let throttle = max(0, input.throttle)
                if throttle > 0.01 && pf > 0 {
                    let thrust = comp.power * 6.0 * throttle * pf // N per watt-scaled unit
                    // Thrust acts through the centre of mass: applying it
                    // at the component's voxel made sub-cell offsets
                    // between the thrust line and the COM tumble vehicles
                    // (found by the flight acceptance test — the plane
                    // flipped instead of taking off).
                    body.applyForce(facingWorld * thrust, at: body.position, dt: dt)
                    if sim.rng.chance(0.5) {
                        sim.particles.spawnEffect(kind: .fire, at: worldPos - facingWorld * 0.4,
                                                  count: 1, color: (1.0, 0.55, 0.2), rng: &sim.rng,
                                                  speed: 1.5, life: 0.35, size: 0.16)
                    }
                }
            case .propeller:
                let throttle = max(0, input.throttle)
                if throttle > 0.01 && pf > 0 {
                    let thrust = comp.power * 4.0 * throttle * pf
                    // Through the centre of mass, like the thruster —
                    // see the note there.
                    body.applyForce(facingWorld * thrust, at: body.position, dt: dt)
                }
            case .motor:
                // Wheel drive: force applied at the grounded wheels'
                // contact patches — as this comment always claimed but
                // the code did NOT do through v1.2's first builds (it
                // applied the force at the centre of mass). At the COM,
                // the forward drive force and the backward ground
                // friction ~0.4 m below it form a couple that pitches
                // the car nose-down under power until the chassis digs
                // in and full-friction ground scrape brakes it to a
                // crawl (measured in CI: the acceptance car covered
                // 2.7 m in 4 s decaying to 0.13 m/s; a scripted session
                // car managed 0.8 m). Applied at the patch, drive and
                // friction share a line of action and the couple
                // cancels — the car just drives.
                // (Multiplier raised in v1.1: at ×3 a car could not
                // overcome its own contact friction and never moved.)
                if abs(input.throttle) > 0.01 && pf > 0 && body.wheelContact {
                    let fwd = body.orientation.rotate(V3(0, 0, 1))
                    let upW = body.orientation.rotate(V3(0, 1, 0))
                    let total = comp.power * 6.0 * input.throttle * pf
                    let wheels = body.components.filter { $0.value.kind == .wheel }
                    if wheels.isEmpty {
                        body.applyForce(fwd * total, at: body.position, dt: dt)
                    } else {
                        let each = fwd * (total / Float(wheels.count))
                        for (wlocal, _) in wheels {
                            let patch = body.worldCentre(of: wlocal) - upW * (World.voxelSize * 0.5)
                            body.applyForce(each, at: patch, dt: dt)
                        }
                    }
                }
            case .wing:
                // Lift perpendicular to airflow, drag along it.
                // ARCADE WING MODEL (documented in PROGRESS.md): lift
                // uses the standard ½ρv²·Cl·S form, but each wing voxel
                // counts as 200× its face area of wing surface (v1.2:
                // raised from 160 so §18.5 passes with margin — the
                // $5 bar is that a new player actually gets airborne,
                // not that flight is barely possible). Voxel
                // aircraft are built from solid materials and are far
                // denser than real aircraft; with true-area lift (the
                // v1.0 model scaled lift by voxel *volume*) no voxel
                // plane could ever take off — §18.5 failed by ~100×.
                let v = body.velocity
                let speed = v.length
                if speed > 2 {
                    let vHat = v / speed
                    var liftDir = up - vHat * up.dot(vHat)
                    if liftDir.lengthSquared > 1e-4 {
                        liftDir = liftDir.normalized
                        let area = World.voxelSize * World.voxelSize * 200 * max(comp.power, 0.2)
                        let lift = 0.5 * 1.225 * speed * speed * 1.15 * area
                        body.applyForce(liftDir * lift, at: worldPos, dt: dt)
                        // Induced+parasite drag ≈ 8% of lift (L/D ≈ 12).
                        body.applyForce(-vHat * (lift * 0.08), at: worldPos, dt: dt)
                    }
                }
            case .controlSurface:
                // Torque from pilot input, scaled by airspeed (needs airflow).
                let speed = body.velocity.length
                if speed > 1 {
                    let authority = min(1, speed / 12) * comp.power * 0.02
                    let pitchAxis = body.orientation.rotate(V3(1, 0, 0))
                    let yawAxis = body.orientation.rotate(V3(0, 1, 0))
                    let rollAxis = body.orientation.rotate(V3(0, 0, 1))
                    // Sign: +pitch input must raise the nose. Positive
                    // torque about the body +X axis rotates the nose
                    // (+Z) downward, hence the negation (v1.0 had the
                    // ▲ button pitching the plane down).
                    body.applyTorqueWorld(pitchAxis * (-input.pitch * authority * body.mass), dt: dt)
                    body.applyTorqueWorld(yawAxis * (input.yaw * authority * body.mass), dt: dt)
                    body.applyTorqueWorld(rollAxis * (input.roll * authority * body.mass), dt: dt)
                }
            default:
                break
            }
        }
        // Steering torque from input on grounded vehicles. Positive
        // steer = steer right: positive rotation about +Y turns the nose
        // (+Z) toward +X, which is right when forward is +Z (v1.0 steered
        // inverted).
        if abs(input.steer) > 0.01 && body.wheelContact {
            let yawAxis = body.orientation.rotate(V3(0, 1, 0))
            body.applyTorqueWorld(yawAxis * (input.steer * body.mass * 1.2), dt: dt)
        }
        // Passive stability: wings damp roll toward level when flying.
        if body.components.values.contains(where: { $0.kind == .wing }) && body.velocity.length > 4 {
            let worldUp = V3(0, 1, 0)
            let axis = up.cross(worldUp)
            body.applyTorqueWorld(axis * (body.mass * 0.15), dt: dt)
        }
    }
}

// MARK: - Electrics (spec §5/§10)

/// Networks are connected components of conductive voxels (wires or materials
/// with very high electrical conductivity) plus attached batteries and loads.
/// A network with a live battery powers its loads; body powerFactor is the
/// aggregate supply/demand ratio used by vehicle systems.
public enum ElectricSystem {
    public static func tick(sim: Simulation, dt: Float) {
        // Static-world networks: drive lamps and switches' loads.
        var visited = Set<IV3>()
        for (cell, comp) in sim.worldComponents where isConductor(sim, cell) || comp.kind == .battery {
            if visited.contains(cell) { continue }
            let net = flood(sim: sim, start: cell, visited: &visited, body: nil)
            powerNetwork(sim: sim, cells: net, body: nil, dt: dt)
        }
        // Body networks.
        for b in sim.bodies {
            var bVisited = Set<IV3>()
            var factor: Float = 0
            for (local, comp) in b.components where isConductorBody(b, local) || comp.kind == .battery {
                if bVisited.contains(local) { continue }
                let net = floodBody(b, start: local, visited: &bVisited)
                factor = max(factor, powerNetwork(sim: sim, cells: net, body: b, dt: dt))
            }
            b.powerFactor = factor
        }
    }

    static func isConductor(_ sim: Simulation, _ cell: IV3) -> Bool {
        if sim.worldComponents[cell]?.kind == .wire { return true }
        let m = sim.world.get(cell)
        return m != 0 && MaterialDB.def(m).electricalConductivity > 1e6
    }

    static func isConductorBody(_ b: Body, _ local: IV3) -> Bool {
        if b.components[local]?.kind == .wire { return true }
        let m = b.voxels[local] ?? 0
        return m != 0 && MaterialDB.def(m).electricalConductivity > 1e6
    }

    static func flood(sim: Simulation, start: IV3, visited: inout Set<IV3>, body: Body?) -> [IV3] {
        var out: [IV3] = []
        var stack = [start]
        visited.insert(start)
        while let c = stack.popLast() {
            out.append(c)
            for d in IV3.dirs6 {
                let n = c + d
                if visited.contains(n) { continue }
                // Batteries and loads join the network if adjacent to a conductor.
                if isConductor(sim, n) || sim.worldComponents[n] != nil {
                    visited.insert(n)
                    stack.append(n)
                }
            }
        }
        return out
    }

    static func floodBody(_ b: Body, start: IV3, visited: inout Set<IV3>) -> [IV3] {
        var out: [IV3] = []
        var stack = [start]
        visited.insert(start)
        while let c = stack.popLast() {
            out.append(c)
            for d in IV3.dirs6 {
                let n = c + d
                if visited.contains(n) { continue }
                if isConductorBody(b, n) || b.components[n] != nil {
                    visited.insert(n)
                    stack.append(n)
                }
            }
        }
        return out
    }

    /// Supply/demand ratio of the static-world network containing
    /// `cell` (0 when unpowered or switched off). Query only: with
    /// dt = 0 nothing drains. In v1.0 the static-world factor was
    /// computed every tick and thrown away, so flipping a switch in the
    /// world had no observable effect anywhere.
    public static func networkFactor(sim: Simulation, at cell: IV3) -> Float {
        var visited = Set<IV3>()
        let net = flood(sim: sim, start: cell, visited: &visited, body: nil)
        return powerNetwork(sim: sim, cells: net, body: nil, dt: 0)
    }

    /// Returns supply/demand ratio (0…1+) for the network.
    @discardableResult
    static func powerNetwork(sim: Simulation, cells: [IV3], body: Body?, dt: Float) -> Float {
        var supply: Float = 0
        var demand: Float = 0
        var batteries: [(cell: IV3, comp: Component)] = []
        for cell in cells {
            let comp = body != nil ? body!.components[cell] : sim.worldComponents[cell]
            guard let comp else { continue }
            switch comp.kind {
            case .battery:
                if comp.charge > 0 { supply += comp.power; batteries.append((cell, comp)) }
            case .lamp, .thruster, .motor, .propeller, .sensor:
                if comp.on { demand += comp.power }
            default:
                break
            }
        }
        // Switches gate the whole network.
        var switchOn = true
        for cell in cells {
            let comp = body != nil ? body!.components[cell] : sim.worldComponents[cell]
            if comp?.kind == .toggleSwitch && comp?.on == false { switchOn = false }
        }
        if !switchOn || supply <= 0 {
            setLampEmissive(sim: sim, cells: cells, body: body, factor: 0)
            return 0
        }
        let factor = demand > 0 ? min(1, supply / demand) : 1
        // Drain batteries proportionally to delivered power.
        let delivered = min(supply, demand) * factor
        if delivered > 0 && !batteries.isEmpty {
            let drainPer = delivered * dt / Float(batteries.count) / 3600 // Wh
            for (cell, var comp) in batteries {
                comp.charge = max(0, comp.charge - drainPer)
                if body != nil { body!.components[cell] = comp } else { sim.worldComponents[cell] = comp }
            }
        }
        setLampEmissive(sim: sim, cells: cells, body: body, factor: factor)
        return factor
    }

    /// Lamps glow while their network delivers power — the visible half
    /// of the electrics system (v1.0 computed the factor but no lamp ever
    /// lit, despite the "rendered emissive" comment).
    private static func setLampEmissive(sim: Simulation, cells: [IV3], body: Body?, factor: Float) {
        for cell in cells {
            let comp = body != nil ? body!.components[cell] : sim.worldComponents[cell]
            guard comp?.kind == .lamp else { continue }
            let target: Float = (comp!.on && factor > 0) ? min(1, factor) : 0
            if let body {
                var st = body.state(atLocal: cell)
                if abs(st.emissive - target) > 0.01 {
                    st.emissive = target
                    body.setState(atLocal: cell, st)
                    body.meshDirty = true
                }
            } else {
                var st = sim.world.state(at: cell)
                if abs(st.emissive - target) > 0.01 {
                    st.emissive = target
                    sim.world.setState(at: cell, st)
                    sim.world.noteVisualChange(at: cell)
                }
            }
        }
    }
}

// MARK: - Thermal (spec §9)

public enum ThermalSystem {
    /// What a voxel should become at temperature `t`: a different material
    /// (phase-graph product), a same-material phase override (molten/vapour),
    /// or nothing.
    enum Transition { case material(UInt16), override(UInt8) }

    static func transition(def: MaterialDef, state st: VoxelState, temperature t: Float,
                           current: UInt16) -> Transition? {
        let phase: Phase = st.phaseOverride == 1 ? .liquid : (st.phaseOverride == 2 ? .gas : def.phase)
        if let bp = def.boilingPoint, t >= bp, phase != .gas {
            if let key = def.boilProductKey, let id = MaterialDB.id(forKey: key),
               id != 0 && id != current { return .material(id) }
            return .override(2)
        }
        if let mp = def.meltingPoint, t >= mp, phase == .solid {
            if let key = def.meltProductKey, let id = MaterialDB.id(forKey: key),
               id != 0 && id != current { return .material(id) }
            return .override(1)
        }
        if let mp = def.meltingPoint, t <= mp - 5, phase == .liquid {
            if let key = def.freezeProductKey, let id = MaterialDB.id(forKey: key),
               id != 0 && id != current { return .material(id) }
            return .override(0)
        }
        if let bp = def.boilingPoint, t <= bp - 5, phase == .gas {
            if let key = def.condenseProductKey, let id = MaterialDB.id(forKey: key),
               id != 0 && id != current { return .material(id) }
            return .override(0)
        }
        return nil
    }

    static func burnDuration(_ def: MaterialDef) -> Float { 4 + def.flammability * 10 }
    static func burnoutProduct(_ def: MaterialDef) -> UInt16 {
        def.flammability >= 0.3 ? (MaterialDB.id(forKey: "charcoal") ?? 0) : 0
    }

    public static func tick(sim: Simulation, dt: Float) {
        // Active set: fluid interest + any cell with a non-default state.
        var active = sim.fluidInterest
        for (cell, st) in sim.world.states where abs(st.temperature - World.ambientTemperature) > 2 || st.burnTime > 0 {
            active.insert(cell)
        }
        var phaseChanges: [(IV3, UInt16)] = []
        for cell in active {
            let mat = sim.world.get(cell)
            guard mat != 0 else { continue }
            let def = MaterialDB.def(mat)
            var st = sim.world.state(at: cell)
            var t = st.temperature
            // Conduction from neighbours (conductivity-weighted mean).
            var sum: Float = 0
            var wsum: Float = 0
            for d in IV3.dirs6 {
                let n = cell + d
                let nm = sim.world.get(n)
                let nt = nm == 0 ? World.ambientTemperature : sim.world.temperature(at: n)
                let k = nm == 0 ? 0.02 : (def.thermalConductivity + MaterialDB.def(nm).thermalConductivity) * 0.5
                sum += nt * k
                wsum += k
            }
            if wsum > 0 {
                let target = sum / wsum
                let rate = min(1, def.thermalConductivity * 0.02 + 0.01)
                t += (target - t) * rate * dt * 2
            }
            // Slow cooling toward ambient.
            t += (World.ambientTemperature - t) * 0.004 * dt
            // Radioactive self-heating.
            if def.radioactive { t += 2.5 * dt }
            // Burning (abstract combustion, spec §9).
            if st.burnTime > 0 {
                st.burnTime -= dt
                t = max(t, (def.ignitionPoint ?? 800) + 150)
                if sim.rng.chance(0.35) {
                    sim.particles.spawnEffect(kind: .fire, at: World.centre(of: cell) + V3(0, 0.3, 0),
                                              count: 1, color: (1.0, 0.45, 0.1), rng: &sim.rng,
                                              speed: 0.8, life: 0.65, size: 0.2)
                }
                if st.burnTime <= 0 {
                    phaseChanges.append((cell, burnoutProduct(def)))
                }
            } else if let ig = def.ignitionPoint, def.flammability > 0, t >= ig {
                st.burnTime = burnDuration(def)
                sim.events.log(time: sim.time, kind: .ignition, message: "\(def.name) caught fire")
            }
            st.temperature = t
            // Phase transitions.
            if let tr = transition(def: def, state: st, temperature: t, current: mat) {
                switch tr {
                case .material(let id): phaseChanges.append((cell, id))
                case .override(let o): st.phaseOverride = o
                }
            }
            sim.world.setState(at: cell, st)
            // Sustained extreme heat slowly damages voxels.
            if t > 900 && def.phase != .gas {
                DamageSystem.impactWorld(sim, cell: cell, energyKJ: (t - 900) * 0.0002 * dt,
                                         soundAt: World.centre(of: cell))
            }
        }
        for (cell, mat) in phaseChanges {
            applyPhaseChange(sim: sim, cell: cell, to: mat)
        }
        // Body voxels: cool toward ambient, burn, transition (no conduction
        // between body voxels in v1.0 — documented simplification).
        for b in sim.bodies {
            var changes: [(IV3, UInt16)] = []
            for (local, st0) in b.states {
                guard let mat = b.voxels[local] else { continue }
                let def = MaterialDB.def(mat)
                var s = st0
                if s.burnTime > 0 {
                    s.burnTime -= dt
                    if s.burnTime <= 0 { changes.append((local, burnoutProduct(def))) }
                } else if let ig = def.ignitionPoint, def.flammability > 0, s.temperature >= ig {
                    s.burnTime = burnDuration(def)
                }
                s.temperature += (World.ambientTemperature - s.temperature) * 0.01 * dt
                if def.radioactive { s.temperature += 2.5 * dt }
                if let tr = transition(def: def, state: s, temperature: s.temperature, current: mat) {
                    switch tr {
                    case .material(let id): changes.append((local, id))
                    case .override(let o): s.phaseOverride = o
                    }
                }
                b.setState(atLocal: local, s)
            }
            for (local, mat) in changes {
                if mat == 0 { b.removeVoxel(local) } else { b.voxels[local] = mat }
                sim.events.log(time: sim.time, kind: .phaseChange,
                               message: "\(MaterialDB.def(mat).name) formed in a body")
            }
            if !changes.isEmpty { b.recomputeMassProperties() }
            if b.voxels.isEmpty { sim.removeBody(b) }
        }
    }

    static func applyPhaseChange(sim: Simulation, cell: IV3, to mat: UInt16) {
        let old = sim.world.get(cell)
        guard old != mat else { return }
        if mat == 0 {
            // Consumed completely (e.g. burned away): clear the cell.
            sim.world.set(cell, 0)
            sim.worldComponents.removeValue(forKey: cell)
            sim.world.states.removeValue(forKey: cell)
            sim.markSupportDirty(around: cell)
            return
        }
        let oldDef = MaterialDB.def(old)
        let newDef = MaterialDB.def(mat)
        sim.world.set(cell, mat)
        sim.worldComponents.removeValue(forKey: cell)
        if mat != 0 && (newDef.phase == .liquid || newDef.phase == .gas || newDef.granular) {
            sim.registerFluidInterest(at: cell)
        }
        if newDef.phase == .solid && oldDef.phase != .solid {
            sim.markSupportDirty(around: cell)
        }
        sim.events.log(time: sim.time, kind: .phaseChange,
                       message: "\(oldDef.name) → \(newDef.name)")
    }
}


// MARK: - Fluids & granular (spec §9)

/// Cellular-automaton flow in the static world: liquids fall and spread,
/// gases rise and disperse, granular piles slump. Bodies are obstacles the
/// fluid cannot enter (documented simplification).
public enum FluidsSystem {
    public static func tick(sim: Simulation, dt: Float) {
        var cells = Array(sim.fluidInterest)
        // Shuffle for unbiased flow direction.
        for i in stride(from: cells.count - 1, through: 1, by: -1) {
            cells.swapAt(i, sim.rng.nextInt(in: 0...i))
        }
        var processed = 0
        var stillActive = Set<IV3>()
        for cell in cells {
            // Cap doubled for the 0.25 m grid (8× the cells per volume).
            if processed > 40000 { stillActive.insert(cell); continue }
            let mat = sim.world.get(cell)
            if mat == 0 { continue }
            let def = MaterialDB.def(mat)
            let phase = sim.world.phase(at: cell)
            let isGranular = def.granular
            guard phase == .liquid || phase == .gas || isGranular else { continue }
            processed += 1
            let below = cell + IV3(0, -1, 0)
            let above = cell + IV3(0, 1, 0)
            var moved = false
            if phase == .gas {
                if canFlowInto(sim, above, mat: mat) {
                    move(sim, from: cell, to: above)
                    moved = true
                } else {
                    let dir = IV3.dirs6[[0, 1, 4, 5][sim.rng.nextInt(in: 0...3)]]
                    let side = cell + dir
                    if canFlowInto(sim, side, mat: mat) { move(sim, from: cell, to: side); moved = true }
                }
                // Gases slowly dissipate at the top of the world / over time.
                if !moved && sim.rng.chance(0.01) {
                    sim.world.set(cell, 0)
                    sim.world.states.removeValue(forKey: cell)
                    continue
                }
            } else {
                // Liquid / granular: fall first.
                if canFlowInto(sim, below, mat: mat) {
                    move(sim, from: cell, to: below)
                    moved = true
                } else if phase == .liquid || isGranular {
                    // Diagonal slump, then lateral spread (liquids only).
                    let order = [IV3(1, 0, 0), IV3(-1, 0, 0), IV3(0, 0, 1), IV3(0, 0, -1)]
                    let start = sim.rng.nextInt(in: 0...3)
                    for k in 0..<4 {
                        let d = order[(start + k) % 4]
                        let diag = below + d
                        if canFlowInto(sim, diag, mat: mat) { move(sim, from: cell, to: diag); moved = true; break }
                        if phase == .liquid && !moved {
                            let side = cell + d
                            if canFlowInto(sim, side, mat: mat) { move(sim, from: cell, to: side); moved = true; break }
                        }
                    }
                }
            }
            if moved {
                stillActive.insert(cell)
                stillActive.insert(below)
                stillActive.insert(above)
                for d in IV3.dirs6 { stillActive.insert(cell + d) }
            }
        }
        // Prune only settled interior fluid cells. Interface cells (next to
        // a different material) stay active so chemistry keeps working on
        // resting fluids, and cells carrying state (heat, burning) stay for
        // the thermal system.
        var retained = stillActive
        for cell in cells {
            if retained.contains(cell) { continue }
            if sim.world.states[cell] != nil { retained.insert(cell); continue }
            let m = sim.world.get(cell)
            for d in IV3.dirs6 where sim.world.get(cell + d) != m {
                retained.insert(cell)
                break
            }
        }
        sim.fluidInterest = retained
    }

    static func canFlowInto(_ sim: Simulation, _ cell: IV3, mat: UInt16) -> Bool {
        if cell.y < 0 || cell.y >= 256 { return false } // design world height (cells)
        let existing = sim.world.get(cell)
        if existing == 0 { return true }
        // Denser fluids sink through lighter ones.
        let eDef = MaterialDB.def(existing)
        let mDef = MaterialDB.def(mat)
        return eDef.phase != .solid && eDef.density < mDef.density && sim.world.phase(at: cell) != .solid
    }

    static func move(_ sim: Simulation, from: IV3, to: IV3) {
        let mat = sim.world.get(from)
        let st = sim.world.states[from]
        let displaced = sim.world.get(to)
        let dst = sim.world.states[to]
        sim.world.set(to, mat)
        if let st { sim.world.states[to] = st } else { sim.world.states.removeValue(forKey: to) }
        sim.world.set(from, displaced)
        if let dst { sim.world.states[from] = dst } else { sim.world.states.removeValue(forKey: from) }
        sim.worldComponents.removeValue(forKey: from)
        sim.registerFluidInterest(at: to)
        sim.registerFluidInterest(at: from)
    }
}

// MARK: - Chemistry (spec §9) — data-driven reaction rules, game abstraction

public struct ReactionRule {
    public var aKey: String        // material key or "*" (any)
    public var bKey: String
    public var minTempA: Float     // required temperature of A (K), 0 = any
    public var productA: String?   // nil = unchanged
    public var productB: String?
    public var heatKJ: Float       // heat released into both cells (abstract)
    public var gasKey: String?     // gas spawned above A
    public var message: String
}

public enum ChemistrySystem {
    public static let rules: [ReactionRule] = [
        // Rust: iron/steel in contact with water slowly oxidises.
        .init(aKey: "el_fe", bKey: "water", minTempA: 0, productA: "rust", productB: nil, heatKJ: 0, gasKey: nil, message: "Iron rusted"),
        .init(aKey: "steel", bKey: "water", minTempA: 0, productA: "rust", productB: nil, heatKJ: 0, gasKey: nil, message: "Steel rusted"),
        // Alkali metals + water: vigorous abstract reaction (heat + hydrogen).
        .init(aKey: "el_na", bKey: "water", minTempA: 0, productA: nil, productB: "steam", heatKJ: 260, gasKey: "el_h", message: "Sodium reacted violently with water"),
        .init(aKey: "el_k", bKey: "water", minTempA: 0, productA: nil, productB: "steam", heatKJ: 320, gasKey: "el_h", message: "Potassium reacted violently with water"),
        .init(aKey: "el_li", bKey: "water", minTempA: 0, productA: nil, productB: nil, heatKJ: 120, gasKey: "el_h", message: "Lithium fizzed in water"),
        .init(aKey: "el_ca", bKey: "water", minTempA: 0, productA: nil, productB: nil, heatKJ: 90, gasKey: "el_h", message: "Calcium fizzed in water"),
        .init(aKey: "el_mg", bKey: "steam", minTempA: 0, productA: "ceramic", productB: nil, heatKJ: 150, gasKey: "el_h", message: "Magnesium burned in steam"),
        // Acids dissolve metals and concrete (game abstraction).
        .init(aKey: "acid", bKey: "el_fe", minTempA: 0, productA: nil, productB: "rust", heatKJ: 20, gasKey: "el_h", message: "Acid dissolved iron"),
        .init(aKey: "acid", bKey: "el_zn", minTempA: 0, productA: nil, productB: nil, heatKJ: 30, gasKey: "el_h", message: "Acid dissolved zinc"),
        .init(aKey: "acid", bKey: "concrete", minTempA: 0, productA: nil, productB: "sand", heatKJ: 5, gasKey: "carbon_dioxide", message: "Acid etched concrete"),
        .init(aKey: "acid", bKey: "el_al", minTempA: 0, productA: nil, productB: nil, heatKJ: 25, gasKey: "el_h", message: "Acid dissolved aluminium"),
        // Lava meets water: rock + steam.
        .init(aKey: "lava", bKey: "water", minTempA: 0, productA: "stone", productB: "steam", heatKJ: 40, gasKey: nil, message: "Lava quenched into stone"),
        .init(aKey: "lava", bKey: "ice", minTempA: 0, productA: "stone", productB: "steam", heatKJ: 40, gasKey: nil, message: "Lava melted through ice"),
        // Hot metal quenched in water.
        .init(aKey: "el_fe", bKey: "water", minTempA: 1100, productA: nil, productB: "steam", heatKJ: -60, gasKey: nil, message: "Hot iron hissed in water"),
        .init(aKey: "el_cu", bKey: "water", minTempA: 1100, productA: nil, productB: "steam", heatKJ: -60, gasKey: nil, message: "Hot copper hissed in water"),
        // Hydrogen + oxygen at temperature: combustion abstraction → steam.
        .init(aKey: "el_h", bKey: "el_o", minTempA: 800, productA: "steam", productB: "steam", heatKJ: 200, gasKey: nil, message: "Hydrogen burned in oxygen"),
        // Carbon + oxygen when hot: combustion → CO2.
        .init(aKey: "el_c", bKey: "el_o", minTempA: 900, productA: "carbon_dioxide", productB: nil, heatKJ: 160, gasKey: nil, message: "Carbon burned"),
        // Salt water conducts; plain corrosion accelerator omitted for scope.
        .init(aKey: "el_na", bKey: "el_cl", minTempA: 0, productA: "salt", productB: "salt", heatKJ: 0, gasKey: nil, message: "Salt formed"),
        // Water + quicklime-like ceramics: slaking heat.
        .init(aKey: "ceramic", bKey: "water", minTempA: 0, productA: nil, productB: nil, heatKJ: 15, gasKey: nil, message: "Ceramic slaked with heat"),
    ]

    public static func tick(sim: Simulation, dt: Float) {
        // Reactions are probabilistic per contact per tick — slow chemistry.
        var changes: [(IV3, UInt16)] = []
        var heats: [(IV3, Float)] = []
        var gases: [(IV3, UInt16)] = []
        var messages: [(String, IV3)] = []
        for cell in sim.fluidInterest {
            let a = sim.world.get(cell)
            if a == 0 { continue }
            let aDef = MaterialDB.def(a)
            for d in IV3.dirs6 {
                let n = cell + d
                let b = sim.world.get(n)
                if b == 0 { continue }
                let bDef = MaterialDB.def(b)
                for rule in rules {
                    let aMatch = rule.aKey == "*" || rule.aKey == aDef.key
                    let bMatch = rule.bKey == "*" || rule.bKey == bDef.key
                    let swapped = rule.aKey == bDef.key && rule.bKey == aDef.key
                    guard (aMatch && bMatch) || swapped else { continue }
                    let tempA = sim.world.states[cell]?.temperature ?? World.ambientTemperature
                    if rule.minTempA > 0 && tempA < rule.minTempA { continue }
                    // Rust is slow; violent reactions are fast.
                    let p: Float = rule.heatKJ > 100 ? 0.8 : (rule.message.contains("rust") || rule.message.contains("Rusted") ? 0.004 : 0.25)
                    if !sim.rng.chance(p) { continue }
                    let (pa, pb) = swapped ? (rule.productB, rule.productA) : (rule.productA, rule.productB)
                    if let pa, let id = idOrNil(pa) { changes.append((cell, id)) }
                    if let pb, let id = idOrNil(pb) { changes.append((n, id)) }
                    if rule.heatKJ != 0 {
                        heats.append((cell, rule.heatKJ))
                        heats.append((n, rule.heatKJ * 0.5))
                    }
                    if let g = rule.gasKey, let id = idOrNil(g) {
                        gases.append((cell + IV3(0, 1, 0), id))
                    }
                    messages.append((rule.message, cell))
                    break
                }
            }
        }
        for (cell, mat) in changes { ThermalSystem.applyPhaseChange(sim: sim, cell: cell, to: mat) }
        for (cell, kj) in heats {
            var st = sim.world.states[cell] ?? VoxelState()
            let def = MaterialDB.def(sim.world.get(cell))
            let mass = def.density * World.voxelVolume
            if mass > 0 { st.temperature += kj * 1000 / (mass * max(def.specificHeat, 1)) * 60 }
            if kj > 150 && def.ignitionPoint != nil { st.burnTime = max(st.burnTime, 0.5) }
            sim.world.states[cell] = st
        }
        for (cell, gas) in gases where sim.world.get(cell) == 0 {
            sim.world.set(cell, gas)
            sim.registerFluidInterest(at: cell)
        }
        for (msg, cell) in messages.prefix(3) {
            sim.events.log(time: sim.time, kind: .reaction, message: msg)
        }
    }

    static func idOrNil(_ key: String) -> UInt16? {
        let id = MaterialDB.id(forKey: key)
        return id == 0 ? nil : id
    }
}

// MARK: - Projectiles & game weapons (spec §7 — abstract game systems only)

public struct Projectile {
    public var position: V3
    public var velocity: V3
    public var kind: Kind
    public var material: UInt16
    public var power: Float        // abstract game power setting
    /// Remaining kinetic energy (kJ). A shell spends it punching through
    /// voxels (paying each voxel's fracture energy) and detonates with
    /// whatever is left when it meets something it cannot pay for.
    public var energyKJ: Float = 0
    public var life: Float = 6
    public enum Kind { case bolt, shell }
}

extension Simulation {
    /// Fire a weapon component. All values are invented game numbers.
    public func fireWeapon(from body: Body?, at local: IV3, comp: Component) {
        let origin: V3
        let dir: V3
        if let body {
            origin = body.worldCentre(of: local)
            dir = body.orientation.rotate(comp.facing.vector)
        } else {
            origin = World.centre(of: local)
            dir = comp.facing.vector
        }
        switch comp.kind {
        case .blaster:
            projectiles.append(Projectile(position: origin + dir * 0.5,
                                          velocity: dir * 55, kind: .bolt,
                                          material: 1, power: comp.power,
                                          energyKJ: WeaponSpec.boltEnergyKJ(power: comp.power)))
            pendingSounds.append(SoundEvent(kind: .impact, intensity: 0.7, position: origin, materialKey: "blaster"))
        case .cannon:
            projectiles.append(Projectile(position: origin + dir * 0.6,
                                          velocity: dir * 38, kind: .shell,
                                          material: 1, power: comp.power,
                                          energyKJ: WeaponSpec.shellEnergyKJ(power: comp.power)))
            pendingSounds.append(SoundEvent(kind: .blast, intensity: 1, position: origin, materialKey: "cannon"))
        default:
            break
        }
    }

    /// Toggle a switch / fire a weapon / trigger a charge by interaction.
    public func interact(body: Body?, at local: IV3) {
        if let body {
            guard var comp = body.components[local] else { return }
            switch comp.kind {
            case .toggleSwitch, .lamp, .thruster, .motor, .propeller:
                comp.on.toggle()
                body.components[local] = comp
                events.log(time: time, kind: .info, message: "\(comp.kind.displayName) \(comp.on ? "on" : "off")")
            case .blaster, .cannon:
                fireWeapon(from: body, at: local, comp: comp)
            case .blastCharge:
                var st = body.states[local] ?? VoxelState()
                st.burnTime = max(st.burnTime, 0.8)
                body.states[local] = st
            default:
                break
            }
        } else {
            guard var comp = worldComponents[local] else { return }
            switch comp.kind {
            case .toggleSwitch, .lamp, .thruster, .motor, .propeller:
                comp.on.toggle()
                worldComponents[local] = comp
            case .blaster, .cannon:
                fireWeapon(from: nil, at: local, comp: comp)
            case .blastCharge:
                var st = world.states[local] ?? VoxelState()
                st.burnTime = max(st.burnTime, 0.8)
                world.states[local] = st
            default:
                break
            }
        }
    }

    private func spawnBoltSparks(at pos: V3, material: UInt16) {
        // Impact effects scale with the material: brittle materials throw
        // more shards than ductile ones (§10 material-scaled effects).
        let count = 4 + Int(MaterialDB.def(material).brittleness * 8)
        particles.spawnEffect(kind: .spark, at: pos, count: count,
                              color: (0.5, 0.85, 1.0), rng: &rng, speed: 2)
    }

    func stepProjectiles(_ dt: Float) {
        var keep: [Projectile] = []
        for var p in projectiles {
            p.life -= dt
            p.velocity += V3(0, -9.81, 0) * dt * (p.kind == .shell ? 1 : 0.05)
            let from = p.position
            let to = p.position + p.velocity * dt
            // Segment test: sample along the path, processing hits in
            // order. A shell penetrates voxels it can pay the fracture
            // energy for (thin wood wall: through, slower, energy spent)
            // and detonates with its remaining energy on the first voxel
            // it cannot pay for (thick steel: stopped, local damage).
            let steps = max(1, Int((to - from).length / (World.voxelSize * 0.5)))
            var dead = false
            var penetrations = 0
            for s in 1...steps where !dead {
                let pos = from + (to - from) * (Float(s) / Float(steps))
                let cell = World.cell(at: pos)
                if world.isSolid(at: cell) {
                    switch p.kind {
                    case .bolt:
                        let hitMat = world.get(cell)
                        DamageSystem.impactWorld(self, cell: cell, energyKJ: p.energyKJ, soundAt: pos)
                        spawnBoltSparks(at: pos, material: hitMat)
                        dead = true
                    case .shell:
                        var paid = false
                        var guardCount = 0
                        while world.get(cell) != 0 && guardCount < 6 {
                            let def = MaterialDB.def(world.get(cell))
                            let st = world.state(at: cell)
                            let cost = DamageSystem.fractureEnergyKJ(def, health: st.health,
                                                                     deformation: st.deformation)
                            if p.energyKJ <= cost * 1.05 { break }
                            // Pay the fracture cost, grossed up for the
                            // deformation split: impactWorld diverts a
                            // share of any hit into denting, so a bare
                            // `cost` of energy does NOT quite fracture —
                            // without this the shell detonated on thin
                            // wood instead of punching through.
                            let deformShare = (1 - def.brittleness) * 0.55
                            let needed = cost / max(0.2, 1 - deformShare) * 1.1
                            DamageSystem.impactWorld(self, cell: cell, energyKJ: needed,
                                                     soundAt: pos)
                            p.energyKJ -= cost
                            guardCount += 1
                            if world.get(cell) == 0 { paid = true }
                        }
                        if paid && penetrations < 8 {
                            p.velocity = p.velocity * 0.8
                            penetrations += 1
                        } else {
                            DamageSystem.blast(self, centre: pos, radius: WeaponSpec.shellBlastRadius,
                                               powerKJ: p.energyKJ)
                            dead = true
                        }
                    }
                    continue
                }
                for b in bodies {
                    let lc = b.localCell(atLocalPoint: b.toLocal(pos))
                    guard let mat = b.voxels[lc] else { continue }
                    switch p.kind {
                    case .bolt:
                        DamageSystem.impactBody(self, body: b, local: lc, energyKJ: p.energyKJ, soundAt: pos)
                        spawnBoltSparks(at: pos, material: mat)
                        dead = true
                    case .shell:
                        var paid = false
                        var guardCount = 0
                        while b.voxels[lc] != nil && guardCount < 6 {
                            let def = MaterialDB.def(b.voxels[lc]!)
                            let st = b.state(atLocal: lc)
                            let cost = DamageSystem.fractureEnergyKJ(def, health: st.health,
                                                                     deformation: st.deformation)
                            if p.energyKJ <= cost * 1.05 { break }
                            // Same deformation-split gross-up as the
                            // world branch above.
                            let deformShare = (1 - def.brittleness) * 0.55
                            let needed = cost / max(0.2, 1 - deformShare) * 1.1
                            DamageSystem.impactBody(self, body: b, local: lc, energyKJ: needed,
                                                    soundAt: pos)
                            p.energyKJ -= cost
                            guardCount += 1
                            if b.voxels[lc] == nil { paid = true }
                        }
                        if paid && penetrations < 8 {
                            p.velocity = p.velocity * 0.8
                            penetrations += 1
                        } else {
                            DamageSystem.blast(self, centre: pos, radius: WeaponSpec.shellBlastRadius,
                                               powerKJ: p.energyKJ)
                            dead = true
                        }
                    }
                    break
                }
            }
            if dead { continue }
            p.position = to
            if p.life > 0 && to.y > -5 { keep.append(p) }
        }
        projectiles = keep
    }
}
